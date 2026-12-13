-- =============================================================================
-- Nexus · Migration 2 · Business domain
--   CRM · Projects & Kanban · Approvals · Notifications · Files · Workflows ·
--   Dashboards · Comments
--
-- Every child table repeats org_id and uses composite foreign keys, so a row
-- can only ever reference rows of its own tenant. Users referenced as
-- owner/assignee must be *members of that same organization*.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- CRM
-- -----------------------------------------------------------------------------
create table public.companies (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.organizations(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 120),
  domain     text,
  industry   text,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, org_id)
);
create index companies_org_idx on public.companies (org_id, name);

create table public.contacts (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.organizations(id) on delete cascade,
  company_id uuid,
  full_name  text not null check (char_length(full_name) between 1 and 120),
  email      text,
  phone      text,
  job_title  text,
  owner_id   uuid,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, org_id),
  foreign key (company_id, org_id) references public.companies(id, org_id)
    on delete set null (company_id),
  foreign key (org_id, owner_id) references public.memberships(org_id, user_id)
    on delete set null (owner_id)
);
create index contacts_org_idx on public.contacts (org_id, full_name);

create table public.pipelines (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.organizations(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 80),
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  unique (id, org_id)
);
create unique index pipelines_one_default_idx on public.pipelines (org_id) where is_default;

create table public.pipeline_stages (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null,
  pipeline_id     uuid not null,
  name            text not null check (char_length(name) between 1 and 60),
  position        double precision not null,
  win_probability int not null default 0 check (win_probability between 0 and 100),
  kind            text not null default 'open' check (kind in ('open', 'won', 'lost')),
  created_at      timestamptz not null default now(),
  unique (id, org_id),
  unique (id, pipeline_id),
  foreign key (pipeline_id, org_id) references public.pipelines(id, org_id) on delete cascade
);
create index pipeline_stages_idx on public.pipeline_stages (pipeline_id, position);

create table public.deals (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organizations(id) on delete cascade,
  pipeline_id    uuid not null,
  stage_id       uuid not null,
  contact_id     uuid,
  company_id     uuid,
  title          text not null check (char_length(title) between 1 and 160),
  value          numeric(14, 2) not null default 0 check (value >= 0),
  currency       text not null default 'USD' check (currency ~ '^[A-Z]{3}$'),
  owner_id       uuid,
  -- Fractional ordering: dragging a card between two others sets
  -- position = (above + below) / 2, so one UPDATE moves one row.
  position       double precision not null default 0,
  expected_close date,
  status         text not null default 'open' check (status in ('open', 'won', 'lost')),
  closed_at      timestamptz,
  created_by     uuid default auth.uid() references auth.users(id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (id, org_id),
  foreign key (pipeline_id, org_id) references public.pipelines(id, org_id) on delete cascade,
  foreign key (stage_id, pipeline_id) references public.pipeline_stages(id, pipeline_id),
  foreign key (contact_id, org_id) references public.contacts(id, org_id) on delete set null (contact_id),
  foreign key (company_id, org_id) references public.companies(id, org_id) on delete set null (company_id),
  foreign key (org_id, owner_id) references public.memberships(org_id, user_id) on delete set null (owner_id)
);
create index deals_board_idx on public.deals (org_id, stage_id, position);
create index deals_owner_idx on public.deals (org_id, owner_id);

-- status/closed_at always follow the stage the deal sits in
create or replace function app.deal_sync_stage() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_kind text;
begin
  select kind into v_kind from public.pipeline_stages where id = new.stage_id;
  new.status := case v_kind when 'won' then 'won' when 'lost' then 'lost' else 'open' end;
  if v_kind in ('won', 'lost') then
    new.closed_at := coalesce(case when tg_op = 'UPDATE' then old.closed_at end, now());
  else
    new.closed_at := null;
  end if;
  return new;
end $$;
create trigger deals_sync_stage before insert or update of stage_id on public.deals
  for each row execute function app.deal_sync_stage();

-- -----------------------------------------------------------------------------
-- Projects, kanban boards, tasks
-- -----------------------------------------------------------------------------
create table public.projects (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organizations(id) on delete cascade,
  name          text not null check (char_length(name) between 1 and 120),
  description   text,
  status        text not null default 'active'
                check (status in ('planning', 'active', 'on_hold', 'completed')),
  owner_id      uuid,
  department_id uuid,
  start_date    date,
  due_date      date,
  created_by    uuid default auth.uid() references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, org_id),
  check (due_date is null or start_date is null or due_date >= start_date),
  foreign key (org_id, owner_id) references public.memberships(org_id, user_id)
    on delete set null (owner_id),
  foreign key (department_id, org_id) references public.departments(id, org_id)
    on delete set null (department_id)
);
create index projects_org_idx on public.projects (org_id, status);

