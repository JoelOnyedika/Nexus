-- CRM, projects/kanban, approvals, notifications, comments, files, storage.
begin;
select test.fixture();

do $$
declare
  v_acme    uuid := test.org('acme');
  v_globex  uuid := test.org('globex');
  v_lead    uuid := test.stage_id('acme', 'Lead');
  v_won     uuid := test.stage_id('acme', 'Won');
  v_pipe    uuid;
  v_deal    uuid;
  v_gcontact uuid;
  v_contact uuid;
  v_proj    uuid;
  v_proj2   uuid;
  v_task    uuid;
  v_ap      uuid;
  v_ap2     uuid;
  v_status  text;
  v_closed  timestamptz;
  n         int;
begin
  select pipeline_id into v_pipe from public.pipeline_stages where id = v_lead;

  raise notice '--- CRM permissions';
  perform test.as_user('carol');
  insert into public.contacts (org_id, full_name, email) values (v_acme, 'John Buyer', 'john@buyer.test')
  returning id into v_contact;
  perform test.ok(v_contact is not null, 'employee can create a contact (crm.write)');
  delete from public.contacts where id = v_contact; get diagnostics n = row_count;
  perform test.eq(n::text, '0', 'employee cannot delete contacts (no crm.delete)');
  perform test.as_user('bob');
  delete from public.contacts where id = v_contact; get diagnostics n = row_count;
  perform test.eq(n::text, '1', 'manager can delete contacts (crm.delete)');

  perform test.as_user('carol');
  insert into public.deals (org_id, pipeline_id, stage_id, title, value, owner_id, position)
  values (v_acme, v_pipe, v_lead, 'Lekki 3-bed', 50000, test.uid('carol'), 1000) returning id into v_deal;

  perform test.as_user('dave');
  perform test.eq((select count(*) from public.deals)::text, '1', 'viewer can read deals (crm.read)');
  perform test.throws(format($q$insert into public.deals (org_id, pipeline_id, stage_id, title)
    values (%L, %L, %L, 'Nope')$q$, v_acme, v_pipe, v_lead), '42501', 'viewer cannot create deals');

  raise notice '--- cross-tenant attacks on CRM';
  perform test.as_user('erin');
  perform test.eq((select count(*) from public.deals)::text, '0', 'Globex user sees none of Acme''s deals');
  perform test.throws(format($q$insert into public.deals (org_id, pipeline_id, stage_id, title)
    values (%L, %L, %L, 'Injected')$q$, v_acme, v_pipe, v_lead), '42501', 'Globex user cannot write into Acme');
  update public.deals set title = 'pwned' where id = v_deal; get diagnostics n = row_count;
  perform test.eq(n::text, '0', 'Globex user cannot update an Acme deal');
  delete from public.deals where id = v_deal; get diagnostics n = row_count;
  perform test.eq(n::text, '0', 'Globex user cannot delete an Acme deal');
  insert into public.contacts (org_id, full_name) values (v_globex, 'Globex Contact') returning id into v_gcontact;

  perform test.as_admin();
  perform test.throws(format($q$update public.deals set contact_id = %L where id = %L$q$, v_gcontact, v_deal), '23503',
    'a deal cannot reference another workspace''s contact (composite FK, even bypassing RLS)');
  perform test.as_user('alice');
  insert into public.pipelines (org_id, name) values (v_acme, 'Partnerships');
  insert into public.pipeline_stages (org_id, pipeline_id, name, position)
  select v_acme, id, 'Intro', 1000 from public.pipelines where org_id = v_acme and name = 'Partnerships';
  perform test.as_admin();
  perform test.throws(format($q$update public.deals set stage_id = (select id from public.pipeline_stages where name = 'Intro') where id = %L$q$, v_deal),
    '23503', 'a deal cannot sit in a stage that belongs to another pipeline');

  raise notice '--- deal lifecycle';
  perform test.as_user('carol');
  update public.deals set stage_id = v_won where id = v_deal;
  select status, closed_at into v_status, v_closed from public.deals where id = v_deal;
  perform test.eq(v_status, 'won', 'moving a deal to a Won stage marks it won');
  perform test.ok(v_closed is not null, 'closed_at is stamped automatically');
  update public.deals set stage_id = v_lead where id = v_deal;
  select status, closed_at into v_status, v_closed from public.deals where id = v_deal;
  perform test.eq(v_status, 'open', 'moving it back re-opens the deal');
  perform test.ok(v_closed is null, 'closed_at is cleared when re-opened');

  raise notice '--- projects, kanban, tasks';
  perform test.as_user('carol');
  perform test.throws(format($q$insert into public.projects (org_id, name) values (%L, 'Rogue')$q$, v_acme), '42501',
                      'employee cannot create projects (no projects.write)');
  perform test.as_user('bob');
  insert into public.projects (org_id, name, owner_id) values (v_acme, 'Website revamp', test.uid('bob')) returning id into v_proj;
  insert into public.projects (org_id, name) values (v_acme, 'Office move') returning id into v_proj2;
  perform test.eq((select count(*) from public.board_columns where project_id = v_proj)::text, '4', 'a new project gets 4 default kanban columns');

  insert into public.tasks (org_id, project_id, column_id, title, assignee_id, position)
  values (v_acme, v_proj, test.column_id(v_proj, 'To do'), 'Design homepage', test.uid('carol'), 1000) returning id into v_task;
  perform test.as_user('carol');
  update public.tasks set column_id = test.column_id(v_proj, 'Done') where id = v_task;
  perform test.ok((select completed_at from public.tasks where id = v_task) is not null, 'dragging a task to Done stamps completed_at');
  update public.tasks set column_id = test.column_id(v_proj, 'In progress') where id = v_task;
  perform test.ok((select completed_at from public.tasks where id = v_task) is null, 'dragging it back clears completed_at');
  perform test.throws(format($q$update public.tasks set column_id = %L where id = %L$q$, test.column_id(v_proj2, 'To do'), v_task),
    '23503', 'a task cannot be moved into another project''s column');

  perform test.as_admin();
  perform test.throws(format($q$update public.tasks set assignee_id = %L where id = %L$q$, test.uid('frank'), v_task),
    '23503', 'a task can only be assigned to a member of the same workspace');

  perform test.as_user('dave');
  perform test.throws(format($q$insert into public.tasks (org_id, project_id, column_id, title)
    values (%L, %L, %L, 'x')$q$, v_acme, v_proj, test.column_id(v_proj, 'To do')), '42501', 'viewer cannot create tasks');

  raise notice '--- approvals';
  perform test.as_user('carol');
  insert into public.approvals (org_id, type, title, amount) values (v_acme, 'expense', 'Client dinner', 150)
  returning id into v_ap;
  perform test.throws(format($q$select public.decide_approval(%L, 'approved')$q$, v_ap), '42501',
                      'an employee cannot decide approvals');
  perform test.throws(format($q$insert into public.approvals (org_id, title, requested_by, status)
    values (%L, 'forged', %L, 'approved')$q$, v_acme, test.uid('carol')), '42501', 'a request cannot be created pre-approved');
  perform test.throws(format($q$insert into public.approvals (org_id, title, requested_by)
    values (%L, 'as bob', %L)$q$, v_acme, test.uid('bob')), '42501', 'a request cannot be filed in someone else''s name');

  perform test.as_user('dave');
  perform test.throws(format($q$insert into public.approvals (org_id, title) values (%L, 'viewer request')$q$, v_acme),
    '42501', 'a viewer cannot raise approval requests');

  perform test.as_user('bob');
  perform test.eq((select count(*) from public.approvals where id = v_ap)::text, '1', 'a manager can see everyone''s requests');
  update public.approvals set status = 'approved' where id = v_ap; get diagnostics n = row_count;
  perform test.eq(n::text, '0', 'approvals cannot be changed with a raw UPDATE');
  perform test.eq((public.decide_approval(v_ap, 'approved', 'Looks fine')).status, 'approved', 'a manager can approve');
  perform test.throws(format($q$select public.decide_approval(%L, 'rejected')$q$, v_ap), '55000',
                      'an approval can be decided only once');

  insert into public.approvals (org_id, title) values (v_acme, 'Manager''s own request') returning id into v_ap2;
  perform test.throws(format($q$select public.decide_approval(%L, 'approved')$q$, v_ap2), '42501',
                      'nobody can approve their own request');
  perform test.as_user('gina');
  perform test.eq((public.decide_approval(v_ap2, 'rejected', 'Not now')).status, 'rejected', 'a different approver can decide it');

  perform test.as_user('carol');
  insert into public.approvals (org_id, title) values (v_acme, 'Second request') returning id into v_ap2;
  perform test.eq((public.cancel_approval(v_ap2)).status, 'cancelled', 'a requester can cancel their pending request');
  perform test.as_user('bob');
  perform test.as_user('carol');
  perform test.eq((select count(*) from public.approvals where requested_by = test.uid('bob'))::text, '0',
                  'an employee cannot see other people''s requests');

  raise notice '--- notifications';
  perform test.as_admin();
  perform test.ok((select count(*) from public.notifications where user_id = test.uid('bob') and type = 'approval.requested') >= 1,
                  'approvers are notified of a new request');
  perform test.eq((select count(*) from public.notifications where user_id = test.uid('dave') and type = 'approval.requested')::text, '0',
                  'people who cannot approve are not notified');
  perform test.eq((select count(*) from public.notifications where user_id = test.uid('carol') and type = 'approval.requested')::text, '0',
                  'the requester is not notified about their own request');
  perform test.eq((select count(*) from public.notifications where user_id = test.uid('carol') and type = 'approval.decided')::text, '1',
                  'the requester is notified of the decision');
  perform test.as_user('bob');
  perform test.eq((select count(*) from public.notifications where user_id = test.uid('carol'))::text, '0',
                  'notifications are private: bob cannot read carol''s');
  perform test.as_user('carol');
  update public.notifications set read_at = now() where user_id = test.uid('carol') and type = 'approval.decided';
  perform test.ok(true, 'users can mark their own notifications read');
  perform test.as_admin();
  perform test.ok((select count(*) from public.notifications where user_id = test.uid('carol') and type = 'task.assigned') = 1,
                  'task assignment notifies the assignee');

  raise notice '--- comments';
  perform test.as_user('carol');
  insert into public.comments (org_id, entity_type, entity_id, body) values (v_acme, 'deal', v_deal, 'Sent the quote');
  perform test.ok(true, 'a member can comment');
  perform test.throws(format($q$insert into public.comments (org_id, entity_type, entity_id, author_id, body)
    values (%L, 'deal', %L, %L, 'forged')$q$, v_acme, v_deal, test.uid('alice')), '42501', 'comments cannot be written in someone else''s name');
  perform test.as_user('erin');
  perform test.throws(format($q$insert into public.comments (org_id, entity_type, entity_id, body)
    values (%L, 'deal', %L, 'intruder')$q$, v_acme, v_deal), '42501', 'outsiders cannot comment on Acme records');

  raise notice '--- files and storage';
  perform test.as_user('carol');
  insert into public.files (org_id, path, name, size_bytes) values (v_acme, v_acme || '/brochure.pdf', 'brochure.pdf', 1024);
  perform test.ok(true, 'employee can register an uploaded file');
  perform test.as_admin();
  perform test.throws(format($q$insert into public.files (org_id, path, name, size_bytes) values (%L, %L, 'x', 1)$q$,
    v_acme, v_globex || '/x.pdf'), '23514', 'file path must live inside the owning workspace folder');
  perform test.as_user('dave');
  perform test.throws(format($q$insert into public.files (org_id, path, name, size_bytes) values (%L, %L, 'x', 1)$q$,
    v_acme, v_acme || '/y.pdf'), '42501', 'viewer cannot upload');

  perform test.as_user('carol');
  insert into storage.objects (bucket_id, name) values ('org-files', v_acme || '/brochure.pdf');
  perform test.ok(true, 'employee can upload into the workspace folder');
  perform test.throws(format($q$insert into storage.objects (bucket_id, name) values ('org-files', %L)$q$, v_globex || '/steal.pdf'),
    '42501', 'employee cannot upload into another workspace''s folder');
  perform test.throws($q$insert into storage.objects (bucket_id, name) values ('org-files', 'not-a-uuid/x.pdf')$q$,
    '42501', 'malformed folder names are refused, not crashed on');
  perform test.as_user('dave');
  perform test.eq((select count(*) from storage.objects)::text, '1', 'any member can read the workspace files');
  perform test.as_user('erin');
  perform test.eq((select count(*) from storage.objects)::text, '0', 'outsiders cannot read the workspace files');

  raise notice '--- dashboards';
  perform test.as_user('carol');
  insert into public.dashboards (org_id, name, owner_id, layout) values (v_acme, 'My view', test.uid('carol'), '[]');
  perform test.ok(true, 'a member can save a personal dashboard layout');
  perform test.throws(format($q$insert into public.dashboards (org_id, name, is_default) values (%L, 'Shared', true)$q$, v_acme),
    '42501', 'only dashboard managers can edit shared dashboards');
  perform test.as_user('bob');
  perform test.eq((select count(*) from public.dashboards where owner_id = test.uid('carol'))::text, '0',
                  'personal dashboards are private');
end $$;

rollback;
