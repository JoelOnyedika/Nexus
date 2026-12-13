const currency = (code: string, compact: boolean) =>
  new Intl.NumberFormat('en-US', {
    style: 'currency', currency: code, maximumFractionDigits: 0,
    ...(compact ? { notation: 'compact' as const, maximumFractionDigits: 1 } : {}),
  });

export const money = (n: number | null | undefined, code = 'USD') => currency(code, false).format(n ?? 0);
export const moneyCompact = (n: number | null | undefined, code = 'USD') => currency(code, true).format(n ?? 0);
export const number = (n: number | null | undefined) => new Intl.NumberFormat('en-US').format(n ?? 0);

export function timeAgo(iso: string | null | undefined): string {
  if (!iso) return '';
  const s = Math.max(0, (Date.now() - new Date(iso).getTime()) / 1000);
  if (s < 45) return 'just now';
  if (s < 3600) return `${Math.round(s / 60)}m ago`;
  if (s < 86400) return `${Math.round(s / 3600)}h ago`;
  if (s < 86400 * 7) return `${Math.round(s / 86400)}d ago`;
  return new Date(iso).toLocaleDateString('en-US', { month: 'short', day: 'numeric' });
}

export const initials = (name: string | null | undefined) =>
  (name ?? '?').split(/\s+/).filter(Boolean).slice(0, 2).map((p) => p[0]!.toUpperCase()).join('') || '?';

export const slugify = (s: string) =>
  s.toLowerCase().trim().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40);