create table public.board_columns (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null,
  project_id uuid not null,
  name       text not null check (char_length(name) between 1 and 60),
  position   double precision not null,
  is_done    boolean not null default false,
  created_at timestamptz not null default now(),
  unique (id, org_id),
  unique (id, project_id),
  foreign key (project_id, org_id) references public.projects(id, org_id) on delete cascade
);
create index board_columns_idx on public.board_columns (project_id, position);

create table public.tasks (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null,
  project_id   uuid not null,
  column_id    uuid not null,
  title        text not null check (char_length(title) between 1 and 200),
  description  text,
  priority     text not null default 'medium' check (priority in ('low', 'medium', 'high', 'urgent')),
  assignee_id  uuid,
  due_date     date,
  position     double precision not null default 0,
  completed_at timestamptz,
  created_by   uuid default auth.uid() references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (id, org_id),
  foreign key (project_id, org_id) references public.projects(id, org_id) on delete cascade,
  -- the column must belong to the same project (which implies the same tenant)
  foreign key (column_id, project_id) references public.board_columns(id, project_id),
  foreign key (org_id, assignee_id) references public.memberships(org_id, user_id)
    on delete set null (assignee_id)
);
create index tasks_board_idx    on public.tasks (project_id, column_id, position);
create index tasks_assignee_idx on public.tasks (org_id, assignee_id) where completed_at is null;
create index tasks_due_idx      on public.tasks (org_id, due_date)    where completed_at is null;

create or replace function app.task_sync_done() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_done boolean;
begin
  select is_done into v_done from public.board_columns where id = new.column_id;
  if v_done then
    new.completed_at := coalesce(case when tg_op = 'UPDATE' then old.completed_at end, now());
  else
    new.completed_at := null;
  end if;
  return new;
end $$;
create trigger tasks_sync_done before insert or update of column_id on public.tasks
  for each row execute function app.task_sync_done();

-- A new project starts with a usable board
create or replace function app.project_default_columns() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.board_columns (org_id, project_id, name, position, is_done) values
    (new.org_id, new.id, 'To do',       1000, false),
    (new.org_id, new.id, 'In progress', 2000, false),
    (new.org_id, new.id, 'Review',      3000, false),
    (new.org_id, new.id, 'Done',        4000, true);
  return new;
end $$;
create trigger projects_default_columns after insert on public.projects
  for each row execute function app.project_default_columns();

-- -----------------------------------------------------------------------------
-- Comments (shared by deals, tasks, projects, approvals, contacts)
-- -----------------------------------------------------------------------------
create table public.comments (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  entity_type text not null check (entity_type in ('deal', 'task', 'project', 'approval', 'contact')),
  entity_id   uuid not null,
  author_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  body        text not null check (char_length(body) between 1 and 4000),
  created_at  timestamptz not null default now()
);
create index comments_entity_idx on public.comments (org_id, entity_type, entity_id, created_at);

-- -----------------------------------------------------------------------------
-- Approvals
-- -----------------------------------------------------------------------------
create table public.approvals (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organizations(id) on delete cascade,
  type          text not null default 'custom'
                check (type in ('expense', 'leave', 'purchase', 'discount', 'custom')),
  title         text not null check (char_length(title) between 1 and 160),
  description   text,
  amount        numeric(14, 2) check (amount is null or amount >= 0),
  payload       jsonb not null default '{}',
  requested_by  uuid not null default auth.uid() references auth.users(id) on delete cascade,
  status        text not null default 'pending'
                check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  decided_by    uuid references auth.users(id) on delete set null,
  decided_at    timestamptz,
  decision_note text,
  created_at    timestamptz not null default now(),
  check ((status in ('approved', 'rejected')) = (decided_at is not null))
);
create index approvals_queue_idx on public.approvals (org_id, status, created_at desc);
create index approvals_requester_idx on public.approvals (requested_by);

