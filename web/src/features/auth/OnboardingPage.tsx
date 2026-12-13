import { useState, type FormEvent } from 'react';
import { useNavigate } from 'react-router-dom';
import { Button, Field, Input } from '@/components/ui';
import { slugify } from '@/lib/format';
import { errorMessage, supabase } from '@/lib/supabase';
import { useWorkspace } from '@/lib/workspace';
import { AuthLayout } from './AuthLayout';

export default function OnboardingPage() {
  const navigate = useNavigate();
  const { switchTo, refresh, workspaces } = useWorkspace();
  const [name, setName] = useState('');
  const [slug, setSlug] = useState('');
  const [slugTouched, setSlugTouched] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const onName = (v: string) => { setName(v); if (!slugTouched) setSlug(slugify(v)); };

  async function submit(ev: FormEvent) {
    ev.preventDefault();
    setBusy(true); setError(null);
    const { data, error } = await supabase.rpc('create_organization', { p_name: name, p_slug: slug });
    if (error) {
      setBusy(false);
      setError(error.code === '23505' ? 'That workspace address is already taken.'
        : error.code === '23514' ? 'Use 3–40 lowercase letters, numbers or hyphens for the address.' : errorMessage(error));
      return;
    }
    switchTo(data as string);
    await refresh();
    navigate('/', { replace: true });
  }

  return (
    <AuthLayout
      title="Name your workspace"
      subtitle="This is where your team, customers and projects will live. You can invite people next."
      footer={workspaces.length > 0 ? <button className="font-medium text-accent hover:underline" onClick={() => navigate('/')}>Back to my workspace</button> : undefined}
    >
      <form onSubmit={submit} className="space-y-4">
        <Field label="Company name"><Input required autoFocus minLength={2} value={name} onChange={(e) => onName(e.target.value)} placeholder="Acme Ltd" /></Field>
        <Field label="Workspace address" hint="Lowercase letters, numbers and hyphens.">
          <div className="flex items-center rounded-lg border border-line-strong bg-surface focus-within:border-accent focus-within:ring-2 focus-within:ring-accent/25">
            <span className="pl-3 text-sm text-subtle">nexus.app/</span>
            <input required minLength={3} maxLength={40} value={slug} onChange={(e) => { setSlugTouched(true); setSlug(slugify(e.target.value)); }}
              className="h-9 min-w-0 flex-1 bg-transparent px-1 text-sm focus:outline-none" placeholder="acme" />
          </div>
        </Field>
        {error && <p role="alert" className="rounded-lg bg-danger-soft px-3 py-2 text-[13px] text-danger">{error}</p>}
        <Button type="submit" variant="primary" className="w-full" loading={busy}>Create workspace</Button>
      </form>
    </AuthLayout>
  );
}
