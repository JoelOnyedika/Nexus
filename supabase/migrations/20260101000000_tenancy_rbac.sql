-- =============================================================================
-- Nexus · Migration 1 · Tenancy + RBAC
--
-- Model: every business row carries an org_id. Row Level Security (RLS) makes
-- Postgres itself refuse cross-tenant access, so a bug in application code
-- cannot leak another company's data.
--
-- Two ideas used throughout:
--   1. "app" schema  - private helper functions, never exposed through the API.
--   2. Composite foreign keys (child.org_id + child.parent_id -> parent.org_id +
--      parent.id) - the database refuses to link rows from two different
--      tenants even if a policy is forgotten.
-- =============================================================================

create schema if not exists app;
grant usage on schema app to authenticated, service_role;

-- The anonymous API role must never read tables directly.
alter default privileges in schema public revoke all on tables    from anon;
alter default privileges in schema public revoke all on sequences from anon;

-- -----------------------------------------------------------------------------
-- Generic helpers
-- -----------------------------------------------------------------------------
create or replace function app.touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end $$;

-- -----------------------------------------------------------------------------
-- Profiles: one row per auth user, created automatically on sign-up
-- -----------------------------------------------------------------------------
create table public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  full_name  text        not null default '',
  avatar_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger profiles_touch before update on public.profiles
  for each row execute function app.touch_updated_at();

create or replace function app.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, full_name)
  values (new.id, coalesce(new.raw_user_meta_data ->> 'full_name', split_part(new.email, '@', 1)));
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function app.handle_new_user();

