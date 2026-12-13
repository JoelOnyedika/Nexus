import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { ArrowDown, ArrowUp, Eye, EyeOff, Pencil, RotateCcw } from 'lucide-react';
import { useEffect, useState } from 'react';
import { Button, Card, PageHeader, Skeleton } from '@/components/ui';
import { useAuth } from '@/lib/auth';
import { errorMessage, supabase, unwrap } from '@/lib/supabase';
import { useToast } from '@/lib/toast';
import type { Analytics, Dashboard, WidgetConfig, WidgetType } from '@/lib/types';
import { useOrg, useWorkspace } from '@/lib/workspace';
import { WIDGETS, WidgetBody } from './widgets';

const FALLBACK: WidgetConfig[] = [
  { id: 'kpis', type: 'kpi_row', w: 12 },
  { id: 'pipe', type: 'pipeline_value', w: 6 },
  { id: 'won', type: 'won_by_month', w: 6 },
  { id: 'tasks', type: 'tasks_by_status', w: 6 },
  { id: 'appr', type: 'pending_approvals', w: 6 },
];

export default function OverviewPage() {
  const { org, role, membership } = useOrg();
  const { can } = useWorkspace();
  const { user } = useAuth();
  const qc = useQueryClient();
  const toast = useToast();
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState<WidgetConfig[]>([]);

  const analytics = useQuery({
    queryKey: ['analytics', org.id],
    queryFn: async () => unwrap<Analytics>(await supabase.rpc('analytics_overview', { p_org: org.id })),
    refetchInterval: 120_000,
  });

  // Resolution order: personal layout, then the role's default, then the workspace default.
  const dashboards = useQuery({
    queryKey: ['dashboards', org.id],
    queryFn: async () => unwrap<Dashboard[]>(await supabase.from('dashboards').select('*').eq('org_id', org.id)),
  });
  const rows = dashboards.data ?? [];
  const personal = rows.find((d) => d.owner_id === user?.id);
  const resolved = personal ?? rows.find((d) => d.role_key === role.key) ?? rows.find((d) => d.is_default);
  const layout = resolved?.layout?.length ? resolved.layout : FALLBACK;

  useEffect(() => { if (!editing) setDraft(layout); }, [editing, layout]);

  const save = useMutation({
    mutationFn: async (next: WidgetConfig[]) => {
      const res = await supabase.from('dashboards').upsert(
        { org_id: org.id, owner_id: user!.id, name: 'My dashboard', layout: next },
        { onConflict: 'org_id,owner_id' });
      if (res.error) throw res.error;
    },
    onSuccess: () => { toast.success('Dashboard saved'); setEditing(false); void qc.invalidateQueries({ queryKey: ['dashboards', org.id] }); },
    onError: (e) => toast.error(errorMessage(e)),
  });
  const reset = useMutation({
    mutationFn: async () => {
      const res = await supabase.from('dashboards').delete().eq('org_id', org.id).eq('owner_id', user!.id);
      if (res.error) throw res.error;
    },
    onSuccess: () => { toast.success('Back to the default layout'); setEditing(false); void qc.invalidateQueries({ queryKey: ['dashboards', org.id] }); },
    onError: (e) => toast.error(errorMessage(e)),
  });

  const move = (i: number, d: -1 | 1) => setDraft((l) => {
    const n = [...l]; const j = i + d; if (j < 0 || j >= n.length) return l;
    [n[i], n[j]] = [n[j], n[i]]; return n;
  });
  const toggleWidth = (i: number) => setDraft((l) => l.map((w, k) => (k === i ? { ...w, w: w.w === 12 ? 6 : 12 } : w)));
  const remove = (i: number) => setDraft((l) => l.filter((_, k) => k !== i));
  const add = (type: WidgetType) => setDraft((l) => [...l, { id: `${type}-${Date.now()}`, type, w: WIDGETS[type].defaultWidth }]);
  const missing = (Object.keys(WIDGETS) as WidgetType[]).filter((t) => !draft.some((w) => w.type === t));
  const shown = editing ? draft : layout;
  void membership; void can;

  return (
    <>
      <PageHeader
        title="Overview"
        subtitle={`How ${org.name} is doing right now.`}
        actions={editing ? (
          <>
            {personal && <Button variant="ghost" loading={reset.isPending} onClick={() => reset.mutate()}><RotateCcw className="h-4 w-4" />Reset</Button>}
            <Button onClick={() => setEditing(false)}>Cancel</Button>
            <Button variant="primary" loading={save.isPending} onClick={() => save.mutate(draft)}>Save layout</Button>
          </>
        ) : <Button onClick={() => setEditing(true)}><Pencil className="h-4 w-4" />Customize</Button>}
      />

      {analytics.isError && <p role="alert" className="mb-4 rounded-lg bg-danger-soft px-3 py-2 text-sm text-danger">{errorMessage(analytics.error)}</p>}

      <div className="grid grid-cols-12 gap-4">
        {shown.map((w, i) => {
          const def = WIDGETS[w.type];
          if (!def) return null;
          return (
            <div key={w.id} className={w.w === 6 ? 'col-span-12 lg:col-span-6' : 'col-span-12'}>
              {editing && (
                <div className="mb-1.5 flex items-center gap-1 rounded-lg bg-accent-soft px-2 py-1 text-xs font-medium text-accent">
                  <span className="flex-1 truncate">{def.title}</span>
                  <button aria-label="Move up" disabled={i === 0} onClick={() => move(i, -1)} className="rounded p-1 hover:bg-surface/60 disabled:opacity-30"><ArrowUp className="h-3.5 w-3.5" /></button>
                  <button aria-label="Move down" disabled={i === shown.length - 1} onClick={() => move(i, 1)} className="rounded p-1 hover:bg-surface/60 disabled:opacity-30"><ArrowDown className="h-3.5 w-3.5" /></button>
                  {w.type !== 'kpi_row' && <button onClick={() => toggleWidth(i)} className="rounded px-1.5 py-1 hover:bg-surface/60">{w.w === 12 ? 'Full' : 'Half'}</button>}
                  <button aria-label="Hide widget" onClick={() => remove(i)} className="rounded p-1 hover:bg-surface/60"><EyeOff className="h-3.5 w-3.5" /></button>
                </div>
              )}
              {analytics.data ? <WidgetBody type={w.type} data={analytics.data} orgId={org.id} /> : <Card className="p-5"><Skeleton className="h-40 w-full" /></Card>}
            </div>
          );
        })}
      </div>

      {editing && missing.length > 0 && (
        <div className="mt-6">
          <p className="mb-2 text-sm font-medium">Hidden widgets</p>
          <div className="flex flex-wrap gap-2">
            {missing.map((t) => <Button key={t} size="sm" onClick={() => add(t)}><Eye className="h-3.5 w-3.5" />{WIDGETS[t].title}</Button>)}
          </div>
        </div>
      )}
    </>
  );
}
