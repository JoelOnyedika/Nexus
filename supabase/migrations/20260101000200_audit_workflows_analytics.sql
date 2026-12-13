-- =============================================================================
-- Nexus · Migration 3 · Audit log · Notifications · Workflow engine ·
--                       Timelines · Analytics · Search
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Audit log: append-only, written by triggers, never by clients
-- -----------------------------------------------------------------------------
create table public.audit_logs (
  id          bigint generated always as identity primary key,
  org_id      uuid not null references public.organizations(id) on delete cascade,
  actor_id    uuid,                         -- no FK: history survives user deletion
  action      text not null check (action in ('insert', 'update', 'delete')),
  entity_type text not null,
  entity_id   text,
  summary     text,
  changes     jsonb,
  created_at  timestamptz not null default now()
);
create index audit_logs_org_idx    on public.audit_logs (org_id, created_at desc);
create index audit_logs_entity_idx on public.audit_logs (org_id, entity_type, entity_id, created_at desc);

alter table public.audit_logs enable row level security;
create policy audit_logs_select on public.audit_logs for select to authenticated
  using (app.has_permission(org_id, 'audit.read'));

-- Defence in depth: no API role may write at all, and a trigger blocks even
-- the table owner from rewriting history (except when a whole tenant is erased).
revoke insert, update, delete, truncate on public.audit_logs from authenticated, anon, service_role;

create or replace function app.audit_immutable() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'DELETE' and not exists (select 1 from public.organizations where id = old.org_id) then
    return old;     -- tenant deletion cascade
  end if;
  raise exception 'audit_logs is append-only' using errcode = '42501';
end $$;
create trigger audit_logs_immutable before update or delete on public.audit_logs
  for each row execute function app.audit_immutable();

create or replace function app.audit_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_row     jsonb := to_jsonb(coalesce(new, old));
  v_skip    text[] := array['updated_at', 'position', 'token'];  -- noise / secrets
  v_org     uuid;
  v_changes jsonb;
begin
  v_org := case tg_table_name when 'organizations' then (v_row ->> 'id')::uuid
                              else (v_row ->> 'org_id')::uuid end;

  -- Erasing a tenant cascades deletes AND "SET NULL" updates (tasks lose their
  -- assignee, deals their owner) into rows of an organization that is already
  -- gone. There is nothing left to audit against, so skip those.
  if tg_op <> 'INSERT' and not exists (select 1 from public.organizations where id = v_org) then
    return coalesce(new, old);
  end if;

  if tg_op = 'UPDATE' then
    select jsonb_object_agg(n.key, jsonb_build_array(o.value, n.value)) into v_changes
      from jsonb_each(to_jsonb(old)) o
      join jsonb_each(to_jsonb(new)) n using (key)
     where o.value is distinct from n.value and n.key <> all (v_skip);
    if v_changes is null then          -- only position/updated_at moved
      return new;
    end if;
  else
    v_changes := v_row - v_skip;
  end if;

  insert into public.audit_logs (org_id, actor_id, action, entity_type, entity_id, summary, changes)
  values (
    v_org, auth.uid(), lower(tg_op), tg_table_name,
    coalesce(v_row ->> 'id', v_row ->> 'role_id', v_row ->> 'team_id'),
    coalesce(v_row ->> 'name', v_row ->> 'title', v_row ->> 'full_name', v_row ->> 'email', v_row ->> 'type'),
    v_changes);
  return coalesce(new, old);
end $$;

