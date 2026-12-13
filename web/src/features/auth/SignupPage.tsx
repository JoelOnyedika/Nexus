import { MailCheck } from 'lucide-react';
import { useState, type FormEvent } from 'react';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { Button, Field, Input } from '@/components/ui';
import { errorMessage, supabase } from '@/lib/supabase';
import { AuthLayout } from './AuthLayout';

export default function SignupPage() {
  const navigate = useNavigate();
  const [params] = useSearchParams();
  const next = params.get('next') ?? '/';
  const [form, setForm] = useState({ name: '', email: '', password: '' });
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [confirmSent, setConfirmSent] = useState(false);
  const set = (k: keyof typeof form) => (e: { target: { value: string } }) => setForm((f) => ({ ...f, [k]: e.target.value }));

  async function submit(ev: FormEvent) {
    ev.preventDefault();
    if (form.password.length < 8) { setError('Use at least 8 characters for your password.'); return; }
    setBusy(true); setError(null);
    const { data, error } = await supabase.auth.signUp({
      email: form.email.trim().toLowerCase(),
      password: form.password,
      options: { data: { full_name: form.name.trim() } },
    });
    setBusy(false);
    if (error) { setError(errorMessage(error)); return; }
    if (data.session) navigate(next, { replace: true });   // e-mail confirmation off: signed in already
    else setConfirmSent(true);                              // e-mail confirmation on
  }

  if (confirmSent) {
    return (
      <AuthLayout title="Check your inbox" subtitle={`We sent a confirmation link to ${form.email}.`}>
        <div className="flex items-start gap-3 rounded-xl border border-line bg-sunken p-4 text-[13px] text-muted">
          <MailCheck className="mt-0.5 h-5 w-5 shrink-0 text-accent" />
          <p>Open the link to confirm your address, then sign in to continue.</p>
        </div>
        <Link to="/login" className="mt-5 block text-center text-sm font-medium text-accent hover:underline">Back to sign in</Link>
      </AuthLayout>
    );
  }

  return (
    <AuthLayout
      title="Create your account"
      subtitle="Start a workspace for your company in a minute."
      footer={<>Already have an account? <Link className="font-medium text-accent hover:underline" to={`/login${next !== '/' ? `?next=${encodeURIComponent(next)}` : ''}`}>Sign in</Link></>}
    >
      <form onSubmit={submit} className="space-y-4">
        <Field label="Full name"><Input required autoComplete="name" autoFocus value={form.name} onChange={set('name')} placeholder="Ada Okafor" /></Field>
        <Field label="Work email"><Input type="email" required autoComplete="email" value={form.email} onChange={set('email')} placeholder="you@company.com" /></Field>
        <Field label="Password" hint="At least 8 characters."><Input type="password" required autoComplete="new-password" minLength={8} value={form.password} onChange={set('password')} /></Field>
        {error && <p role="alert" className="rounded-lg bg-danger-soft px-3 py-2 text-[13px] text-danger">{error}</p>}
        <Button type="submit" variant="primary" className="w-full" loading={busy}>Create account</Button>
      </form>
    </AuthLayout>
  );
}
