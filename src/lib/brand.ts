/**
 * Open AutoDM brand kit — single source of truth (owner, 2026-12-03).
 *
 * Every value here is read from the codebase, not invented:
 *  - Orange / pink are the logo's gradient stops, previously
 *    hardcoded in src/components/ui/Logo.tsx (which now imports
 *    them from here) — the gradient bubble mark, orange #F97316
 *    bottom-left → pink #EC4899 top-right.
 *  - The 120deg gradient is the sidebar active pill
 *    (linear-gradient(120deg,#F97316,#EC4899)).
 *  - Background / surface / text / border are the dark tokens in
 *    src/app/globals.css (:root, dark-only since 2026-11-10).
 *  - Fonts are the next/font definitions in src/app/layout.tsx:
 *    Plus Jakarta Sans for everything, Instrument Serif Italic for
 *    accent words.
 * The /brand-kit page renders from this module; tests pin it here.
 * (Pure TS on purpose: vitest cannot parse the JSX in Logo.tsx,
 * so this module must not import any .tsx file.)
 */
export const BRAND_ORANGE = '#F97316';
export const BRAND_PINK = '#EC4899';

export const BRAND_GRADIENT = `linear-gradient(120deg, ${BRAND_ORANGE}, ${BRAND_PINK})`;

export interface BrandColor {
  name: string;
  role: string;
  hex: string;
  /** CSS value shown/copied — hex for solids, gradient for the brand gradient. */
  css: string;
  /** True for the gradient row (renders a gradient bar, not a solid swatch). */
  gradient?: boolean;
}

export const BRAND_COLORS: BrandColor[] = [
  { name: 'Brand Orange', role: 'Primary', hex: BRAND_ORANGE, css: BRAND_ORANGE },
  { name: 'Brand Pink', role: 'Accent', hex: BRAND_PINK, css: BRAND_PINK },
  {
    name: 'Brand Gradient',
    role: 'Logo + accent',
    hex: `${BRAND_ORANGE} → ${BRAND_PINK}`,
    css: BRAND_GRADIENT,
    gradient: true,
  },
  { name: 'Background', role: 'Page ground', hex: '#141412', css: '#141412' },
  { name: 'Card', role: 'Card surface', hex: '#121215', css: '#121215' },
  { name: 'Surface', role: 'Raised surface', hex: '#1C1C1A', css: '#1C1C1A' },
  { name: 'Surface 2', role: 'Pills + popovers', hex: '#232320', css: '#232320' },
  { name: 'Text', role: 'Primary text', hex: '#FFFFEB', css: '#FFFFEB' },
  { name: 'Muted text', role: 'Secondary text', hex: '#D6D6DE', css: '#D6D6DE' },
  { name: 'Border', role: 'Hairlines', hex: '#2F2F37', css: '#2F2F37' },
  { name: 'Supporting Green', role: 'Secondary accent', hex: '#34D399', css: '#34D399' },
];

export interface BrandFont {
  name: string;
  role: string;
  /** Sample text rendered in the font on the page. */
  sample: string;
  className: string;
}

export const BRAND_FONTS: BrandFont[] = [
  {
    name: 'Plus Jakarta Sans',
    role: 'Headings + body',
    sample: 'Turn comments into DMs.',
    className: 'font-sans',
  },
  {
    name: 'Instrument Serif Italic',
    role: 'Accent words only',
    sample: 'Automatic, in your words.',
    className: 'font-accent',
  },
];

export const BRAND_VOICE = 'Short and direct — what it does, in plain words.';