-- Deciding is a state transition with business rules, so it is an RPC, not a
-- raw UPDATE: permission, no self-approval, single decision.
create or replace function public.decide_approval(p_id uuid, p_decision text, p_note text default null)
returns public.approvals language plpgsql security definer set search_path = '' as $$
declare v public.approvals;
begin
  if p_decision not in ('approved', 'rejected') then
    raise exception 'decision must be approved or rejected' using errcode = '22023';
  end if;
  select * into v from public.approvals where id = p_id for update;
  if not found or not app.is_member(v.org_id) then
    raise exception 'approval not found' using errcode = 'P0002';
  end if;
  if not app.has_permission(v.org_id, 'approvals.decide') then
    raise exception 'you are not allowed to decide approvals' using errcode = '42501';
  end if;
  if v.requested_by = auth.uid() then
    raise exception 'you cannot decide your own request' using errcode = '42501';
  end if;
  if v.status <> 'pending' then
    raise exception 'this request has already been %', v.status using errcode = '55000';
  end if;
  update public.approvals
     set status = p_decision, decided_by = auth.uid(), decided_at = now(),
         decision_note = nullif(btrim(p_note), '')
   where id = p_id
  returning * into v;
  return v;
end $$;

create or replace function public.cancel_approval(p_id uuid)
returns public.approvals language plpgsql security definer set search_path = '' as $$
declare v public.approvals;
begin
  select * into v from public.approvals where id = p_id for update;
  if not found or v.requested_by is distinct from auth.uid() then
    raise exception 'approval not found' using errcode = 'P0002';
  end if;
  if v.status <> 'pending' then
    raise exception 'this request has already been %', v.status using errcode = '55000';
  end if;
  update public.approvals set status = 'cancelled' where id = p_id returning * into v;
  return v;
end $$;

