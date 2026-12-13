-- Tenancy, invitations, role guards. Every test runs as a real impersonated user.
begin;
select test.fixture();

do $$
declare
  v_acme   uuid := test.org('acme');
  v_globex uuid := test.org('globex');
  v_tok    text;
  v_old    text;
  n        int;
begin
  raise notice '--- tenant isolation';
  perform test.as_user('alice');
  perform test.eq((select count(*) from public.organizations)::text, '1', 'alice sees exactly her own workspace');
  perform test.eq((select count(*) from public.organizations where id = v_globex)::text, '0', 'alice cannot read Globex');
  perform test.eq((select count(*) from public.roles where org_id = v_globex)::text, '0', 'alice cannot read Globex roles');
  perform test.eq((select count(*) from public.memberships where org_id = v_globex)::text, '0', 'alice cannot read Globex members');
  perform test.eq((select count(*) from public.profiles where id = test.uid('erin'))::text, '0', 'alice cannot see a stranger''s profile');
  perform test.eq((select count(*) from public.profiles where id = test.uid('carol'))::text, '1', 'alice can see a colleague''s profile');

  perform test.as_user('erin');
  perform test.eq((select count(*) from public.memberships)::text, '1', 'erin sees only her own roster');

  perform test.as_user('frank');
  perform test.eq((select count(*) from public.organizations)::text, '0', 'a user with no workspace sees nothing');

  perform test.as_anon();
  perform test.throws('select count(*) from public.organizations', '42501', 'anonymous API role cannot read tables');
  perform test.throws('select * from public.memberships', '42501', 'anonymous API role cannot read memberships');

  raise notice '--- workspace creation';
  perform test.as_user('alice');
  perform test.throws($q$insert into public.organizations (name, slug) values ('Evil', 'evil')$q$, '42501',
                      'direct INSERT into organizations is refused (must use create_organization)');
  perform test.throws($q$select public.create_organization('Acme Again', 'acme')$q$, '23505', 'workspace slugs are unique');
  perform test.throws($q$select public.create_organization('Bad', 'Bad Slug!')$q$, '23514', 'invalid slug is rejected');
  perform test.as_anon();
  perform test.throws($q$select public.create_organization('Anon Co', 'anon-co')$q$, '42501', 'anonymous cannot create a workspace');

  perform test.as_user('alice');
  perform test.eq((select count(*) from public.roles where org_id = v_acme)::text, '5', 'a new workspace gets 5 default roles');
  perform test.eq(
    (select count(*) from public.role_permissions rp join public.roles r on r.id = rp.role_id
      where r.org_id = v_acme and r.key = 'owner')::text,
    (select count(*) from public.permissions)::text, 'owner role holds every permission');
  perform test.eq(
    (select count(*) from public.role_permissions rp join public.roles r on r.id = rp.role_id
      where r.org_id = v_acme and r.key = 'viewer')::text, '4', 'viewer role is read-only (4 permissions)');
  perform test.eq((select count(*) from public.pipeline_stages where org_id = v_acme)::text, '6', 'new workspace gets a default sales pipeline');

  raise notice '--- invitations';
  perform test.as_admin();
  select token into v_old from public.invitations where email = 'bob@example.test';

  perform test.as_user('alice');
  insert into public.invitations (org_id, email, role_id, invited_by)
  values (v_acme, 'zed@example.test', test.role_id('acme', 'employee'), test.uid('alice'))
  returning token into v_tok;

  perform test.as_anon();
  perform test.eq((select count(*) from public.preview_invitation(v_tok))::text, '1', 'invite page can preview a pending token before login');
  perform test.eq((select count(*) from public.preview_invitation('nope'))::text, '0', 'unknown token previews nothing');
  perform test.eq((select count(*) from public.preview_invitation(v_old))::text, '0', 'an already-accepted token previews nothing');

  perform test.as_user('bob');
  perform test.throws(format($q$select public.accept_invitation(%L)$q$, v_old), 'P0002', 'an accepted invitation cannot be replayed');

  perform test.as_user('carol');
  perform test.throws(format($q$select public.accept_invitation(%L)$q$, v_tok), '42501',
                      'a leaked token is useless to a different email address');

  perform test.as_admin();
  update public.invitations set expires_at = now() - interval '1 day' where token = v_tok;
  insert into auth.users (id, email) values (gen_random_uuid(), 'zed@example.test');
  perform test.as_user('frank');
  perform test.throws(format($q$select public.accept_invitation(%L)$q$, v_tok), 'P0002', 'expired invitations are refused');

  perform test.as_user('dave');
  perform test.throws(format($q$insert into public.invitations (org_id, email, role_id, invited_by)
    values (%L, 'x@example.test', %L, %L)$q$, v_acme, test.role_id('acme', 'viewer'), test.uid('dave')),
    '42501', 'a viewer cannot invite people');

  perform test.as_user('gina');
  perform test.throws(format($q$insert into public.invitations (org_id, email, role_id, invited_by)
    values (%L, 'boss@example.test', %L, %L)$q$, v_acme, test.role_id('acme', 'owner'), test.uid('gina')),
    '42501', 'an admin cannot invite someone as owner');

  perform test.as_user('alice');
  perform test.throws(format($q$insert into public.invitations (org_id, email, role_id, invited_by)
    values (%L, 'x@example.test', %L, %L)$q$, v_acme, test.role_id('globex', 'admin'), test.uid('alice')),
    '23503', 'an invitation cannot use another workspace''s role');

  raise notice '--- cross-tenant integrity (enforced by the database itself)';
  perform test.as_admin();
  perform test.throws(format($q$update public.memberships set role_id = %L where org_id = %L and user_id = %L$q$,
    test.role_id('globex', 'admin'), v_acme, test.uid('carol')), '23503',
    'a membership cannot be given another workspace''s role, even bypassing RLS');

  raise notice '--- roles and permissions';
  perform test.as_user('alice');
  insert into public.roles (org_id, key, name) values (v_acme, 'sales_rep', 'Sales rep');
  perform test.ok(true, 'owner can create a custom role');
  delete from public.roles where org_id = v_acme and key = 'viewer'; get diagnostics n = row_count;
  perform test.eq(n::text, '0', 'system roles cannot be deleted');
  perform test.throws(format($q$delete from public.role_permissions where role_id = %L and permission = 'org.delete'$q$,
    test.role_id('acme', 'owner')), '42501', 'owner permissions are fixed, even for the owner');

  perform test.as_user('dave');
  perform test.throws(format($q$insert into public.roles (org_id, key, name) values (%L, 'x_role', 'X')$q$, v_acme), '42501',
                      'a viewer cannot create roles');
  perform test.as_user('carol');
  update public.organizations set name = 'Hacked' where id = v_acme; get diagnostics n = row_count;
  perform test.eq(n::text, '0', 'an employee cannot rename the workspace');
  perform test.as_user('gina');
  update public.organizations set name = 'Acme Holdings' where id = v_acme; get diagnostics n = row_count;
  perform test.eq(n::text, '1', 'an admin can rename the workspace');
  delete from public.organizations where id = v_acme; get diagnostics n = row_count;
  perform test.eq(n::text, '0', 'an admin cannot delete the workspace (org.delete is owner-only)');

  raise notice '--- ownership safety';
  perform test.as_user('alice');
  perform test.throws(format($q$delete from public.memberships where org_id = %L and user_id = %L$q$, v_acme, test.uid('alice')),
    '23514', 'the last owner cannot leave');
  perform test.throws(format($q$update public.memberships set role_id = %L where org_id = %L and user_id = %L$q$,
    test.role_id('acme', 'admin'), v_acme, test.uid('alice')), '23514', 'the last owner cannot be demoted');

  perform test.as_user('gina');
  perform test.throws(format($q$update public.memberships set role_id = %L where org_id = %L and user_id = %L$q$,
    test.role_id('acme', 'owner'), v_acme, test.uid('gina')), '42501', 'an admin cannot promote themselves to owner');

  perform test.as_user('alice');
  update public.memberships set role_id = test.role_id('acme', 'owner') where org_id = v_acme and user_id = test.uid('bob');
  perform test.ok(true, 'an owner can promote another owner');
  perform test.as_user('gina');
  perform test.throws(format($q$update public.memberships set role_id = %L where org_id = %L and user_id = %L$q$,
    test.role_id('acme', 'employee'), v_acme, test.uid('bob')), '42501', 'an admin cannot demote an owner');
  perform test.as_user('alice');
  delete from public.memberships where org_id = v_acme and user_id = test.uid('alice');
  perform test.ok(true, 'an owner may leave once another owner exists');

  raise notice '--- suspension';
  perform test.as_user('bob');
  update public.memberships set status = 'suspended' where org_id = v_acme and user_id = test.uid('dave');
  perform test.as_user('dave');
  perform test.eq((select count(*) from public.organizations)::text, '0', 'a suspended member loses all access immediately');
end $$;

rollback;
