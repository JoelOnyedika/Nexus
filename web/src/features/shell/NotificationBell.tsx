import { useQuery, useQueryClient } from '@tanstack/react-query';
import { Bell, CheckCheck } from 'lucide-react';
import { useEffect } from 'react';
import { useNavigate } from 'react-router-dom';
import { Badge, IconButton, Popover } from '@/components/ui';
import { useAuth } from '@/lib/auth';
import { timeAgo } from '@/lib/format';
import { supabase, unwrap } from '@/lib/supabase';
import type { Notification } from '@/lib/types';
import { useOrg } from '@/lib/workspace';

export function NotificationBell() {
  const { user } = useAuth();
  const { org } = useOrg();
  const qc = useQueryClient();
  const navigate = useNavigate();
  const key = ['notifications', org.id, user?.id];

  const q = useQuery({
    queryKey: key,
    refetchInterval: 60_000, // polling is the fallback if realtime is unavailable
    queryFn: async () => unwrap<Notification[]>(await supabase.from('notifications').select('*')
      .eq('org_id', org.id).eq('user_id', user!.id).order('created_at', { ascending: false }).limit(30)),
  });

  useEffect(() => {
    if (!user) return;
    const ch = supabase.channel(`notifications:${org.id}:${user.id}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'notifications', filter: `user_id=eq.${user.id}` },
        () => { void qc.invalidateQueries({ queryKey: ['notifications', org.id] }); })
      .subscribe();
    return () => { void supabase.removeChannel(ch); };
  }, [org.id, user, qc]);

  const items = q.data ?? [];
  const unread = items.filter((n) => !n.read_at).length;

  async function markAllRead() {
    await supabase.from('notifications').update({ read_at: new Date().toISOString() })
      .eq('org_id', org.id).eq('user_id', user!.id).is('read_at', null);
    void qc.invalidateQueries({ queryKey: key });
  }
  async function open(n: Notification) {
    if (!n.read_at) {
      await supabase.from('notifications').update({ read_at: new Date().toISOString() }).eq('id', n.id);
      void qc.invalidateQueries({ queryKey: key });
    }
    if (n.link?.startsWith('/')) navigate(n.link);
  }

  return (
    <Popover align="right" width="w-96" trigger={({ toggle }) => (
      <IconButton label="Notifications" onClick={toggle} className="relative">
        <Bell className="h-[18px] w-[18px]" />
        {unread > 0 && <span className="absolute right-1.5 top-1.5 flex h-4 min-w-4 items-center justify-center rounded-full bg-danger px-1 text-[10px] font-semibold text-white">{unread > 9 ? '9+' : unread}</span>}
      </IconButton>
    )}>
      {() => (<>
      <div className="flex items-center justify-between border-b border-line px-4 py-3">
        <p className="text-sm font-semibold">Notifications</p>
        {unread > 0 && <button onClick={() => void markAllRead()} className="flex items-center gap-1 text-xs font-medium text-accent hover:underline"><CheckCheck className="h-3.5 w-3.5" />Mark all read</button>}
      </div>
      <ul className="max-h-96 overflow-y-auto">
        {items.length === 0 && <li className="px-4 py-10 text-center text-sm text-muted">You're all caught up.</li>}
        {items.map((n) => (
          <li key={n.id}>
            <button onClick={() => void open(n)} className="flex w-full gap-3 border-b border-line px-4 py-3 text-left last:border-0 hover:bg-sunken">
              <span className={`mt-1.5 h-2 w-2 shrink-0 rounded-full ${n.read_at ? 'bg-transparent' : 'bg-accent'}`} />
              <span className="min-w-0 flex-1">
                <span className="block truncate text-sm font-medium">{n.title}</span>
                {n.body && <span className="mt-0.5 line-clamp-2 block text-[13px] text-muted">{n.body}</span>}
                <span className="mt-1 block text-xs text-subtle">{timeAgo(n.created_at)}</span>
              </span>
            </button>
          </li>
        ))}
      </ul>
      {items.length > 0 && <div className="border-t border-line px-4 py-2 text-right"><Badge>{items.length} recent</Badge></div>}
      </>)}
    </Popover>
  );
}
