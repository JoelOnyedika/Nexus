-- Audit log, workflow engine, analytics, search, timelines, tenant deletion.
begin;
select test.fixture();

do $$
declare
  v_acme   uuid := test.org('acme');
  v_lead   uuid := test.stage_id('acme', 'Lead');
  v_won    uuid := test.stage_id('acme', 'Won');
  v_pipe   uuid;
  v_deal   uuid;
  v_small  uuid;
  v_wf     uuid;
  v_wf2    uuid;
  v_wf3    uuid;
  v_proj   uuid;
  v_run    uuid;
  v_status text;
  v_err    text;
  v_before bigint;
  n        int;
  j        jsonb;
begin
  select pipeline_id into v_pipe from public.pipeline_stages where id = v_lead;

  raise notice '--- audit log';
  perform test.as_user('carol');
  insert into public.deals (org_id, pipeline_id, stage_id, title, value, owner_id, position)
  values (v_acme, v_pipe, v_lead, 'Big Deal', 50000, test.uid('carol'), 1000) returning id into v_deal;
  update public.deals set value = 60000 where id = v_deal;
  perform test.eq((select count(*) from public.audit_logs)::text, '0', 'an employee cannot read the audit log');

  perform test.as_user('alice');
  perform test.eq((select count(*) from public.audit_logs where entity_type = 'deals' and entity_id = v_deal::text)::text, '2',
                  'insert + update of a deal are both audited');
  perform test.eq((select actor_id::text from public.audit_logs where entity_type = 'deals' and action = 'insert' and entity_id = v_deal::text),
                  test.uid('carol')::text, 'the audit row records who did it');
  perform test.eq((select changes -> 'value' ->> 0 from public.audit_logs where entity_type = 'deals' and action = 'update' and entity_id = v_deal::text),
                  '50000.00', 'updates store the old value...');
  perform test.eq((select changes -> 'value' ->> 1 from public.audit_logs where entity_type = 'deals' and action = 'update' and entity_id = v_deal::text),
                  '60000.00', '...and the new value');
  perform test.eq((select count(*) from public.audit_logs where changes ? 'token')::text, '0', 'invitation tokens never reach the audit log');
  perform test.ok((select count(*) from public.audit_logs where entity_type = 'invitations') > 0, 'invitations are audited');

  select count(*) into v_before from public.audit_logs;
  perform test.as_user('carol');
  update public.deals set position = 5000 where id = v_deal;
  perform test.as_user('alice');
  perform test.eq((select count(*) from public.audit_logs)::text, v_before::text, 'drag-and-drop position changes do not flood the log');

  perform test.throws('delete from public.audit_logs', '42501', 'owner cannot delete audit rows through the API');
  perform test.throws('update public.audit_logs set summary = ''x''', '42501', 'owner cannot edit audit rows through the API');
  perform test.throws('insert into public.audit_logs (org_id, action, entity_type) values (''' || v_acme || ''', ''insert'', ''forged'')',
                      '42501', 'clients cannot forge audit rows');
  perform test.as_admin();
  perform test.throws('delete from public.audit_logs', '42501', 'even a superuser is blocked by the append-only trigger');
  perform test.throws('update public.audit_logs set summary = ''x''', '42501', 'even a superuser cannot rewrite history');

  raise notice '--- workflow engine';
  perform test.as_user('alice');
  insert into public.workflows (org_id, name, trigger_type, conditions, actions) values (
    v_acme, 'Celebrate big wins', 'deal.won', '[{"field":"value","op":"gte","value":10000}]',
    '[{"type":"notify","to":"owner","title":"Won: {{title}}","body":"Value {{value}}"},
      {"type":"email","to":"owner","subject":"Congrats on {{title}}","body":"Great work"}]')
  returning id into v_wf;

  perform test.as_user('carol');
  perform test.throws(format($q$insert into public.workflows (org_id, name, trigger_type) values (%L, 'x', 'deal.won')$q$, v_acme),
                      '42501', 'an employee cannot create workflows');
  update public.deals set stage_id = v_won where id = v_deal;
  insert into public.deals (org_id, pipeline_id, stage_id, title, value, owner_id, position)
  values (v_acme, v_pipe, v_lead, 'Tiny Deal', 5000, test.uid('carol'), 2000) returning id into v_small;
  update public.deals set stage_id = v_won where id = v_small;

  perform test.as_admin();
  perform test.eq((select count(*) from public.workflow_runs where workflow_id = v_wf)::text, '1',
                  'only the deal that meets the condition (>= 10000) queues a run');
  perform test.eq(app.process_workflow_runs(10)::text, '1', 'the worker processes the queued run');
  perform test.eq((select status from public.workflow_runs where workflow_id = v_wf), 'succeeded', 'the run succeeds');
  perform test.eq((select title from public.notifications where user_id = test.uid('carol') and type = 'workflow'),
                  'Won: Big Deal', 'notify action renders {{title}} from the event');
  perform test.eq((select to_email || ' | ' || subject from public.email_outbox), 'carol@example.test | Congrats on Big Deal',
                  'email action queues a rendered message for the deal owner');
  perform test.eq(app.process_workflow_runs(10)::text, '0', 'a finished run is never executed twice');

  perform test.as_user('carol');
  perform test.eq((select count(*) from public.workflow_runs)::text, '0', 'employees cannot see workflow run logs');
  perform test.eq((select count(*) from public.email_outbox)::text, '0', 'nobody can read the email outbox through the API') ;
  perform test.as_user('alice');
  perform test.eq((select count(*) from public.workflow_runs)::text, '1', 'workflow managers can see run logs');

  raise notice '--- retries and failure visibility';
  perform test.as_user('alice');
  insert into public.workflows (org_id, name, trigger_type, actions)
  values (v_acme, 'Broken automation', 'member.joined', '[{"type":"explode"}]') returning id into v_wf2;
  perform test.as_admin();
  perform app.emit_event(v_acme, 'member.joined', '{"name":"Test"}');
  perform app.process_workflow_runs(10);
  select status, attempts::text into v_status, v_err from public.workflow_runs where workflow_id = v_wf2;
  perform test.eq(v_status || '/' || v_err, 'queued/1', 'first failure re-queues the run with back-off');
  perform test.eq(app.process_workflow_runs(10)::text, '0', 'a backed-off run is not retried before it is due');
  update public.workflow_runs set run_after = now() where workflow_id = v_wf2;
  perform app.process_workflow_runs(10);
  update public.workflow_runs set run_after = now() where workflow_id = v_wf2;
  perform app.process_workflow_runs(10);
  select status, error into v_status, v_err from public.workflow_runs where workflow_id = v_wf2;
  perform test.eq(v_status, 'failed', 'after max attempts the run is marked failed (never silently dropped)');
  perform test.ok(v_err like '%explode%', 'the failure reason is stored for the UI');

  raise notice '--- loop protection and create_task action';
  perform test.as_user('bob');
  insert into public.projects (org_id, name) values (v_acme, 'Onboarding') returning id into v_proj;
  perform test.as_user('alice');
  insert into public.workflows (org_id, name, trigger_type, actions)
  values (v_acme, 'Follow-up task', 'task.assigned',
          format('[{"type":"create_task","project_id":"%s","assignee":"assignee","title":"Follow up: {{title}}","due_in_days":2}]', v_proj)::jsonb)
  returning id into v_wf3;
  perform test.as_user('bob');
  insert into public.tasks (org_id, project_id, column_id, title, assignee_id, position)
  values (v_acme, v_proj, test.column_id(v_proj, 'To do'), 'Prepare contract', test.uid('carol'), 1000);
  perform test.as_admin();
  perform test.eq((select count(*) from public.workflow_runs where workflow_id = v_wf3)::text, '1', 'task assignment queues a run');
  perform app.process_workflow_runs(10);
  perform test.eq((select count(*) from public.tasks where project_id = v_proj)::text, '2', 'the create_task action created a follow-up task');
  perform test.eq((select count(*) from public.tasks where title = 'Follow up: Prepare contract' and due_date = current_date + 2)::text, '1',
                  'the new task has the rendered title and due date');
  perform test.eq((select count(*) from public.workflow_runs where workflow_id = v_wf3)::text, '1',
                  'the automation did not trigger itself (no infinite loop)');

  perform test.as_user('bob');
  perform test.throws(format($q$select public.test_workflow(%L)$q$, v_wf3), 'P0002', 'a manager without workflows.manage cannot test-run workflows');
  perform test.as_user('alice');
  perform test.ok(public.test_workflow(v_wf3, '{"title":"Sample","project_id":"x"}') is not null, 'a workflow manager can queue a test run');

  raise notice '--- analytics';
  perform test.as_user('dave');
  j := public.analytics_overview(v_acme);
  perform test.ok((j -> 'kpis' ->> 'headcount')::int = 5, 'viewers can read analytics (analytics.read)');
  perform test.eq(jsonb_array_length(j -> 'deals_by_stage')::text, '6', 'analytics returns one row per pipeline stage');
  perform test.eq((j -> 'kpis' ->> 'won_value_30d'), '65000.00', 'won value (50k + 5k, after the edit 60k + 5k) is summed');
  perform test.eq((j -> 'kpis' ->> 'win_rate'), '100.0', 'win rate is computed from closed deals');
  perform test.as_user('carol');
  perform test.throws(format($q$select public.analytics_overview(%L)$q$, v_acme), '42501', 'employees lack analytics.read');
  perform test.as_user('erin');
  perform test.throws(format($q$select public.analytics_overview(%L)$q$, v_acme), '42501', 'another workspace cannot read Acme analytics');

  raise notice '--- search';
  perform test.as_user('carol');
  perform test.ok((select count(*) from public.global_search(v_acme, 'big')) >= 1, 'search finds deals by title');
  perform test.ok((select count(*) from public.global_search(v_acme, 'carol')) >= 1, 'search finds colleagues');
  perform test.eq((select count(*) from public.global_search(v_acme, '%'))::text, '0', 'wildcard characters are escaped, not expanded');
  perform test.eq((select count(*) from public.global_search(v_acme, 'a'))::text, '0', 'one-character queries are ignored');
  perform test.as_user('erin');
  perform test.eq((select count(*) from public.global_search(v_acme, 'big'))::text, '0', 'search never crosses workspaces');

  raise notice '--- timeline';
  perform test.as_user('carol');
  insert into public.comments (org_id, entity_type, entity_id, body) values (v_acme, 'deal', v_deal, 'Quote sent');
  perform test.ok((select count(*) from public.entity_timeline('deal', v_deal) where kind = 'comment') = 1, 'timeline includes comments');
  perform test.ok((select count(*) from public.entity_timeline('deal', v_deal) where kind = 'event') >= 3, 'timeline includes audited changes');
  perform test.eq((select actor_name from public.entity_timeline('deal', v_deal) where kind = 'comment'), 'Carol', 'timeline shows who acted');
  perform test.as_user('erin');
  perform test.eq((select count(*) from public.entity_timeline('deal', v_deal))::text, '0', 'timelines never cross workspaces');

  raise notice '--- erasing a workspace';
  perform test.as_user('alice');
  delete from public.organizations where id = v_acme; get diagnostics n = row_count;
  perform test.eq(n::text, '1', 'the owner can delete the workspace');
  perform test.as_admin();
  perform test.eq((select count(*) from public.memberships where org_id = v_acme)::text, '0', 'members are removed with the workspace');
  perform test.eq((select count(*) from public.deals where org_id = v_acme)::text, '0', 'CRM data is removed with the workspace');
  perform test.eq((select count(*) from public.audit_logs where org_id = v_acme)::text, '0', 'the audit trail is erased with the tenant');
  perform test.eq((select count(*) from public.organizations where slug = 'globex')::text, '1', 'other workspaces are untouched');
end $$;

rollback;
