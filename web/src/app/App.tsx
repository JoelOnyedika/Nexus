import { Navigate, Outlet, Route, Routes, useLocation } from 'react-router-dom';
import { Spinner } from '@/components/ui';
import AcceptInvitePage from '@/features/auth/AcceptInvitePage';
import LoginPage from '@/features/auth/LoginPage';
import OnboardingPage from '@/features/auth/OnboardingPage';
import SignupPage from '@/features/auth/SignupPage';
import OverviewPage from '@/features/overview/OverviewPage';
import { Shell } from '@/features/shell/Shell';
import { useAuth } from '@/lib/auth';
import { isConfigured } from '@/lib/supabase';
import { useWorkspace } from '@/lib/workspace';
import { NotConfigured } from './NotConfigured';

const Splash = () => <div className="flex h-full items-center justify-center"><Spinner /></div>;

function RequireAuth() {
  const { user, loading } = useAuth();
  const loc = useLocation();
  if (loading) return <Splash />;
  if (!user) return <Navigate to={`/login?next=${encodeURIComponent(loc.pathname + loc.search)}`} replace />;
  return <Outlet />;
}

function RequireWorkspace() {
  const { current, loading } = useWorkspace();
  if (loading) return <Splash />;
  if (!current) return <Navigate to="/onboarding" replace />;
  return <Shell />;
}

export function App() {
  if (!isConfigured) return <NotConfigured />;
  return (
    <Routes>
      <Route path="/login" element={<LoginPage />} />
      <Route path="/signup" element={<SignupPage />} />
      <Route path="/invite/:token" element={<AcceptInvitePage />} />
      <Route element={<RequireAuth />}>
        <Route path="/onboarding" element={<OnboardingPage />} />
        <Route element={<RequireWorkspace />}>
          <Route index element={<OverviewPage />} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Route>
      </Route>
    </Routes>
  );
}
