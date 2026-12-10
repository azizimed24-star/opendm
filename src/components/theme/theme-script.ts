/**
 * Theme — pre-paint script (owner directive 2026-12-06, light mode
 * toggle).
 *
 * Runs in <head> before first paint (same pattern as the brand
 * intro gate in components/home/intro.ts): reads the stored theme
 * from localStorage under THEME_STORAGE_KEY — the same key the
 * next-themes ThemeProvider is configured with (see
 * components/providers/Providers.tsx) — and puts the matching
 * class on <html> so the first paint already uses the stored
 * theme. No stored value (first visit) or any error → dark, the
 * default. The <html> element already carries
 * suppressHydrationWarning, so the class set here never trips a
 * hydration mismatch; next-themes reconciles the same value once
 * React hydrates.
 *
 * No cookie is set: the script runs before paint, so the
 * server-rendered HTML never flashes the wrong theme.
 */
export const THEME_STORAGE_KEY = "opendm-theme";

export const themeScript = `(function(){try{
var t=null;try{t=localStorage.getItem("${THEME_STORAGE_KEY}")}catch(e){}
var h=document.documentElement;
h.classList.remove("light","dark");
h.classList.add(t==="light"?"light":"dark");
}catch(e){try{document.documentElement.classList.add("dark")}catch(e2){}}})();`;
