import { Logo } from '@/components/ui';

export function NotConfigured() {
  return (
    <div className="mx-auto flex min-h-full max-w-lg flex-col justify-center px-6 py-12">
      <Logo />
      <h1 className="mt-8 text-2xl font-semibold tracking-tight">Connect your Supabase project</h1>
      <p className="mt-2 text-sm text-muted">Nexus has no server of its own. Point it at a Supabase project to get started.</p>
      <ol className="mt-6 list-decimal space-y-2 pl-5 text-sm text-muted">
        <li>Create a free project at supabase.com and run the SQL in <code className="rounded bg-sunken px-1">supabase/migrations</code>.</li>
        <li>Copy <code className="rounded bg-sunken px-1">web/.env.example</code> to <code className="rounded bg-sunken px-1">web/.env</code>.</li>
        <li>Set <code className="rounded bg-sunken px-1">VITE_SUPABASE_URL</code> and <code className="rounded bg-sunken px-1">VITE_SUPABASE_ANON_KEY</code>, then restart the dev server.</li>
      </ol>
    </div>
  );
}
