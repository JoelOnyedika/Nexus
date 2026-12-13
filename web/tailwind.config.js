/** Colors are CSS variables (space-separated RGB) so one class works in light and dark. */
const v = (name) => `rgb(var(--${name}) / <alpha-value>)`;

/** @type {import('tailwindcss').Config} */
export default {
  darkMode: 'class',
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  theme: {
    extend: {
      colors: {
        canvas: v('canvas'),
        surface: v('surface'),
        sunken: v('sunken'),
        ink: v('ink'),
        muted: v('muted'),
        subtle: v('subtle'),
        line: v('line'),
        'line-strong': v('line-strong'),
        accent: v('accent'),
        'accent-strong': v('accent-strong'),
        'accent-soft': v('accent-soft'),
        success: v('success'),
        'success-soft': v('success-soft'),
        warn: v('warn'),
        'warn-soft': v('warn-soft'),
        danger: v('danger'),
        'danger-soft': v('danger-soft'),
        info: v('info'),
        'info-soft': v('info-soft'),
      },
      fontFamily: { sans: ['Inter', 'ui-sans-serif', 'system-ui', '-apple-system', 'Segoe UI', 'sans-serif'] },
      boxShadow: {
        card: '0 1px 2px rgb(var(--shadow) / 0.05), 0 1px 1px rgb(var(--shadow) / 0.03)',
        pop: '0 12px 40px rgb(var(--shadow) / 0.16), 0 2px 8px rgb(var(--shadow) / 0.08)',
      },
      borderRadius: { xl: '0.875rem' },
      keyframes: {
        'fade-in': { from: { opacity: '0', transform: 'translateY(4px)' }, to: { opacity: '1', transform: 'none' } },
        'slide-in': { from: { opacity: '0', transform: 'translateX(16px)' }, to: { opacity: '1', transform: 'none' } },
      },
      animation: { 'fade-in': 'fade-in .18s ease-out', 'slide-in': 'slide-in .22s ease-out' },
    },
  },
  plugins: [],
};
