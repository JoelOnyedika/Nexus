# Nexus

Multi-tenant business operating system: a company signs up, creates a workspace,
invites employees and runs CRM, projects, approvals and automations in one place.
Built to run entirely on free tiers.

## Architecture

```
React + TypeScript (Vercel)
        │  supabase-js  (JWT)
        ▼
Supabase ── Auth ── Postgres 17 ── Realtime ── Storage ── Edge Functions
                       │              (live        (files)    (e-mail,
                       │            notifications)            worker)
                       └─ pg_cron  → workflow worker, due-task reminders
```

There is deliberately **no custom API server**. The security boundary is the
database: every rule below is enforced by Postgres itself, so a bug in the UI or
a stolen anon key cannot cross a tenant boundary.

| Concern | How it is solved |
|---|---|
| Multi-tenancy | `org_id` on every table + Row Level Security on every table |
| Cross-tenant integrity | Composite foreign keys (`(role_id, org_id) → roles(id, org_id)`), so a row can only reference rows of its own tenant |
| RBAC | Permission catalogue → per-workspace roles → `app.has_permission(org, perm)` used by every policy; custom roles supported |
| Privilege escalation | Triggers: last-owner protection, only owners grant/revoke owner, owner permissions fixed |
| Approvals | State transitions only through RPCs (`decide_approval`): permission check, no self-approval, single decision |
| Audit log | Trigger-written, append-only (privileges revoked + immutability trigger), secrets stripped |
| Workflow engine | Event → queued run → worker with retries/back-off, failure surfaced, loop protection |
| Notifications | Rows + Supabase Realtime (respects RLS) |
| Files | Private Storage bucket, folder per workspace, storage policies reuse the same permission helpers |

## Repository layout

```
supabase/migrations/   schema, RLS, triggers, RPCs (apply in order)
supabase/tests/        SQL test-suite (150 assertions, impersonates real users)
supabase/functions/    Edge Functions (e-mail sender, worker)      [next]
web/                   React app                                    [next]
```

## Running the database tests

Needs any PostgreSQL 15+ you can create databases on.

```bash
export ADMIN_URL=postgresql://postgres:postgres@localhost:5432/postgres
supabase/tests/run.sh
```

The runner builds a throw-away database, emulates the pieces of Supabase the
migrations depend on (`tests/shim.sql`), applies every migration, then runs each
`*.test.sql`. Tests log in as `alice`, `bob`… (`test.as_user('bob')`), which sets
the same `authenticated` role and JWT claims PostgREST sets in production, and
then try to break the rules.

## Free-tier deployment map

| Piece | Service | Notes |
|---|---|---|
| Frontend | Vercel (Hobby) | static Vite build |
| Database, Auth, Realtime, Storage, Edge Functions, cron | Supabase (Free) | one project |
| Transactional e-mail | Brevo (300/day) or Resend (100/day) | Brevo can send from a single verified address with no domain |
| Cache / rate-limits (optional) | Upstash Redis (Free) | called from Edge Functions |

## Status

- [x] Tenancy, RBAC, invitations, departments, teams
- [x] CRM (companies, contacts, pipelines, deals), projects, kanban, tasks
- [x] Approvals, notifications, comments, files, dashboards
- [x] Audit log, workflow engine, analytics RPC, global search, entity timelines
- [x] Database test-suite
- [~] Web app: auth, onboarding, invites, shell and Overview dashboard done; CRM, projects, approvals, team, automations next
- [ ] Edge Functions (e-mail delivery, workflow worker)
- [ ] Demo data + one-click demo workspace
- [ ] Deployment guide
