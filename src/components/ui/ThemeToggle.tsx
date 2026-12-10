"use client";

/**
 * ThemeToggle — light/dark mode toggle (owner directive 2026-12-06:
 * add a light mode toggle).
 *
 * Lives in the public header (PublicHeader), the (saas) shell header,
 * the legal layout header, and the dashboard Topbar, so the user can
 * reach it on every page. Dark is the default; the choice persists
 * in localStorage under the "opendm-theme" key (see
 * components/theme/theme-script.ts) and the pre-paint script applies
 * it before first paint — no flash on load, no cookie needed.
 *
 * next-themes' useTheme resolves the theme only after mount, so the
 * button renders the Moon (dark) icon until mounted — the dark
 * default, matching the class the pre-paint script already set.
 * The icon then follows the resolved theme: Sun in light mode
 * (tap → dark), Moon in dark mode (tap → light). Plain button, no
 * animation; the accessible label names the action.
 */
import { useEffect, useState } from "react";
import { useTheme } from "next-themes";
import { Moon, Sun } from "@/components/phosphor";

export function ThemeToggle() {
  const { resolvedTheme, setTheme } = useTheme();
  const [mounted, setMounted] = useState(false);

  useEffect(() => {
    setMounted(true);
  }, []);

  const isLight = mounted && resolvedTheme === "light";

  return (
    <button
      type="button"
      onClick={() => setTheme(isLight ? "dark" : "light")}
      className="inline-flex h-9 w-9 items-center justify-center rounded-md text-muted-foreground transition-colors hover:bg-muted hover:text-foreground"
      aria-label={isLight ? "Switch to dark mode" : "Switch to light mode"}
      title={isLight ? "Switch to dark mode" : "Switch to light mode"}
    >
      {isLight ? <Sun className="h-4 w-4" /> : <Moon className="h-4 w-4" />}
    </button>
  );
}