-- -----------------------------------------------------------------------------
-- Organizations (a "workspace" / tenant)
-- -----------------------------------------------------------------------------
create table public.organizations (
  id         uuid primary key default gen_random_uuid(),
  name       text        not null check (char_length(name) between 2 and 80),
  slug       text        not null unique
             check (slug ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$'),
  logo_url   text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger organizations_touch before update on public.organizations
  for each row execute function app.touch_updated_at();

-- -----------------------------------------------------------------------------
-- RBAC: global permission catalogue + per-organization roles
-- -----------------------------------------------------------------------------
create table public.permissions (
  key         text primary key,
  description text not null
);

insert into public.permissions (key, description) values
  ('org.manage',        'Edit workspace name, logo and settings'),
  ('org.delete',        'Delete the entire workspace'),
  ('members.read',      'See the employee directory'),
  ('members.invite',    'Invite new employees'),
  ('members.manage',    'Change roles, departments and suspend employees'),
  ('roles.manage',      'Create custom roles and edit their permissions'),
  ('departments.manage','Create and edit departments and teams'),
  ('crm.read',          'View contacts, companies and deals'),
  ('crm.write',         'Create and edit contacts and deals'),
  ('crm.delete',        'Delete CRM records'),
  ('crm.manage',        'Configure sales pipelines and stages'),
  ('projects.read',     'View projects and boards'),
  ('projects.write',    'Create and edit projects'),
  ('projects.delete',   'Delete projects'),
  ('tasks.write',       'Create, move and edit tasks'),
  ('approvals.request', 'Submit requests for approval'),
  ('approvals.decide',  'Approve or reject requests'),
  ('approvals.read_all','See every approval request in the workspace'),
  ('workflows.manage',  'Create and edit automated workflows'),
  ('files.upload',      'Upload files'),
  ('files.delete',      'Delete files'),
  ('analytics.read',    'View analytics dashboards'),
  ('dashboards.manage', 'Create shared and role-specific dashboards'),
  ('audit.read',        'Read the audit log');

create table public.roles (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  key         text not null check (key ~ '^[a-z0-9_]{2,40}$'),
  name        text not null check (char_length(name) between 2 and 60),
  description text,
  is_system   boolean     not null default false,
  created_at  timestamptz not null default now(),
  unique (org_id, key),
  unique (id, org_id)            -- target for composite foreign keys
);

create table public.role_permissions (
  role_id    uuid not null,
  org_id     uuid not null,
  permission text not null references public.permissions(key) on delete cascade,
  primary key (role_id, permission),
  foreign key (role_id, org_id) references public.roles(id, org_id) on delete cascade
);

-- -----------------------------------------------------------------------------
-- Departments, teams
-- -----------------------------------------------------------------------------
create table public.departments (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  name        text not null check (char_length(name) between 2 and 60),
  description text,
  created_at  timestamptz not null default now(),
  unique (org_id, name),
  unique (id, org_id)
);

-- -----------------------------------------------------------------------------
-- Memberships: who belongs to which organization, with which role
-- -----------------------------------------------------------------------------
create table public.memberships (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organizations(id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  role_id       uuid not null,
  department_id uuid,
  job_title     text,
  status        text not null default 'active' check (status in ('active', 'suspended')),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (org_id, user_id),
  -- A membership can only use a role / department from its OWN organization.
  foreign key (role_id, org_id)       references public.roles(id, org_id),
  foreign key (department_id, org_id) references public.departments(id, org_id)
    on delete set null (department_id)
);
create index memberships_user_idx on public.memberships (user_id, org_id);
create index memberships_role_idx on public.memberships (role_id);
create trigger memberships_touch before update on public.memberships
  for each row execute function app.touch_updated_at();

create table public.teams (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organizations(id) on delete cascade,
  department_id uuid,
  name          text not null check (char_length(name) between 2 and 60),
  created_at    timestamptz not null default now(),
  unique (org_id, name),
  unique (id, org_id),
  foreign key (department_id, org_id) references public.departments(id, org_id)
    on delete set null (department_id)
);

create table public.team_members (
  team_id    uuid not null,
  user_id    uuid not null,
  org_id     uuid not null,
  created_at timestamptz not null default now(),
  primary key (team_id, user_id),
  foreign key (team_id, org_id)  references public.teams(id, org_id)            on delete cascade,
  -- Removing someone from the company removes them from every team too.
  foreign key (org_id, user_id)  references public.memberships(org_id, user_id) on delete cascade
);

-- -----------------------------------------------------------------------------
-- Invitations
-- -----------------------------------------------------------------------------
create table public.invitations (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  email       text not null check (email = lower(email) and email like '%_@_%'),
  role_id     uuid not null,
  token       text not null unique
              default replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''),
  status      text not null default 'pending'
              check (status in ('pending', 'accepted', 'revoked')),
  invited_by  uuid references auth.users(id) on delete set null,
  accepted_by uuid references auth.users(id) on delete set null,
  expires_at  timestamptz not null default now() + interval '7 days',
  created_at  timestamptz not null default now(),
  accepted_at timestamptz,
  foreign key (role_id, org_id) references public.roles(id, org_id)
);
create unique index invitations_one_pending_idx
  on public.invitations (org_id, email) where status = 'pending';

-- =============================================================================
-- Authorization helpers (SECURITY DEFINER so policies can read memberships
-- without recursing into memberships' own RLS)
-- =============================================================================
create or replace function app.is_member(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.memberships m
    where m.org_id = p_org and m.user_id = auth.uid() and m.status = 'active'
  )
$$;

create or replace function app.has_permission(p_org uuid, p_perm text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.memberships m
    join public.role_permissions rp on rp.role_id = m.role_id
    where m.org_id = p_org and m.user_id = auth.uid()
      and m.status = 'active' and rp.permission = p_perm
  )
$$;

create or replace function app.shares_org_with(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.memberships mine
    join public.memberships theirs on theirs.org_id = mine.org_id
    where mine.user_id = auth.uid() and mine.status = 'active'
      and theirs.user_id = p_user   and theirs.status = 'active'
  )
$$;

create or replace function app.is_owner(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.memberships m
    join public.roles r on r.id = m.role_id
    where m.org_id = p_org and m.user_id = auth.uid()
      and m.status = 'active' and r.key = 'owner'
  )
$$;

-- =============================================================================
-- Default roles for a new organization
-- =============================================================================
create or replace function app.seed_org_roles(p_org uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.roles (org_id, key, name, description, is_system) values
    (p_org, 'owner',    'Owner',    'Full control, including deleting the workspace', true),
    (p_org, 'admin',    'Admin',    'Manage people, roles and every module',          true),
    (p_org, 'manager',  'Manager',  'Lead teams, run projects and approve requests',  true),
    (p_org, 'employee', 'Employee', 'Day-to-day work in CRM, projects and tasks',     true),
    (p_org, 'viewer',   'Viewer',   'Read-only access',                               true);

  insert into public.role_permissions (role_id, org_id, permission)
  select r.id, p_org, p.key
  from public.roles r
  join public.permissions p on (
        r.key = 'owner'
     or (r.key = 'admin'    and p.key <> 'org.delete')
     or (r.key = 'manager'  and p.key in (
          'members.read','crm.read','crm.write','crm.delete','crm.manage','projects.read',
          'projects.write','projects.delete','tasks.write','approvals.request',
          'approvals.decide','approvals.read_all','files.upload','files.delete',
          'analytics.read','dashboards.manage'))
     or (r.key = 'employee' and p.key in (
          'members.read','crm.read','crm.write','projects.read','tasks.write',
          'approvals.request','files.upload'))
     or (r.key = 'viewer'   and p.key in (
          'members.read','crm.read','projects.read','analytics.read'))
  )
  where r.org_id = p_org;
end $$;

-- Hook replaced in later migrations (default pipeline, widgets, ...).
create or replace function app.seed_org_defaults(p_org uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  null;
end $$;

-- =============================================================================
-- RPCs: the only supported way to create a workspace or join one
-- =============================================================================
create or replace function public.create_organization(p_name text, p_slug text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_uid  uuid := auth.uid();
  v_org  uuid;
  v_role uuid;
begin
  if v_uid is null then
    raise exception 'authentication required' using errcode = '28000';
  end if;

  insert into public.organizations (name, slug, created_by)
  values (btrim(p_name), lower(btrim(p_slug)), v_uid)
  returning id into v_org;

  perform app.seed_org_roles(v_org);
  select id into v_role from public.roles where org_id = v_org and key = 'owner';

  insert into public.memberships (org_id, user_id, role_id) values (v_org, v_uid, v_role);
  perform app.seed_org_defaults(v_org);
  return v_org;
end $$;

-- Safe preview for the "accept invite" page. Reachable before login; the token
-- is a 64-hex-character secret, and only minimal fields are returned.
create or replace function public.preview_invitation(p_token text)
returns table (org_name text, email text, role_name text, expires_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select o.name, i.email, r.name, i.expires_at
  from public.invitations i
  join public.organizations o on o.id = i.org_id
  join public.roles r on r.id = i.role_id
  where i.token = p_token and i.status = 'pending' and i.expires_at > now()
$$;

create or replace function public.accept_invitation(p_token text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_email text := lower(auth.jwt() ->> 'email');
  v_inv   public.invitations;
begin
  if v_uid is null then
    raise exception 'authentication required' using errcode = '28000';
  end if;

  select * into v_inv from public.invitations where token = p_token for update;
  if not found or v_inv.status <> 'pending' or v_inv.expires_at <= now() then
    raise exception 'this invitation is invalid or has expired' using errcode = 'P0002';
  end if;
  -- The token alone is not enough: it must be used by the invited address.
  if v_inv.email is distinct from v_email then
    raise exception 'this invitation was sent to a different email address' using errcode = '42501';
  end if;

  insert into public.memberships (org_id, user_id, role_id)
  values (v_inv.org_id, v_uid, v_inv.role_id)
  on conflict (org_id, user_id) do nothing;

  update public.invitations
     set status = 'accepted', accepted_by = v_uid, accepted_at = now()
   where id = v_inv.id;

  return v_inv.org_id;
end $$;

-- =============================================================================
-- Guards: rules RLS alone cannot express
-- =============================================================================
-- A workspace may never be left without an active owner, and only owners may
-- hand out or take away the owner role (no self-promotion by admins).
create or replace function app.guard_membership() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_owner_role uuid;
  v_remaining  int;
  v_actor      uuid := auth.uid();
begin
  -- Cascading delete of the whole organization: nothing to protect.
  if tg_op = 'DELETE' and not exists (select 1 from public.organizations where id = old.org_id) then
    return old;
  end if;

  select id into v_owner_role from public.roles
   where org_id = coalesce(new.org_id, old.org_id) and key = 'owner';

  if tg_op in ('UPDATE', 'DELETE') and old.role_id = v_owner_role and old.status = 'active'
     and (tg_op = 'DELETE' or new.role_id <> v_owner_role or new.status <> 'active') then
    select count(*) into v_remaining from public.memberships
     where org_id = old.org_id and role_id = v_owner_role and status = 'active' and id <> old.id;
    if v_remaining = 0 then
      raise exception 'a workspace must keep at least one active owner' using errcode = '23514';
    end if;
  end if;

  -- Only owners may touch the owner role (service-role calls have no actor).
  if v_actor is not null and tg_op = 'UPDATE'
     and (old.role_id = v_owner_role or new.role_id = v_owner_role)
     and old.role_id is distinct from new.role_id
     and not app.is_owner(old.org_id) then
    raise exception 'only an owner can grant or revoke the owner role' using errcode = '42501';
  end if;

  if v_actor is not null and tg_op = 'DELETE' and old.role_id = v_owner_role
     and old.user_id <> v_actor and not app.is_owner(old.org_id) then
    raise exception 'only an owner can remove an owner' using errcode = '42501';
  end if;

  return coalesce(new, old);
end $$;

create trigger memberships_guard before update or delete on public.memberships
  for each row execute function app.guard_membership();

create or replace function app.guard_invitation() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not app.is_owner(new.org_id)
     and exists (select 1 from public.roles where id = new.role_id and key = 'owner') then
    raise exception 'only an owner can invite another owner' using errcode = '42501';
  end if;
  return new;
end $$;

create trigger invitations_guard before insert or update of role_id on public.invitations
  for each row execute function app.guard_invitation();

-- The owner role always holds every permission; nobody can strip it.
-- Deliberately SECURITY INVOKER: current_user is the role executing the
-- statement. Direct API writes run as 'authenticated'; our own SECURITY DEFINER
-- functions (seeding a workspace) and FK cascades run as the table owner, so
-- only client writes are restricted, and a client cannot spoof current_user.
create or replace function app.guard_owner_permissions() returns trigger
language plpgsql set search_path = '' as $$
declare v_role uuid := coalesce(new.role_id, old.role_id);
begin
  if current_user in ('authenticated', 'anon')
     and exists (select 1 from public.roles where id = v_role and key = 'owner') then
    raise exception 'the owner role permissions are fixed' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;

create trigger role_permissions_guard before insert or update or delete on public.role_permissions
  for each row execute function app.guard_owner_permissions();

-- =============================================================================
-- Row Level Security
-- =============================================================================
alter table public.profiles         enable row level security;
alter table public.organizations    enable row level security;
alter table public.permissions      enable row level security;
alter table public.roles            enable row level security;
alter table public.role_permissions enable row level security;
alter table public.departments      enable row level security;
alter table public.memberships      enable row level security;
alter table public.teams            enable row level security;
alter table public.team_members     enable row level security;
alter table public.invitations      enable row level security;

-- profiles: yourself, or colleagues in a shared workspace
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or app.shares_org_with(id));
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- organizations: created only through create_organization()
create policy orgs_select on public.organizations for select to authenticated
  using (app.is_member(id));
create policy orgs_update on public.organizations for update to authenticated
  using (app.has_permission(id, 'org.manage')) with check (app.has_permission(id, 'org.manage'));
create policy orgs_delete on public.organizations for delete to authenticated
  using (app.has_permission(id, 'org.delete'));

-- permission catalogue is public reference data for signed-in users
create policy permissions_select on public.permissions for select to authenticated using (true);

-- roles
create policy roles_select on public.roles for select to authenticated
  using (app.is_member(org_id));
create policy roles_insert on public.roles for insert to authenticated
  with check (app.has_permission(org_id, 'roles.manage') and not is_system);
create policy roles_update on public.roles for update to authenticated
  using (app.has_permission(org_id, 'roles.manage') and not is_system)
  with check (app.has_permission(org_id, 'roles.manage') and not is_system);
create policy roles_delete on public.roles for delete to authenticated
  using (app.has_permission(org_id, 'roles.manage') and not is_system);

create policy role_permissions_select on public.role_permissions for select to authenticated
  using (app.is_member(org_id));
create policy role_permissions_write on public.role_permissions for all to authenticated
  using (app.has_permission(org_id, 'roles.manage'))
  with check (app.has_permission(org_id, 'roles.manage'));

-- departments and teams
create policy departments_select on public.departments for select to authenticated
  using (app.is_member(org_id));
create policy departments_write on public.departments for all to authenticated
  using (app.has_permission(org_id, 'departments.manage'))
  with check (app.has_permission(org_id, 'departments.manage'));

create policy teams_select on public.teams for select to authenticated
  using (app.is_member(org_id));
create policy teams_write on public.teams for all to authenticated
  using (app.has_permission(org_id, 'departments.manage'))
  with check (app.has_permission(org_id, 'departments.manage'));

create policy team_members_select on public.team_members for select to authenticated
  using (app.is_member(org_id));
create policy team_members_write on public.team_members for all to authenticated
  using (app.has_permission(org_id, 'departments.manage'))
  with check (app.has_permission(org_id, 'departments.manage'));

-- memberships: no INSERT policy -> rows appear only via the RPCs above
create policy memberships_select on public.memberships for select to authenticated
  using (app.has_permission(org_id, 'members.read') or user_id = auth.uid());
create policy memberships_update on public.memberships for update to authenticated
  using (app.has_permission(org_id, 'members.manage'))
  with check (app.has_permission(org_id, 'members.manage'));
create policy memberships_delete on public.memberships for delete to authenticated
  using (app.has_permission(org_id, 'members.manage') or user_id = auth.uid());

-- invitations
create policy invitations_select on public.invitations for select to authenticated
  using (app.has_permission(org_id, 'members.invite'));
create policy invitations_insert on public.invitations for insert to authenticated
  with check (app.has_permission(org_id, 'members.invite') and invited_by = auth.uid());
create policy invitations_update on public.invitations for update to authenticated
  using (app.has_permission(org_id, 'members.invite'))
  with check (app.has_permission(org_id, 'members.invite'));
create policy invitations_delete on public.invitations for delete to authenticated
  using (app.has_permission(org_id, 'members.invite'));

-- =============================================================================
-- Function privileges: SQL functions are executable by PUBLIC unless revoked
-- =============================================================================
revoke execute on all functions in schema app from public, anon;
grant  execute on all functions in schema app to authenticated, service_role;

revoke execute on function public.create_organization(text, text) from public, anon;
revoke execute on function public.accept_invitation(text)         from public, anon;
grant  execute on function public.create_organization(text, text) to authenticated;
grant  execute on function public.accept_invitation(text)         to authenticated;
grant  execute on function public.preview_invitation(text)        to anon, authenticated;
