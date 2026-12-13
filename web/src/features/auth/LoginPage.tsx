import { useState, type FormEvent } from 'react';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { Button, Field, Input } from '@/components/ui';
import { demoCredentials, errorMessage, supabase } from '@/lib/supabase';
import { AuthLayout } from './AuthLayout';

export default function LoginPage() {
  const navigate = useNavigate();
  const [params] = useSearchParams();
  const next = params.get('next') ?? '/';
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function signIn(e: string, p: string) {
    setBusy(true); setError(null);
    const { error } = await supabase.auth.signInWithPassword({ email: e.trim().toLowerCase(), password: p });
    setBusy(false);
    if (error) { setError(error.message === 'Invalid login credentials' ? 'Incorrect email or password.' : errorMessage(error)); return; }
    navigate(next, { replace: true });
  }
  const submit = (ev: FormEvent) => { ev.preventDefault(); void signIn(email, password); };

  return (
    <AuthLayout
      title="Welcome back"
      subtitle="Sign in to your workspace."
      footer={<>New to Nexus? <Link className="font-medium text-accent hover:underline" to={`/signup${next !== '/' ? `?next=${encodeURIComponent(next)}` : ''}`}>Create an account</Link></>}
    >
      <form onSubmit={submit} className="space-y-4">
        <Field label="Work email"><Input type="email" required autoComplete="email" autoFocus value={email} onChange={(e) => setEmail(e.target.value)} placeholder="you@company.com" /></Field>
        <Field label="Password"><Input type="password" required autoComplete="current-password" value={password} onChange={(e) => setPassword(e.target.value)} /></Field>
        {error && <p role="alert" className="rounded-lg bg-danger-soft px-3 py-2 text-[13px] text-danger">{error}</p>}
        <Button type="submit" variant="primary" className="w-full" loading={busy}>Sign in</Button>
      </form>
      {demoCredentials && (
        <>
          <div className="my-5 flex items-center gap-3 text-xs text-subtle"><span className="h-px flex-1 bg-line" />or<span className="h-px flex-1 bg-line" /></div>
          <Button className="w-full" disabled={busy} onClick={() => { const d = demoCredentials; if (d) void signIn(d.email, d.password); }}>Try the demo workspace</Button>
          <p className="mt-2 text-center text-xs text-muted">Explore a pre-filled company. No sign-up needed.</p>
        </>
      )}
    </AuthLayout>
  );
}