do $$
declare t text;
begin
  foreach t in array array['organizations','roles','role_permissions','memberships','departments',
    'teams','team_members','invitations','companies','contacts','pipelines','pipeline_stages',
    'deals','projects','board_columns','tasks','approvals','workflows','files','dashboards'] loop
    execute format('create trigger %I after insert or update or delete on public.%I
                    for each row execute function app.audit_row()', t || '_audit', t);
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- Notifications to groups of people
-- -----------------------------------------------------------------------------
create or replace function app.notify_holders(p_org uuid, p_perm text, p_exclude uuid, p_type text,
                                              p_title text, p_body text default null, p_link text default null)
returns void language sql security definer set search_path = '' as $$
  insert into public.notifications (org_id, user_id, type, title, body, link)
  select distinct p_org, m.user_id, p_type, p_title, p_body, p_link
    from public.memberships m
    join public.role_permissions rp on rp.role_id = m.role_id
   where m.org_id = p_org and m.status = 'active' and rp.permission = p_perm
     and m.user_id is distinct from p_exclude
$$;

-- =============================================================================
-- Workflow engine
--   1. Domain triggers call app.emit_event()           -> rows in workflow_runs
--   2. app.process_workflow_runs() (pg_cron / worker)  -> executes the actions
--   Failures retry with exponential back-off, then land in status = 'failed'
--   where the UI shows them. Events produced *by* a workflow never start
--   another workflow (depth guard), so automations cannot loop.
-- =============================================================================
create or replace function app.workflow_conditions_match(p_conditions jsonb, p_event jsonb)
returns boolean language plpgsql immutable as $$
declare
  c      jsonb;
  v_a    numeric;
  v_e    numeric;
  v_ok   boolean;
  v_op   text;
  v_name text;
begin
  for c in select * from jsonb_array_elements(p_conditions) loop
    v_op := c ->> 'op';
    v_name := c ->> 'field';
    if v_op in ('gt', 'gte', 'lt', 'lte') then
      begin
        v_a := (p_event ->> v_name)::numeric;
        v_e := (c ->> 'value')::numeric;
      exception when others then
        return false;
      end;
      v_ok := case v_op when 'gt' then v_a > v_e when 'gte' then v_a >= v_e
                        when 'lt' then v_a < v_e else v_a <= v_e end;
    elsif v_op = 'eq' then
      v_ok := (p_event -> v_name) = (c -> 'value');
    elsif v_op = 'neq' then
      v_ok := (p_event -> v_name) is distinct from (c -> 'value');
    elsif v_op = 'contains' then
      v_ok := coalesce(p_event ->> v_name, '') ilike '%' || (c ->> 'value') || '%';
    else
      return false;                     -- unknown operator fails closed
    end if;
    if v_ok is not true then
      return false;
    end if;
  end loop;
  return true;
end $$;

create or replace function app.workflow_trigger_match(p_config jsonb, p_event jsonb)
returns boolean language sql immutable as $$
  -- every key in trigger_config must equal the same key in the event
  select not exists (
    select 1 from jsonb_each(p_config) k
     where (p_event -> k.key) is distinct from k.value)
$$;

create or replace function app.emit_event(p_org uuid, p_type text, p_event jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(nullif(current_setting('nexus.workflow_depth', true), ''), '0')::int > 0 then
    return;                             -- do not trigger workflows from workflows
  end if;
  insert into public.workflow_runs (org_id, workflow_id, event_type, event)
  select w.org_id, w.id, p_type, p_event
    from public.workflows w
   where w.org_id = p_org and w.enabled and w.trigger_type = p_type
     and app.workflow_trigger_match(w.trigger_config, p_event)
     and app.workflow_conditions_match(w.conditions, p_event);
end $$;

create or replace function app.render_template(p_tpl text, p_event jsonb) returns text
language plpgsql immutable as $$
declare r record; v text := coalesce(p_tpl, '');
begin
  for r in select key, value from jsonb_each_text(p_event) loop
    v := replace(v, '{{' || r.key || '}}', coalesce(r.value, ''));
  end loop;
  return v;
end $$;

create or replace function app.resolve_recipients(p_org uuid, p_spec text, p_event jsonb)
returns setof uuid language plpgsql stable security definer set search_path = '' as $$
declare v_key text;
begin
  if p_spec in ('owner', 'requester', 'assignee', 'actor', 'decider') then
    v_key := case p_spec when 'owner' then 'owner_id' when 'requester' then 'requested_by'
                         when 'assignee' then 'assignee_id' when 'actor' then 'actor_id'
                         else 'decided_by' end;
    return query
      select m.user_id from public.memberships m
       where m.org_id = p_org and m.status = 'active'
         and m.user_id = nullif(p_event ->> v_key, '')::uuid;
  elsif p_spec like 'role:%' then
    return query
      select m.user_id from public.memberships m
        join public.roles r on r.id = m.role_id
       where m.org_id = p_org and m.status = 'active' and r.key = substr(p_spec, 6);
  elsif p_spec like 'user:%' then
    return query
      select m.user_id from public.memberships m
       where m.org_id = p_org and m.status = 'active' and m.user_id = app.safe_uuid(substr(p_spec, 6));
  else
    raise exception 'unknown recipient "%"', p_spec;
  end if;
end $$;

create or replace function app.run_action(p_org uuid, p_action jsonb, p_event jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_type     text := p_action ->> 'type';
  v_to       text := coalesce(p_action ->> 'to', 'owner');
  v_user     uuid;
  v_email    text;
  v_project  uuid;
  v_col      uuid;
  v_pos      double precision;
  v_assignee uuid;
begin
  case v_type
    when 'notify' then
      for v_user in select * from app.resolve_recipients(p_org, v_to, p_event) loop
        perform app.notify(p_org, v_user, 'workflow',
                           app.render_template(p_action ->> 'title', p_event),
                           nullif(app.render_template(p_action ->> 'body', p_event), ''),
                           p_action ->> 'link');
      end loop;

    when 'email' then
      for v_user in select * from app.resolve_recipients(p_org, v_to, p_event) loop
        select u.email into v_email from auth.users u where u.id = v_user;
        if v_email is not null then
          insert into public.email_outbox (org_id, to_email, subject, body)
          values (p_org, v_email,
                  app.render_template(p_action ->> 'subject', p_event),
                  app.render_template(p_action ->> 'body', p_event));
        end if;
      end loop;

    when 'create_task' then
      v_project := app.safe_uuid(p_action ->> 'project_id');
      select id into v_col from public.board_columns
       where project_id = v_project and org_id = p_org order by position limit 1;
      if v_col is null then
        raise exception 'project % was not found in this workspace', p_action ->> 'project_id';
      end if;
      select coalesce(max(position), 0) + 1000 into v_pos from public.tasks where column_id = v_col;
      select u into v_assignee
        from app.resolve_recipients(p_org, coalesce(p_action ->> 'assignee', 'owner'), p_event) as u limit 1;
      insert into public.tasks (org_id, project_id, column_id, title, description, priority,
                                assignee_id, due_date, position)
      values (p_org, v_project, v_col,
              app.render_template(p_action ->> 'title', p_event),
              nullif(app.render_template(p_action ->> 'description', p_event), ''),
              coalesce(p_action ->> 'priority', 'medium'), v_assignee,
              case when p_action ? 'due_in_days'
                   then current_date + (p_action ->> 'due_in_days')::int end,
              v_pos);

    else
      raise exception 'unknown workflow action "%"', v_type;
  end case;
end $$;

create or replace function app.execute_workflow_run(p_run uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_run  public.workflow_runs;
  v_wf   public.workflows;
  v_act  jsonb;
  v_log  jsonb := '[]';
begin
  select * into v_run from public.workflow_runs where id = p_run for update;
  select * into v_wf  from public.workflows     where id = v_run.workflow_id;

  update public.workflow_runs
     set status = 'running', attempts = attempts + 1, started_at = coalesce(started_at, now())
   where id = p_run;

  perform set_config('nexus.workflow_depth', '1', true);
  begin                                 -- sub-transaction: a failing action undoes its siblings
    for v_act in select * from jsonb_array_elements(v_wf.actions) loop
      perform app.run_action(v_run.org_id, v_act, v_run.event);
      v_log := v_log || jsonb_build_array(jsonb_build_object('action', v_act ->> 'type', 'ok', true));
    end loop;
    update public.workflow_runs
       set status = 'succeeded', log = v_log, error = null, finished_at = now()
     where id = p_run;
  exception when others then
    if v_run.attempts + 1 >= v_run.max_attempts then
      update public.workflow_runs
         set status = 'failed', error = sqlerrm, finished_at = now()
       where id = p_run;
    else
      update public.workflow_runs
         set status = 'queued', error = sqlerrm,
             run_after = now() + (interval '1 minute' * power(2, v_run.attempts))
       where id = p_run;
    end if;
  end;
  perform set_config('nexus.workflow_depth', '0', true);
end $$;

create or replace function app.process_workflow_runs(p_limit int default 25, p_org uuid default null)
returns int language plpgsql security definer set search_path = '' as $$
declare r record; n int := 0;
begin
  for r in
    select id from public.workflow_runs
     where status = 'queued' and run_after <= now() and (p_org is null or org_id = p_org)
     order by created_at limit p_limit
       for update skip locked           -- safe with several workers at once
  loop
    perform app.execute_workflow_run(r.id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- Called by the UI right after an action so automations feel instant; the
-- scheduled job is the safety net that guarantees they run anyway.
create or replace function public.process_workflow_queue(p_org uuid) returns int
language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_member(p_org) then
    raise exception 'not a member of this workspace' using errcode = '42501';
  end if;
  return app.process_workflow_runs(20, p_org);
end $$;

-- "Run a test": queue a run with a sample event so a manager can see it work
create or replace function public.test_workflow(p_workflow uuid, p_event jsonb default '{}')
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_wf public.workflows; v_run uuid;
begin
  select * into v_wf from public.workflows where id = p_workflow;
  if not found or not app.has_permission(v_wf.org_id, 'workflows.manage') then
    raise exception 'workflow not found' using errcode = 'P0002';
  end if;
  insert into public.workflow_runs (org_id, workflow_id, event_type, event)
  values (v_wf.org_id, v_wf.id, v_wf.trigger_type,
          coalesce(p_event, '{}') || jsonb_build_object('actor_id', auth.uid(), 'test', true))
  returning id into v_run;
  return v_run;
end $$;

-- -----------------------------------------------------------------------------
-- Domain events -> notifications + workflow runs
-- -----------------------------------------------------------------------------
create or replace function app.domain_events() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_name  text;
begin
  if tg_table_name = 'approvals' then
    if tg_op = 'INSERT' then
      perform app.notify_holders(new.org_id, 'approvals.decide', new.requested_by, 'approval.requested',
                                 'Approval needed: ' || new.title,
                                 case when new.amount is not null then 'Amount: ' || new.amount end,
                                 '/approvals');
      perform app.emit_event(new.org_id, 'approval.requested', jsonb_build_object(
        'approval_id', new.id, 'title', new.title, 'amount', new.amount, 'type', new.type,
        'requested_by', new.requested_by, 'actor_id', v_actor));
    elsif old.status = 'pending' and new.status in ('approved', 'rejected') then
      perform app.notify(new.org_id, new.requested_by, 'approval.decided',
                         'Your request was ' || new.status || ': ' || new.title,
                         new.decision_note, '/approvals');
      perform app.emit_event(new.org_id, 'approval.decided', jsonb_build_object(
        'approval_id', new.id, 'title', new.title, 'amount', new.amount, 'status', new.status,
        'requested_by', new.requested_by, 'decided_by', new.decided_by, 'actor_id', v_actor));
    end if;

  elsif tg_table_name = 'deals' then
    if tg_op = 'UPDATE' and new.stage_id <> old.stage_id then
      perform app.emit_event(new.org_id, 'deal.stage_changed', jsonb_build_object(
        'deal_id', new.id, 'title', new.title, 'value', new.value, 'stage_id', new.stage_id,
        'from_stage_id', old.stage_id, 'owner_id', new.owner_id, 'actor_id', v_actor));
      if new.status = 'won' and old.status <> 'won' then
        perform app.emit_event(new.org_id, 'deal.won', jsonb_build_object(
          'deal_id', new.id, 'title', new.title, 'value', new.value,
          'owner_id', new.owner_id, 'actor_id', v_actor));
      elsif new.status = 'lost' and old.status <> 'lost' then
        perform app.emit_event(new.org_id, 'deal.lost', jsonb_build_object(
          'deal_id', new.id, 'title', new.title, 'value', new.value,
          'owner_id', new.owner_id, 'actor_id', v_actor));
      end if;
    end if;
    if new.owner_id is not null and new.owner_id is distinct from v_actor
       and (tg_op = 'INSERT' or new.owner_id is distinct from old.owner_id) then
      perform app.notify(new.org_id, new.owner_id, 'deal.assigned',
                         'You now own the deal "' || new.title || '"', null, '/crm');
    end if;

  elsif tg_table_name = 'tasks' then
    if new.assignee_id is not null
       and (tg_op = 'INSERT' or new.assignee_id is distinct from old.assignee_id) then
      if new.assignee_id is distinct from v_actor then
        perform app.notify(new.org_id, new.assignee_id, 'task.assigned',
                           'New task: ' || new.title, null, '/projects/' || new.project_id);
      end if;
      perform app.emit_event(new.org_id, 'task.assigned', jsonb_build_object(
        'task_id', new.id, 'title', new.title, 'project_id', new.project_id,
        'assignee_id', new.assignee_id, 'priority', new.priority, 'actor_id', v_actor));
    end if;
    if tg_op = 'UPDATE' and old.completed_at is null and new.completed_at is not null then
      perform app.emit_event(new.org_id, 'task.completed', jsonb_build_object(
        'task_id', new.id, 'title', new.title, 'project_id', new.project_id,
        'assignee_id', new.assignee_id, 'actor_id', v_actor));
    end if;

  elsif tg_table_name = 'memberships' and tg_op = 'INSERT' then
    select full_name into v_name from public.profiles where id = new.user_id;
    perform app.notify_holders(new.org_id, 'members.manage', new.user_id, 'member.joined',
                               coalesce(v_name, 'Someone') || ' joined the workspace', null, '/team');
    perform app.emit_event(new.org_id, 'member.joined', jsonb_build_object(
      'user_id', new.user_id, 'name', v_name, 'role_id', new.role_id, 'actor_id', v_actor));
  end if;
  return null;
end $$;

create trigger approvals_events   after insert or update on public.approvals
  for each row execute function app.domain_events();
create trigger deals_events       after insert or update on public.deals
  for each row execute function app.domain_events();
create trigger tasks_events       after insert or update on public.tasks
  for each row execute function app.domain_events();
create trigger memberships_events after insert on public.memberships
  for each row execute function app.domain_events();

-- Live boards and live approval queue
alter publication supabase_realtime add table public.deals, public.tasks, public.approvals, public.comments;

-- Daily digest-style reminder for tasks that are due or overdue (once per day per task)
create or replace function app.notify_due_tasks() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  insert into public.notifications (org_id, user_id, type, title, body, link)
  select t.org_id, t.assignee_id, 'task.due',
         case when t.due_date < current_date then 'Overdue: ' else 'Due today: ' end || t.title,
         null, '/projects/' || t.project_id
    from public.tasks t
   where t.completed_at is null and t.assignee_id is not null and t.due_date <= current_date
     and not exists (
       select 1 from public.notifications x
        where x.user_id = t.assignee_id and x.type = 'task.due'
          and x.link = '/projects/' || t.project_id and x.title like '%' || t.title
          and x.created_at::date = current_date);
  get diagnostics n = row_count;
  return n;
end $$;

-- Scheduled jobs (Supabase ships pg_cron; skipped silently where unavailable)
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('nexus-workflows', '* * * * *', 'select app.process_workflow_runs(50)');
    perform cron.schedule('nexus-due-tasks', '0 7 * * *', 'select app.notify_due_tasks()');
  end if;
end $$;

-- =============================================================================
-- Entity timeline: audit events + comments, newest first
-- =============================================================================
create or replace function public.entity_timeline(p_type text, p_id uuid)
returns table (kind text, occurred_at timestamptz, actor_id uuid, actor_name text,
               summary text, detail jsonb)
language plpgsql stable security definer set search_path = '' as $$
declare v_org uuid; v_table text;
begin
  case p_type
    when 'deal'     then select d.org_id into v_org from public.deals d    where d.id = p_id;  v_table := 'deals';
    when 'contact'  then select d.org_id into v_org from public.contacts d where d.id = p_id;  v_table := 'contacts';
    when 'task'     then select d.org_id into v_org from public.tasks d    where d.id = p_id;  v_table := 'tasks';
    when 'project'  then select d.org_id into v_org from public.projects d where d.id = p_id;  v_table := 'projects';
    when 'approval' then
      select d.org_id into v_org from public.approvals d
       where d.id = p_id and (d.requested_by = auth.uid() or app.has_permission(d.org_id, 'approvals.read_all'));
      v_table := 'approvals';
    else raise exception 'unsupported entity type "%"', p_type using errcode = '22023';
  end case;

  if v_org is null then return; end if;
  if p_type in ('deal', 'contact') and not app.has_permission(v_org, 'crm.read') then return; end if;
  if p_type in ('task', 'project') and not app.has_permission(v_org, 'projects.read') then return; end if;

  return query
    select 'event'::text, a.created_at, a.actor_id, pr.full_name,
           a.action || ' ' || a.entity_type, a.changes
      from public.audit_logs a
      left join public.profiles pr on pr.id = a.actor_id
     where a.org_id = v_org and a.entity_type = v_table and a.entity_id = p_id::text
    union all
    select 'comment'::text, c.created_at, c.author_id, pr.full_name, c.body, null::jsonb
      from public.comments c
      left join public.profiles pr on pr.id = c.author_id
     where c.org_id = v_org and c.entity_type = p_type and c.entity_id = p_id
    order by 2 desc;
end $$;

-- =============================================================================
-- Analytics: one round-trip for the whole dashboard
-- =============================================================================
create or replace function public.analytics_overview(p_org uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  if not app.has_permission(p_org, 'analytics.read') then
    raise exception 'you are not allowed to view analytics' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'kpis', jsonb_build_object(
      'open_deals',        (select count(*) from public.deals where org_id = p_org and status = 'open'),
      'pipeline_value',    (select coalesce(sum(value), 0) from public.deals where org_id = p_org and status = 'open'),
      'won_value_30d',     (select coalesce(sum(value), 0) from public.deals
                             where org_id = p_org and status = 'won' and closed_at >= now() - interval '30 days'),
      'win_rate',          (select case when count(*) filter (where status in ('won', 'lost')) = 0 then null
                                   else round(100.0 * count(*) filter (where status = 'won')
                                              / count(*) filter (where status in ('won', 'lost')), 1) end
                              from public.deals where org_id = p_org),
      'active_projects',   (select count(*) from public.projects where org_id = p_org and status = 'active'),
      'open_tasks',        (select count(*) from public.tasks where org_id = p_org and completed_at is null),
      'overdue_tasks',     (select count(*) from public.tasks
                             where org_id = p_org and completed_at is null and due_date < current_date),
      'pending_approvals', (select count(*) from public.approvals where org_id = p_org and status = 'pending'),
      'headcount',         (select count(*) from public.memberships where org_id = p_org and status = 'active')),

    'deals_by_stage', (
      select coalesce(jsonb_agg(jsonb_build_object('stage', s.name, 'count', agg.cnt, 'value', agg.val)
                                order by s.position), '[]'::jsonb)
        from public.pipeline_stages s
        join public.pipelines p on p.id = s.pipeline_id and p.is_default
        cross join lateral (select count(*) as cnt, coalesce(sum(d.value), 0) as val
                              from public.deals d where d.stage_id = s.id) agg
       where s.org_id = p_org),

    'won_by_month', (
      select coalesce(jsonb_agg(jsonb_build_object('month', to_char(m.month, 'Mon YY'), 'value', agg.val)
                                order by m.month), '[]'::jsonb)
        from generate_series(date_trunc('month', now()) - interval '5 months',
                             date_trunc('month', now()), interval '1 month') as m(month)
        cross join lateral (select coalesce(sum(d.value), 0) as val from public.deals d
                             where d.org_id = p_org and d.status = 'won'
                               and d.closed_at >= m.month and d.closed_at < m.month + interval '1 month') agg),

    'tasks_by_column', (
      select coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'count', x.cnt) order by x.ord), '[]'::jsonb)
        from (select c.name, count(t.id) as cnt, min(c.position) as ord
                from public.board_columns c
                left join public.tasks t on t.column_id = c.id
               where c.org_id = p_org group by c.name) x),

    'headcount_by_department', (
      select coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'count', x.cnt) order by x.cnt desc), '[]'::jsonb)
        from (select coalesce(d.name, 'Unassigned') as name, count(*) as cnt
                from public.memberships m
                left join public.departments d on d.id = m.department_id
               where m.org_id = p_org and m.status = 'active' group by 1) x),

    'approvals_by_status', (
      select coalesce(jsonb_object_agg(x.status, x.cnt), '{}'::jsonb)
        from (select status, count(*) as cnt from public.approvals where org_id = p_org group by status) x),

    'top_performers', (
      select coalesce(jsonb_agg(jsonb_build_object('user_id', x.owner_id, 'name', x.name,
                                                   'won_value', x.val, 'deals', x.cnt) order by x.val desc), '[]'::jsonb)
        from (select d.owner_id, pr.full_name as name, sum(d.value) as val, count(*) as cnt
                from public.deals d join public.profiles pr on pr.id = d.owner_id
               where d.org_id = p_org and d.status = 'won'
               group by d.owner_id, pr.full_name order by sum(d.value) desc limit 5) x)
  ) into v;
  return v;
