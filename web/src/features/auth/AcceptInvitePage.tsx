import { useQuery } from '@tanstack/react-query';
import { MailWarning, Users } from 'lucide-react';
import { useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { Button, Spinner } from '@/components/ui';
import { useAuth } from '@/lib/auth';
import { errorMessage, supabase } from '@/lib/supabase';
import { useWorkspace } from '@/lib/workspace';
import { AuthLayout } from './AuthLayout';

interface Preview { org_name: string; email: string; role_name: string; expires_at: string }

export default function AcceptInvitePage() {
  const { token = '' } = useParams();
  const navigate = useNavigate();
  const { user } = useAuth();
  const { switchTo, refresh } = useWorkspace();
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const preview = useQuery({
    queryKey: ['invite-preview', token],
    queryFn: async (): Promise<Preview | null> => {
      const { data, error } = await supabase.rpc('preview_invitation', { p_token: token });
      if (error) throw error;
      return ((data as Preview[]) ?? [])[0] ?? null;
    },
  });

  async function accept() {
    setBusy(true); setError(null);
    const { data, error } = await supabase.rpc('accept_invitation', { p_token: token });
    if (error) { setBusy(false); setError(errorMessage(error)); return; }
    switchTo(data as string);
    await refresh();
    navigate('/', { replace: true });
  }

  if (preview.isLoading) return <AuthLayout title="Checking your invitation" subtitle=""><div className="flex justify-center py-6"><Spinner /></div></AuthLayout>;

  if (!preview.data) {
    return (
      <AuthLayout title="Invitation not available" subtitle="This link is invalid, has expired or was already used.">
        <div className="flex items-start gap-3 rounded-xl border border-line bg-sunken p-4 text-[13px] text-muted">
          <MailWarning className="mt-0.5 h-5 w-5 shrink-0 text-warn" />
          <p>Ask the person who invited you to send a new invitation.</p>
        </div>
        <Link to="/" className="mt-5 block text-center text-sm font-medium text-accent hover:underline">Go to Nexus</Link>
      </AuthLayout>
    );
  }

  const next = encodeURIComponent(`/invite/${token}`);
  const p = preview.data;
  const wrongAccount = user && user.email?.toLowerCase() !== p.email;

  return (
    <AuthLayout title={`Join ${p.org_name}`} subtitle={`You've been invited as ${p.role_name}.`}>
      <div className="mb-5 flex items-center gap-3 rounded-xl border border-line bg-sunken p-4">
        <span className="flex h-10 w-10 items-center justify-center rounded-lg bg-accent-soft text-accent"><Users className="h-5 w-5" /></span>
        <div className="min-w-0">
          <p className="truncate text-sm font-medium">{p.org_name}</p>
          <p className="truncate text-xs text-muted">Invitation for {p.email}</p>
        </div>
      </div>
      {!user ? (
        <div className="space-y-2.5">
          <Link to={`/signup?next=${next}`}><Button variant="primary" className="w-full">Create an account</Button></Link>
          <Link to={`/login?next=${next}`}><Button className="w-full">I already have an account</Button></Link>
          <p className="pt-1 text-center text-xs text-muted">Use {p.email} so the invitation matches.</p>
        </div>
      ) : (
        <div className="space-y-3">
          {wrongAccount && (
            <p className="rounded-lg bg-warn-soft px-3 py-2 text-[13px] text-warn">
              You're signed in as {user.email}, but this invitation is for {p.email}. Sign out and use the invited address.
            </p>
          )}
          {error && <p role="alert" className="rounded-lg bg-danger-soft px-3 py-2 text-[13px] text-danger">{error}</p>}
          <Button variant="primary" className="w-full" loading={busy} disabled={Boolean(wrongAccount)} onClick={() => void accept()}>Accept invitation</Button>
        </div>
      )}
    </AuthLayout>
  );
}
