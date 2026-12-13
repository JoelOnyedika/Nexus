import { BarChart3, KanbanSquare, ShieldCheck, Workflow } from 'lucide-react';
import type { ReactNode } from 'react';
import { Logo } from '@/components/ui';

const points = [
  { icon: KanbanSquare, title: 'CRM and projects, together', body: 'Drag deals through your pipeline and tasks across boards, in one workspace.' },
  { icon: ShieldCheck, title: 'Approvals with real controls', body: 'Role-based permissions enforced by the database, with a full audit trail.' },
  { icon: Workflow, title: 'Automations that run themselves', body: 'Notify, email and create tasks when deals close or requests are decided.' },
  { icon: BarChart3, title: 'A dashboard for every role', body: 'Customisable widgets so each person sees what matters to them.' },
];

export function AuthLayout({ title, subtitle, children, footer }: { title: string; subtitle: string; children: ReactNode; footer?: ReactNode }) {
  return (
    <div className="grid min-h-full lg:grid-cols-[minmax(0,1fr)_minmax(0,1.05fr)]">
      <main className="flex flex-col px-6 py-8 sm:px-12">
        <Logo />
        <div className="mx-auto flex w-full max-w-sm flex-1 flex-col justify-center py-10">
          <h1 className="text-2xl font-semibold tracking-tight">{title}</h1>
          <p className="mt-1.5 text-sm text-muted">{subtitle}</p>
          <div className="mt-7">{children}</div>
          {footer && <div className="mt-6 text-center text-sm text-muted">{footer}</div>}
        </div>
      </main>
      <aside className="relative hidden overflow-hidden bg-ink p-12 text-white lg:flex lg:flex-col lg:justify-center" aria-hidden="true">
        <div className="absolute -right-24 -top-24 h-96 w-96 rounded-full bg-accent/30 blur-3xl" />
        <div className="absolute -bottom-32 -left-16 h-96 w-96 rounded-full bg-accent/20 blur-3xl" />
        <div className="relative max-w-md">
          <p className="text-3xl font-semibold leading-tight tracking-tight">Run your whole company from one calm place.</p>
          <ul className="mt-10 space-y-6">
            {points.map(({ icon: Icon, title: t, body }) => (
              <li key={t} className="flex gap-4">
                <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-lg bg-white/10"><Icon className="h-[18px] w-[18px]" /></span>
                <div>
                  <p className="text-sm font-medium">{t}</p>
                  <p className="mt-0.5 text-[13px] leading-relaxed text-white/60">{body}</p>
                </div>
              </li>
            ))}
          </ul>
        </div>
      </aside>
    </div>
  );
}
