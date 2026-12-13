import { useQuery } from '@tanstack/react-query';
import { Bar, BarChart, CartesianGrid, Cell, Pie, PieChart, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts';
import { Avatar, Badge, Card, CardHeader, EmptyState } from '@/components/ui';
import { money, moneyCompact, number, timeAgo } from '@/lib/format';
import { supabase, unwrap } from '@/lib/supabase';
import type { Analytics, Approval, AuditLog, WidgetType } from '@/lib/types';

export const WIDGETS: Record<WidgetType, { title: string; defaultWidth: 6 | 12 }> = {
  kpi_row: { title: 'Key numbers', defaultWidth: 12 },
  pipeline_value: { title: 'Pipeline by stage', defaultWidth: 6 },
  won_by_month: { title: 'Revenue won', defaultWidth: 6 },
  tasks_by_status: { title: 'Tasks by column', defaultWidth: 6 },
  pending_approvals: { title: 'Approvals', defaultWidth: 6 },
  recent_activity: { title: 'Recent activity', defaultWidth: 6 },
  headcount: { title: 'Headcount by department', defaultWidth: 6 },
  top_performers: { title: 'Top performers', defaultWidth: 6 },
};

const c = (v: string) => `rgb(var(--${v}))`;
const PALETTE = ['accent', 'info', 'success', 'warn', 'danger'].map(c);
const tip = { contentStyle: { background: c('surface'), border: `1px solid ${c('line')}`, borderRadius: 10, fontSize: 12, color: c('ink') }, cursor: { fill: c('sunken') } };
const axis = { stroke: c('subtle'), fontSize: 12, tickLine: false, axisLine: false } as const;

function Kpi({ label, value, tone }: { label: string; value: string; tone?: 'danger' }) {
  return (
    <Card className="p-4">
      <p className="text-xs font-medium text-muted">{label}</p>
      <p className={`mt-1.5 text-2xl font-semibold tracking-tight ${tone === 'danger' ? 'text-danger' : ''}`}>{value}</p>
    </Card>
  );
}

function Chart({ children, empty }: { children: React.ReactNode; empty: boolean }) {
  if (empty) return <div className="p-5"><EmptyState title="Nothing to show yet" body="Data will appear here as your team works." /></div>;
  return <div className="h-64 px-3 pb-4 pt-2">{children}</div>;
}

function Activity({ orgId }: { orgId: string }) {
  const q = useQuery({
    queryKey: ['recent-activity', orgId],
    queryFn: async () => unwrap<AuditLog[]>(await supabase.from('audit_logs').select('*').eq('org_id', orgId).order('created_at', { ascending: false }).limit(8)),
  });
  const rows = q.data ?? [];
  return (
    <Card>
      <CardHeader title="Recent activity" />
      {rows.length === 0 ? <div className="p-5"><EmptyState title="No activity yet" /></div> : (
        <ul className="divide-y divide-line">
          {rows.map((r) => (
            <li key={r.id} className="flex items-center gap-3 px-5 py-3">
              <Badge tone={r.action === 'delete' ? 'danger' : r.action === 'insert' ? 'success' : 'neutral'}>{r.action}</Badge>
              <p className="min-w-0 flex-1 truncate text-sm">{r.summary ?? r.entity_type}</p>
              <span className="shrink-0 text-xs text-subtle">{timeAgo(r.created_at)}</span>
            </li>
          ))}
        </ul>
      )}
    </Card>
  );
}

function Approvals({ orgId, counts }: { orgId: string; counts: Record<string, number> }) {
  const q = useQuery({
    queryKey: ['pending-approvals', orgId],
    queryFn: async () => unwrap<Approval[]>(await supabase.from('approvals').select('*').eq('org_id', orgId).eq('status', 'pending').order('created_at', { ascending: false }).limit(5)),
  });
  const rows = q.data ?? [];
  return (
    <Card>
      <CardHeader title="Approvals" subtitle={`${counts.pending ?? 0} pending · ${counts.approved ?? 0} approved · ${counts.rejected ?? 0} rejected`} />
      {rows.length === 0 ? <div className="p-5"><EmptyState title="Nothing waiting" body="Pending requests will show up here." /></div> : (
        <ul className="divide-y divide-line">
          {rows.map((a) => (
            <li key={a.id} className="flex items-center gap-3 px-5 py-3">
              <div className="min-w-0 flex-1"><p className="truncate text-sm font-medium">{a.title}</p><p className="text-xs text-muted">{a.type} · {timeAgo(a.created_at)}</p></div>
              {a.amount != null && <span className="text-sm font-medium">{money(a.amount)}</span>}
            </li>
          ))}
        </ul>
      )}
    </Card>
  );
}

export function WidgetBody({ type, data, orgId }: { type: WidgetType; data: Analytics; orgId: string }) {
  const k = data.kpis;
  switch (type) {
    case 'kpi_row':
      return (
        <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
          <Kpi label="Open pipeline" value={moneyCompact(k.pipeline_value)} />
          <Kpi label="Won, last 30 days" value={moneyCompact(k.won_value_30d)} />
          <Kpi label="Win rate" value={k.win_rate == null ? '–' : `${Math.round(k.win_rate * 100)}%`} />
          <Kpi label="Open deals" value={number(k.open_deals)} />
          <Kpi label="Active projects" value={number(k.active_projects)} />
          <Kpi label="Open tasks" value={number(k.open_tasks)} />
          <Kpi label="Overdue tasks" value={number(k.overdue_tasks)} tone={k.overdue_tasks > 0 ? 'danger' : undefined} />
          <Kpi label="Team members" value={number(k.headcount)} />
        </div>
      );
    case 'pipeline_value':
      return (
        <Card><CardHeader title="Pipeline by stage" subtitle="Value of open deals" />
          <Chart empty={!data.deals_by_stage.some((s) => s.count > 0)}>
            <ResponsiveContainer><BarChart data={data.deals_by_stage} layout="vertical" margin={{ left: 8, right: 16 }}>
              <CartesianGrid horizontal={false} stroke={c('line')} />
              <XAxis type="number" {...axis} tickFormatter={(v: number) => moneyCompact(v)} />
              <YAxis type="category" dataKey="stage" width={96} {...axis} />
              <Tooltip {...tip} formatter={(v: number) => money(v)} />
              <Bar dataKey="value" name="Value" fill={c('accent')} radius={[0, 4, 4, 0]} />
            </BarChart></ResponsiveContainer>
          </Chart></Card>
      );
    case 'won_by_month':
      return (
        <Card><CardHeader title="Revenue won" subtitle="Closed-won deals by month" />
          <Chart empty={!data.won_by_month.some((m) => m.value > 0)}>
            <ResponsiveContainer><BarChart data={data.won_by_month} margin={{ left: 8, right: 8 }}>
              <CartesianGrid vertical={false} stroke={c('line')} />
              <XAxis dataKey="month" {...axis} />
              <YAxis {...axis} width={48} tickFormatter={(v: number) => moneyCompact(v)} />
              <Tooltip {...tip} formatter={(v: number) => money(v)} />
              <Bar dataKey="value" name="Won" fill={c('success')} radius={[4, 4, 0, 0]} />
            </BarChart></ResponsiveContainer>
          </Chart></Card>
      );
    case 'tasks_by_status':
      return (
        <Card><CardHeader title="Tasks by column" subtitle="Across all active projects" />
          <Chart empty={!data.tasks_by_column.some((t) => t.count > 0)}>
            <ResponsiveContainer><BarChart data={data.tasks_by_column} margin={{ left: 0, right: 8 }}>
              <CartesianGrid vertical={false} stroke={c('line')} />
              <XAxis dataKey="name" {...axis} />
              <YAxis allowDecimals={false} {...axis} width={32} />
              <Tooltip {...tip} />
              <Bar dataKey="count" name="Tasks" fill={c('info')} radius={[4, 4, 0, 0]} />
            </BarChart></ResponsiveContainer>
          </Chart></Card>
      );
    case 'headcount':
      return (
        <Card><CardHeader title="Headcount by department" />
          <Chart empty={!data.headcount_by_department.some((d) => d.count > 0)}>
            <ResponsiveContainer><PieChart>
              <Pie data={data.headcount_by_department} dataKey="count" nameKey="name" innerRadius={52} outerRadius={84} paddingAngle={2} stroke="none">
                {data.headcount_by_department.map((_, i) => <Cell key={i} fill={PALETTE[i % PALETTE.length]} />)}
              </Pie>
              <Tooltip {...tip} />
            </PieChart></ResponsiveContainer>
          </Chart></Card>
      );
    case 'top_performers':
      return (
        <Card><CardHeader title="Top performers" subtitle="By closed-won value" />
          {data.top_performers.length === 0 ? <div className="p-5"><EmptyState title="No closed deals yet" /></div> : (
            <ul className="divide-y divide-line">
              {data.top_performers.map((p) => (
                <li key={p.user_id} className="flex items-center gap-3 px-5 py-3">
                  <Avatar name={p.name} /><div className="min-w-0 flex-1"><p className="truncate text-sm font-medium">{p.name}</p><p className="text-xs text-muted">{p.deals} deals</p></div>
                  <span className="text-sm font-semibold">{money(p.won_value)}</span>
                </li>
              ))}
            </ul>
          )}</Card>
      );
    case 'pending_approvals': return <Approvals orgId={orgId} counts={data.approvals_by_status} />;
    case 'recent_activity': return <Activity orgId={orgId} />;
  }
}
