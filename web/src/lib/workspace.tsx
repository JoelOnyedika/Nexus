import { useQuery, useQueryClient } from '@tanstack/react-query';
import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import { useAuth } from './auth';
import { supabase, unwrap } from './supabase';
import type { Membership, Organization, Role } from './types';

export interface WorkspaceEntry { org: Organization; membership: Membership; role: Role }

interface WorkspaceState {
  workspaces: WorkspaceEntry[];
  current: WorkspaceEntry | null;
  switchTo: (orgId: string) => void;
  /** Mirrors the database's app.has_permission(): UI hints only, the database is the real gate. */
  can: (permission: string) => boolean;
  loading: boolean;
  refresh: () => Promise<void>;
}
const Ctx = createContext<WorkspaceState | null>(null);
const KEY = 'nexus.org';

export function WorkspaceProvider({ children }: { children: ReactNode }) {
  const { user } = useAuth();
  const qc = useQueryClient();
  const [activeId, setActiveId] = useState<string | null>(() => { try { return localStorage.getItem(KEY); } catch { return null; } });

  const list = useQuery({
    queryKey: ['workspaces', user?.id],
    enabled: Boolean(user),
    queryFn: async (): Promise<WorkspaceEntry[]> => {
      // Three flat queries instead of embedded selects: simple, and RLS filters each one.
      const memberships = unwrap(await supabase.from('memberships').select('*').eq('user_id', user!.id).eq('status', 'active')) as Membership[];
      if (!memberships.length) return [];
      const orgIds = memberships.map((m) => m.org_id);
      const roleIds = memberships.map((m) => m.role_id);
      const [orgs, roles] = await Promise.all([
        supabase.from('organizations').select('*').in('id', orgIds).then(unwrap) as Promise<Organization[]>,
        supabase.from('roles').select('*').in('id', roleIds).then(unwrap) as Promise<Role[]>,
      ]);
      return memberships.flatMap((m) => {
        const org = orgs.find((o) => o.id === m.org_id);
        const role = roles.find((r) => r.id === m.role_id);
        return org && role ? [{ org, membership: m, role }] : [];
      });
    },
  });

  const workspaces = list.data ?? [];
  const current = workspaces.find((w) => w.org.id === activeId) ?? workspaces[0] ?? null;

  const perms = useQuery({
    queryKey: ['permissions', current?.role.id],
    enabled: Boolean(current),
    staleTime: 60_000,
    queryFn: async () => {
      const rows = unwrap(await supabase.from('role_permissions').select('permission').eq('role_id', current!.role.id)) as { permission: string }[];
      return new Set(rows.map((r) => r.permission));
    },
  });

  useEffect(() => {
    if (current) { try { localStorage.setItem(KEY, current.org.id); } catch { /* ignore */ } }
  }, [current]);

  const switchTo = useCallback((orgId: string) => {
    setActiveId(orgId);
    qc.removeQueries({ predicate: (q) => q.queryKey[0] !== 'workspaces' });
  }, [qc]);

  const value = useMemo<WorkspaceState>(() => ({
    workspaces, current, switchTo,
    can: (p) => perms.data?.has(p) ?? false,
    loading: list.isLoading || (Boolean(current) && perms.isLoading),
    refresh: async () => { await qc.invalidateQueries({ queryKey: ['workspaces'] }); await qc.invalidateQueries({ queryKey: ['permissions'] }); },
  }), [workspaces, current, switchTo, perms.data, list.isLoading, perms.isLoading, qc]);

  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}

export const useWorkspace = () => {
  const v = useContext(Ctx);
  if (!v) throw new Error('useWorkspace outside WorkspaceProvider');
  return v;
};

/** The active workspace; only call inside routes that already require one. */
export const useOrg = () => {
  const { current } = useWorkspace();
  if (!current) throw new Error('No active workspace');
  return current;
};
