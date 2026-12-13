import { Building2, ChevronsUpDown, LayoutDashboard, LogOut, Menu, Moon, Plus, Sun, Check } from 'lucide-react';
import { useState } from 'react';
import { NavLink, Outlet, useNavigate } from 'react-router-dom';
import clsx from 'clsx';
import { Avatar, IconButton, Logo, MenuItem, Popover } from '@/components/ui';
import { useAuth } from '@/lib/auth';
import { useTheme } from '@/lib/theme';
import { useOrg, useWorkspace } from '@/lib/workspace';
import { NotificationBell } from './NotificationBell';

const nav = [
  { to: '/', label: 'Overview', icon: LayoutDashboard, end: true },
];

function WorkspaceSwitcher() {
  const { workspaces, switchTo } = useWorkspace();
  const { org, role } = useOrg();
  const navigate = useNavigate();
  return (
    <Popover width="w-64" trigger={({ toggle }) => (
      <button onClick={toggle} className="flex w-full items-center gap-2.5 rounded-lg px-2 py-2 text-left hover:bg-sunken">
        <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg bg-accent-soft text-accent"><Building2 className="h-4 w-4" /></span>
        <span className="min-w-0 flex-1">
          <span className="block truncate text-sm font-semibold">{org.name}</span>
          <span className="block truncate text-xs text-muted">{role.name}</span>
        </span>
        <ChevronsUpDown className="h-4 w-4 text-subtle" />
      </button>
    )}>
      {(close) => (
        <>
          <p className="px-2.5 pb-1 pt-1.5 text-xs font-medium text-subtle">Workspaces</p>
          {workspaces.map((w) => (
            <MenuItem key={w.org.id} onClick={() => { switchTo(w.org.id); close(); navigate('/'); }}>
              <span className="min-w-0 flex-1 truncate">{w.org.name}</span>
              {w.org.id === org.id && <Check className="h-4 w-4 text-accent" />}
            </MenuItem>
          ))}
          <div className="my-1 h-px bg-line" />
          <MenuItem onClick={() => { close(); navigate('/onboarding'); }}><Plus className="h-4 w-4" />New workspace</MenuItem>
        </>
      )}
    </Popover>
  );
}

function Sidebar({ onNavigate }: { onNavigate?: () => void }) {
  return (
    <div className="flex h-full flex-col gap-4 p-3">
      <div className="px-2 pt-1"><Logo /></div>
      <WorkspaceSwitcher />
      <nav className="flex-1 space-y-0.5">
        {nav.map(({ to, label, icon: Icon, end }) => (
          <NavLink key={to} to={to} end={end} onClick={onNavigate}
            className={({ isActive }) => clsx('flex items-center gap-2.5 rounded-lg px-2.5 py-2 text-sm font-medium transition-colors',
              isActive ? 'bg-accent-soft text-accent' : 'text-muted hover:bg-sunken hover:text-ink')}>
            <Icon className="h-[18px] w-[18px]" />{label}
          </NavLink>
        ))}
      </nav>
    </div>
  );
}

export function Shell() {
  const { user, signOut } = useAuth();
  const { theme, toggle } = useTheme();
  const [drawer, setDrawer] = useState(false);
  const name = (user?.user_metadata?.full_name as string | undefined) ?? user?.email ?? '';

  return (
    <div className="flex h-full bg-canvas">
      <aside className="hidden w-64 shrink-0 border-r border-line bg-surface lg:block"><Sidebar /></aside>
      {drawer && (
        <div className="fixed inset-0 z-40 lg:hidden">
          <div className="absolute inset-0 bg-black/40" onClick={() => setDrawer(false)} />
          <aside className="absolute inset-y-0 left-0 w-64 animate-fade-in bg-surface shadow-pop"><Sidebar onNavigate={() => setDrawer(false)} /></aside>
        </div>
      )}
      <div className="flex min-w-0 flex-1 flex-col">
        <header className="flex h-14 shrink-0 items-center gap-2 border-b border-line bg-surface px-4">
          <IconButton label="Open menu" className="lg:hidden" onClick={() => setDrawer(true)}><Menu className="h-5 w-5" /></IconButton>
          <div className="flex-1" />
          <IconButton label={theme === 'dark' ? 'Switch to light theme' : 'Switch to dark theme'} onClick={toggle}>
            {theme === 'dark' ? <Sun className="h-[18px] w-[18px]" /> : <Moon className="h-[18px] w-[18px]" />}
          </IconButton>
          <NotificationBell />
          <Popover align="right" trigger={({ toggle: t }) => (
            <button onClick={t} aria-label="Account menu" className="ml-1 rounded-full"><Avatar name={name} size={32} /></button>
          )}>
            {() => (
              <>
                <div className="border-b border-line px-2.5 pb-2 pt-1.5">
                  <p className="truncate text-sm font-medium">{name}</p>
                  <p className="truncate text-xs text-muted">{user?.email}</p>
                </div>
                <MenuItem className="mt-1.5" onClick={() => void signOut()}><LogOut className="h-4 w-4" />Sign out</MenuItem>
              </>
            )}
          </Popover>
        </header>
        <main className="min-h-0 flex-1 overflow-y-auto"><div className="mx-auto w-full max-w-7xl p-4 sm:p-6 lg:p-8"><Outlet /></div></main>
      </div>
    </div>
  );
}
