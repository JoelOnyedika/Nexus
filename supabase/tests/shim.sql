-- Function bodies reference tables created later by the migrations.
set check_function_bodies = off;

-- Local-only emulation of the parts of Supabase our migrations depend on.
-- Never applied to a real Supabase project (it already has all of this).

-- Roles are cluster-wide, so only create them if a previous run has not.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon')          then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role')  then create role service_role nologin bypassrls; end if;
end $$;

create schema auth;

create table auth.users (
  id                 uuid primary key default gen_random_uuid(),
  email              text unique,
  raw_user_meta_data jsonb not null default '{}',
  created_at         timestamptz not null default now()
);

-- PostgREST sets request.jwt.claims (the verified JWT payload) on every request.
create function auth.jwt() returns jsonb language sql stable as
$$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;

create function auth.uid() returns uuid language sql stable as
$$ select nullif(auth.jwt() ->> 'sub', '')::uuid $$;

create function auth.role() returns text language sql stable as
$$ select coalesce(auth.jwt() ->> 'role', 'anon') $$;

grant usage on schema auth to anon, authenticated, service_role;
grant select on auth.users to service_role;

-- Realtime publication exists by default on Supabase.
create publication supabase_realtime;

-- Supabase's default privileges on public: every API role can touch every
-- table, and Row Level Security is the only gatekeeper. We reproduce that so
-- a missing RLS policy fails here exactly as it would in production.
grant usage on schema public to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables    to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;

-- Minimal Supabase Storage emulation (bucket + object tables with RLS).
create schema storage;
create table storage.buckets (id text primary key, name text not null, public boolean not null default false);
create table storage.objects (
  id        uuid primary key default gen_random_uuid(),
  bucket_id text not null references storage.buckets(id),
  name      text not null,
  owner     uuid default auth.uid(),
  metadata  jsonb
);
alter table storage.objects enable row level security;
create function storage.foldername(name text) returns text[] language plpgsql immutable as $$
declare _parts text[];
begin
  select string_to_array(name, '/') into _parts;
  return _parts[1:array_length(_parts, 1) - 1];
end $$;
grant usage on schema storage to anon, authenticated, service_role;
grant all on storage.buckets, storage.objects to authenticated, service_role;

-- =============================================================================
-- Test helpers (local only). `test.as_user('alice')` makes the rest of the
-- transaction run exactly like an API request from that user: the
-- `authenticated` database role plus a JWT claims payload.
-- =============================================================================
create schema test;
grant usage on schema test to public;

create function test.uid(p_name text) returns uuid language sql immutable as $$
  select ('00000000-0000-4000-8000-' || lpad(to_hex(
    case p_name when 'alice' then 1 when 'bob' then 2 when 'carol' then 3 when 'dave' then 4
                when 'erin' then 5 when 'frank' then 6 when 'gina' then 7 end), 12, '0'))::uuid
$$;

create function test.as_admin() returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claims', '', true);
end $$;

create function test.as_user(p_name text) returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claims', json_build_object(
    'sub', test.uid(p_name), 'email', p_name || '@example.test', 'role', 'authenticated')::text, true);
  set local role authenticated;
end $$;

create function test.as_anon() returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claims', json_build_object('role', 'anon')::text, true);
  set local role anon;
end $$;

create function test.ok(p_cond boolean, p_label text) returns void language plpgsql as $$
begin
  if p_cond is not true then
    raise exception 'FAIL - %', p_label;
  end if;
  raise notice 'ok   - %', p_label;
end $$;

create function test.eq(p_actual text, p_expected text, p_label text) returns void language plpgsql as $$
begin
  if p_actual is distinct from p_expected then
    raise exception 'FAIL - %  (expected %, got %)', p_label, p_expected, p_actual;
  end if;
  raise notice 'ok   - %', p_label;
end $$;

-- Passes only if the statement fails with the expected SQLSTATE.
create function test.throws(p_sql text, p_state text, p_label text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlstate <> p_state then
      raise exception 'FAIL - %  (expected SQLSTATE %, got % : %)', p_label, p_state, sqlstate, sqlerrm;
    end if;
    raise notice 'ok   - %', p_label;
    return;
  end;
  raise exception 'FAIL - %  (statement succeeded but must be refused)', p_label;
end $$;

-- Lookups that bypass RLS so a test can find ids regardless of who it acts as.
create function test.org(p_slug text) returns uuid language sql security definer as
  $$ select id from public.organizations where slug = p_slug $$;
create function test.role_id(p_slug text, p_key text) returns uuid language sql security definer as
  $$ select r.id from public.roles r join public.organizations o on o.id = r.org_id
      where o.slug = p_slug and r.key = p_key $$;
create function test.stage_id(p_slug text, p_name text) returns uuid language sql security definer as
  $$ select s.id from public.pipeline_stages s join public.organizations o on o.id = s.org_id
      where o.slug = p_slug and s.name = p_name $$;
create function test.column_id(p_project uuid, p_name text) returns uuid language sql security definer as
  $$ select id from public.board_columns where project_id = p_project and name = p_name $$;

-- Standard scenario, built through the real signup / invite / accept flow:
--   Acme   : alice(owner) gina(admin) bob(manager) carol(employee) dave(viewer)
--   Globex : erin(owner)          frank = signed up, belongs to no workspace
create function test.fixture() returns void language plpgsql as $$
declare
  n text; v_acme uuid; v_tok text; v_pair text[];
begin
  foreach n in array array['alice','bob','carol','dave','erin','frank','gina'] loop
    insert into auth.users (id, email, raw_user_meta_data)
    values (test.uid(n), n || '@example.test', jsonb_build_object('full_name', initcap(n)));
  end loop;

  perform test.as_user('alice'); v_acme := public.create_organization('Acme Ltd', 'acme');
  perform test.as_user('erin');  perform public.create_organization('Globex', 'globex');

  foreach v_pair slice 1 in array array[['gina','admin'],['bob','manager'],['carol','employee'],['dave','viewer']] loop
    perform test.as_user('alice');
    insert into public.invitations (org_id, email, role_id, invited_by)
    values (v_acme, v_pair[1] || '@example.test', test.role_id('acme', v_pair[2]), test.uid('alice'))
    returning token into v_tok;
    perform test.as_user(v_pair[1]);
    perform public.accept_invitation(v_tok);
  end loop;
  perform test.as_admin();
end $$;
