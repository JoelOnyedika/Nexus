import { createClient } from '@supabase/supabase-js';

const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const anonKey = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;

/** False until .env is filled in; the app shows a setup screen instead of crashing. */
export const isConfigured = Boolean(url && anonKey);

export const supabase = createClient(url ?? 'http://localhost:54321', anonKey ?? 'not-configured', {
  auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
});

export const demoCredentials =
  import.meta.env.VITE_DEMO_EMAIL && import.meta.env.VITE_DEMO_PASSWORD
    ? { email: import.meta.env.VITE_DEMO_EMAIL as string, password: import.meta.env.VITE_DEMO_PASSWORD as string }
    : null;

/** Turn a PostgREST / Postgres error into something a person can read. */
export function errorMessage(err: unknown): string {
  const e = err as { message?: string; code?: string; details?: string } | null;
  if (!e) return 'Something went wrong';
  switch (e.code) {
    case '42501': return e.message?.includes('row-level security') ? "You don't have permission to do that" : e.message ?? "You don't have permission to do that";
    case '23505': return 'That already exists';
    case '23503': return 'That item is linked to something that no longer exists';
    case '23514': return e.message?.includes('owner') ? e.message : 'That value is not allowed';
    case 'P0002': return e.message ?? 'Not found';
    case '55000': return e.message ?? 'That is no longer possible';
    default: return e.message ?? 'Something went wrong';
  }
}

/** Throw PostgREST errors so TanStack Query treats them as failures. */
export function unwrap<T>(res: { data: T | null; error: unknown }): T {
  if (res.error) throw res.error;
  return res.data as T;
}