end $$;

-- =============================================================================
-- Global search (SECURITY INVOKER: each table's RLS decides what you may see)
-- =============================================================================
create or replace function public.global_search(p_org uuid, p_q text)
returns table (kind text, id uuid, title text, subtitle text, link text)
language sql stable set search_path = '' as $$
  with q as (
    select '%' || replace(replace(replace(btrim(p_q), '\', '\\'), '%', '\%'), '_', '\_') || '%' as pat
  )
  select * from (
    (select 'contact'::text, c.id, c.full_name, c.email, '/crm'
       from public.contacts c, q where c.org_id = p_org and (c.full_name ilike q.pat or c.email ilike q.pat) limit 6)
    union all
    (select 'company', c.id, c.name, c.industry, '/crm'
       from public.companies c, q where c.org_id = p_org and c.name ilike q.pat limit 6)
    union all
    (select 'deal', d.id, d.title, d.value::text, '/crm'
       from public.deals d, q where d.org_id = p_org and d.title ilike q.pat limit 6)
    union all
    (select 'project', p.id, p.name, p.status, '/projects/' || p.id
       from public.projects p, q where p.org_id = p_org and p.name ilike q.pat limit 6)
    union all
    (select 'task', t.id, t.title, t.priority, '/projects/' || t.project_id
       from public.tasks t, q where t.org_id = p_org and t.title ilike q.pat limit 6)
    union all
    (select 'member', m.user_id, pr.full_name, m.job_title, '/team'
       from public.memberships m join public.profiles pr on pr.id = m.user_id, q
      where m.org_id = p_org and (pr.full_name ilike q.pat or m.job_title ilike q.pat) limit 6)
  ) r
  where char_length(btrim(p_q)) >= 2
$$;

-- =============================================================================
-- Function privileges
-- =============================================================================
revoke execute on function public.process_workflow_queue(uuid)   from public, anon;
revoke execute on function public.test_workflow(uuid, jsonb)     from public, anon;
revoke execute on function public.entity_timeline(text, uuid)    from public, anon;
revoke execute on function public.analytics_overview(uuid)       from public, anon;
revoke execute on function public.global_search(uuid, text)      from public, anon;
grant  execute on function public.process_workflow_queue(uuid)   to authenticated;
grant  execute on function public.test_workflow(uuid, jsonb)     to authenticated;
grant  execute on function public.entity_timeline(text, uuid)    to authenticated;
grant  execute on function public.analytics_overview(uuid)       to authenticated;
grant  execute on function public.global_search(uuid, text)      to authenticated;

-- Internal engine functions are not part of the API
revoke execute on all functions in schema app from public, anon, authenticated;
grant  execute on all functions in schema app to service_role;
-- ...except the RLS helpers, which policies evaluate as the calling role
grant  execute on function app.is_member(uuid), app.has_permission(uuid, text),
                           app.shares_org_with(uuid), app.is_owner(uuid), app.safe_uuid(text)
       to authenticated;