-- -----------------------------------------------------------------------------
-- Notifications (delivered live through Supabase Realtime)
-- -----------------------------------------------------------------------------
create table public.notifications (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.organizations(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  type       text not null,
  title      text not null,
  body       text,
  link       text,
  read_at    timestamptz,
  created_at timestamptz not null default now()
);
create index notifications_inbox_idx on public.notifications (user_id, org_id, created_at desc);
create index notifications_unread_idx on public.notifications (user_id, org_id) where read_at is null;

create or replace function app.notify(p_org uuid, p_user uuid, p_type text, p_title text,
                                      p_body text default null, p_link text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- only ever notify genuine members of that organization
  if exists (select 1 from public.memberships where org_id = p_org and user_id = p_user and status = 'active') then
    insert into public.notifications (org_id, user_id, type, title, body, link)
    values (p_org, p_user, p_type, p_title, p_body, p_link);
  end if;
end $$;

alter publication supabase_realtime add table public.notifications;

-- -----------------------------------------------------------------------------
-- Files (metadata; bytes live in Supabase Storage)
-- -----------------------------------------------------------------------------
create table public.files (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  path        text not null unique,                 -- <org_id>/<uuid>-<filename>
  name        text not null,
  size_bytes  bigint not null check (size_bytes >= 0),
  mime_type   text,
  entity_type text check (entity_type in ('deal', 'task', 'project', 'approval', 'contact', 'company')),
  entity_id   uuid,
  uploaded_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at  timestamptz not null default now(),
  check (path like org_id::text || '/%')
);
create index files_entity_idx on public.files (org_id, entity_type, entity_id);

-- -----------------------------------------------------------------------------
-- Workflow engine tables (logic lives in migration 3)
-- -----------------------------------------------------------------------------
create table public.workflows (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organizations(id) on delete cascade,
  name           text not null check (char_length(name) between 1 and 120),
  description    text,
  enabled        boolean not null default true,
  trigger_type   text not null check (trigger_type in (
                   'deal.stage_changed', 'deal.won', 'deal.lost', 'task.assigned',
                   'task.completed', 'approval.requested', 'approval.decided',
                   'member.joined')),
  trigger_config jsonb not null default '{}',
  conditions     jsonb not null default '[]' check (jsonb_typeof(conditions) = 'array'),
  actions        jsonb not null default '[]' check (jsonb_typeof(actions) = 'array'),
  created_by     uuid default auth.uid() references auth.users(id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (id, org_id)
);
create index workflows_trigger_idx on public.workflows (org_id, trigger_type) where enabled;

create table public.workflow_runs (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null,
  workflow_id   uuid not null,
  status        text not null default 'queued'
                check (status in ('queued', 'running', 'succeeded', 'failed')),
  event_type    text not null,
  event         jsonb not null default '{}',
  log           jsonb not null default '[]',
  error         text,
  attempts      int  not null default 0,
  max_attempts  int  not null default 3,
  run_after     timestamptz not null default now(),
  created_at    timestamptz not null default now(),
  started_at    timestamptz,
  finished_at   timestamptz,
  foreign key (workflow_id, org_id) references public.workflows(id, org_id) on delete cascade
);
create index workflow_runs_queue_idx on public.workflow_runs (run_after) where status = 'queued';
create index workflow_runs_org_idx   on public.workflow_runs (org_id, created_at desc);

-- Outgoing e-mail queue, drained by the `send-emails` Edge Function
create table public.email_outbox (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.organizations(id) on delete cascade,
  to_email   text not null,
  subject    text not null,
  body       text not null,
  status     text not null default 'queued' check (status in ('queued', 'sent', 'failed')),
  attempts   int  not null default 0,
  last_error text,
  created_at timestamptz not null default now(),
  sent_at    timestamptz
);
create index email_outbox_queue_idx on public.email_outbox (created_at) where status = 'queued';

-- -----------------------------------------------------------------------------
-- Dashboards: customisable widget layouts, personal / role-based / workspace
-- -----------------------------------------------------------------------------
create table public.dashboards (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.organizations(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 80),
  owner_id   uuid references auth.users(id) on delete cascade,   -- personal layout
  role_key   text,                                               -- role default
  is_default boolean not null default false,                     -- workspace default
  layout     jsonb not null default '[]' check (jsonb_typeof(layout) = 'array'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  -- exactly one scope per row
  check (((owner_id is not null)::int + (role_key is not null)::int + is_default::int) = 1)
);
create unique index dashboards_personal_idx on public.dashboards (org_id, owner_id) where owner_id is not null;
create unique index dashboards_role_idx     on public.dashboards (org_id, role_key) where role_key is not null;
create unique index dashboards_default_idx  on public.dashboards (org_id) where is_default;

-- updated_at maintenance
do $$
declare t text;
begin
  foreach t in array array['companies','contacts','deals','projects','tasks','workflows','dashboards'] loop
    execute format('create trigger %I before update on public.%I for each row execute function app.touch_updated_at()',
                   t || '_touch', t);
  end loop;
end $$;

-- =============================================================================
-- Defaults for every new workspace: a sales pipeline and a workspace dashboard
-- =============================================================================
create or replace function app.seed_org_defaults(p_org uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_pipeline uuid;
begin
  insert into public.pipelines (org_id, name, is_default)
  values (p_org, 'Sales pipeline', true) returning id into v_pipeline;

  insert into public.pipeline_stages (org_id, pipeline_id, name, position, win_probability, kind) values
    (p_org, v_pipeline, 'Lead',        1000,  10, 'open'),
    (p_org, v_pipeline, 'Qualified',   2000,  25, 'open'),
    (p_org, v_pipeline, 'Proposal',    3000,  50, 'open'),
    (p_org, v_pipeline, 'Negotiation', 4000,  75, 'open'),
    (p_org, v_pipeline, 'Won',         5000, 100, 'won'),
    (p_org, v_pipeline, 'Lost',        6000,   0, 'lost');

  insert into public.dashboards (org_id, name, is_default, layout) values
    (p_org, 'Workspace overview', true, jsonb_build_array(
      jsonb_build_object('id','kpis',      'type','kpi_row',        'x',0,'y',0, 'w',12,'h',2),
      jsonb_build_object('id','pipeline',  'type','pipeline_value', 'x',0,'y',2, 'w',6, 'h',4),
      jsonb_build_object('id','tasks',     'type','tasks_by_status','x',6,'y',2, 'w',6, 'h',4),
      jsonb_build_object('id','approvals', 'type','pending_approvals','x',0,'y',6,'w',6,'h',4),
      jsonb_build_object('id','activity',  'type','recent_activity','x',6,'y',6, 'w',6, 'h',4)));
end $$;

-- =============================================================================
-- Row Level Security
-- =============================================================================
do $$
declare t text;
begin
  foreach t in array array['companies','contacts','pipelines','pipeline_stages','deals','projects',
    'board_columns','tasks','comments','approvals','notifications','files','workflows',
    'workflow_runs','email_outbox','dashboards'] loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- CRM -----------------------------------------------------------------------
create policy companies_select on public.companies for select to authenticated
  using (app.has_permission(org_id, 'crm.read'));
create policy companies_insert on public.companies for insert to authenticated
  with check (app.has_permission(org_id, 'crm.write') and created_by = auth.uid());
create policy companies_update on public.companies for update to authenticated
  using (app.has_permission(org_id, 'crm.write')) with check (app.has_permission(org_id, 'crm.write'));
create policy companies_delete on public.companies for delete to authenticated
  using (app.has_permission(org_id, 'crm.delete'));

create policy contacts_select on public.contacts for select to authenticated
  using (app.has_permission(org_id, 'crm.read'));
create policy contacts_insert on public.contacts for insert to authenticated
  with check (app.has_permission(org_id, 'crm.write') and created_by = auth.uid());
create policy contacts_update on public.contacts for update to authenticated
  using (app.has_permission(org_id, 'crm.write')) with check (app.has_permission(org_id, 'crm.write'));
create policy contacts_delete on public.contacts for delete to authenticated
  using (app.has_permission(org_id, 'crm.delete'));

create policy pipelines_select on public.pipelines for select to authenticated
  using (app.has_permission(org_id, 'crm.read'));
create policy pipelines_write on public.pipelines for all to authenticated
  using (app.has_permission(org_id, 'crm.manage')) with check (app.has_permission(org_id, 'crm.manage'));

create policy stages_select on public.pipeline_stages for select to authenticated
  using (app.has_permission(org_id, 'crm.read'));
create policy stages_write on public.pipeline_stages for all to authenticated
  using (app.has_permission(org_id, 'crm.manage')) with check (app.has_permission(org_id, 'crm.manage'));

create policy deals_select on public.deals for select to authenticated
  using (app.has_permission(org_id, 'crm.read'));
create policy deals_insert on public.deals for insert to authenticated
  with check (app.has_permission(org_id, 'crm.write') and created_by = auth.uid());
create policy deals_update on public.deals for update to authenticated
  using (app.has_permission(org_id, 'crm.write')) with check (app.has_permission(org_id, 'crm.write'));
create policy deals_delete on public.deals for delete to authenticated
  using (app.has_permission(org_id, 'crm.delete'));

-- Projects ------------------------------------------------------------------
create policy projects_select on public.projects for select to authenticated
  using (app.has_permission(org_id, 'projects.read'));
create policy projects_insert on public.projects for insert to authenticated
  with check (app.has_permission(org_id, 'projects.write') and created_by = auth.uid());
create policy projects_update on public.projects for update to authenticated
  using (app.has_permission(org_id, 'projects.write')) with check (app.has_permission(org_id, 'projects.write'));
create policy projects_delete on public.projects for delete to authenticated
  using (app.has_permission(org_id, 'projects.delete'));

create policy columns_select on public.board_columns for select to authenticated
  using (app.has_permission(org_id, 'projects.read'));
create policy columns_write on public.board_columns for all to authenticated
  using (app.has_permission(org_id, 'projects.write')) with check (app.has_permission(org_id, 'projects.write'));

create policy tasks_select on public.tasks for select to authenticated
  using (app.has_permission(org_id, 'projects.read'));
create policy tasks_insert on public.tasks for insert to authenticated
  with check (app.has_permission(org_id, 'tasks.write') and created_by = auth.uid());
create policy tasks_update on public.tasks for update to authenticated
  using (app.has_permission(org_id, 'tasks.write')) with check (app.has_permission(org_id, 'tasks.write'));
create policy tasks_delete on public.tasks for delete to authenticated
  using (app.has_permission(org_id, 'tasks.write'));

-- Comments: any member may read and write their own; authors may delete theirs
create policy comments_select on public.comments for select to authenticated
  using (app.is_member(org_id));
create policy comments_insert on public.comments for insert to authenticated
  with check (app.is_member(org_id) and author_id = auth.uid());
create policy comments_delete on public.comments for delete to authenticated
  using (author_id = auth.uid() and app.is_member(org_id));

-- Approvals: no UPDATE/DELETE policy; transitions go through the RPCs above
create policy approvals_select on public.approvals for select to authenticated
  using (requested_by = auth.uid() or app.has_permission(org_id, 'approvals.read_all'));
create policy approvals_insert on public.approvals for insert to authenticated
  with check (app.has_permission(org_id, 'approvals.request')
              and requested_by = auth.uid() and status = 'pending');

-- Notifications: strictly personal
create policy notifications_select on public.notifications for select to authenticated
  using (user_id = auth.uid());
create policy notifications_update on public.notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy notifications_delete on public.notifications for delete to authenticated
  using (user_id = auth.uid());

-- Files
create policy files_select on public.files for select to authenticated
  using (app.is_member(org_id));
create policy files_insert on public.files for insert to authenticated
  with check (app.has_permission(org_id, 'files.upload') and uploaded_by = auth.uid());
create policy files_delete on public.files for delete to authenticated
  using (app.has_permission(org_id, 'files.delete') or uploaded_by = auth.uid());

-- Workflows: members can see what automations exist; only managers edit them
create policy workflows_select on public.workflows for select to authenticated
  using (app.is_member(org_id));
create policy workflows_write on public.workflows for all to authenticated
  using (app.has_permission(org_id, 'workflows.manage'))
  with check (app.has_permission(org_id, 'workflows.manage') and created_by = auth.uid());
create policy workflow_runs_select on public.workflow_runs for select to authenticated
  using (app.has_permission(org_id, 'workflows.manage'));
-- email_outbox: RLS on, no policies -> invisible to the API; service_role only

-- Dashboards
create policy dashboards_select on public.dashboards for select to authenticated
  using (app.is_member(org_id) and (owner_id is null or owner_id = auth.uid()));
create policy dashboards_personal on public.dashboards for all to authenticated
  using (owner_id = auth.uid() and app.is_member(org_id))
  with check (owner_id = auth.uid() and app.is_member(org_id));
create policy dashboards_shared on public.dashboards for all to authenticated
  using (owner_id is null and app.has_permission(org_id, 'dashboards.manage'))
  with check (owner_id is null and app.has_permission(org_id, 'dashboards.manage'));

-- =============================================================================
-- Storage: private bucket, folder per organization
-- =============================================================================
insert into storage.buckets (id, name, public) values ('org-files', 'org-files', false)
on conflict (id) do nothing;

create or replace function app.safe_uuid(p text) returns uuid
language plpgsql immutable as $$
begin
  return p::uuid;
exception when others then
  return null;
end $$;

create policy org_files_read on storage.objects for select to authenticated
  using (bucket_id = 'org-files' and app.is_member(app.safe_uuid((storage.foldername(name))[1])));
create policy org_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'org-files'
              and app.has_permission(app.safe_uuid((storage.foldername(name))[1]), 'files.upload'));
create policy org_files_delete on storage.objects for delete to authenticated
  using (bucket_id = 'org-files'
         and app.has_permission(app.safe_uuid((storage.foldername(name))[1]), 'files.delete'));

-- Grants for the objects above
revoke execute on function public.decide_approval(uuid, text, text) from public, anon;
revoke execute on function public.cancel_approval(uuid)             from public, anon;
grant  execute on function public.decide_approval(uuid, text, text) to authenticated;
grant  execute on function public.cancel_approval(uuid)             to authenticated;
revoke execute on all functions in schema app from public, anon;
grant  execute on all functions in schema app to authenticated, service_role;
