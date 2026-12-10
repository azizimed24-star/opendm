import Link from "next/link";
import { LogoMark, LogoWordmark } from "@/components/ui/Logo";
import { ThemeToggle } from "@/components/ui/ThemeToggle";

/**
 * Minimal self-host landing. The hosted service at opendm.in has its
 * own marketing site; this page just gets an operator into the console.
 */
export default function HomePage() {
  return (
    <div className="flex min-h-screen flex-col bg-background text-foreground">
      <header className="mx-auto flex h-16 w-full max-w-5xl items-center justify-between px-6">
        <span className="flex items-center gap-3">
          <LogoMark className="h-8 w-8" />
          <LogoWordmark className="text-[15px]" />
        </span>
        <span className="flex items-center gap-2">
          <ThemeToggle />
          <Link
            href="/login"
            className="inline-flex h-9 items-center rounded-md px-3 text-sm text-muted-foreground transition-colors hover:text-foreground"
          >
            Sign in
          </Link>
        </span>
      </header>
      <main className="mx-auto flex w-full max-w-5xl flex-1 flex-col justify-center px-6 py-20">
        <h1 className="max-w-2xl font-heading text-4xl font-semibold leading-tight tracking-tight">
          Comment-to-DM automation, on your own infrastructure.
        </h1>
        <p className="mt-4 max-w-xl text-[15px] leading-relaxed text-muted-foreground">
          OpenDM turns Instagram and Facebook comments into DMs — keyword triggers,
          follow-up flows, opt-out handling — through your own Meta app. No per-DM pricing,
          no seat limits.
        </p>
        <div className="mt-8 flex flex-wrap gap-3">
          <Link
            href="/signup"
            className="inline-flex h-10 items-center rounded-lg bg-foreground px-5 text-sm font-semibold text-background transition-opacity hover:opacity-90"
          >
            Create account
          </Link>
          <Link
            href="/login"
            className="inline-flex h-10 items-center rounded-lg border border-border px-5 text-sm font-medium transition-colors hover:bg-muted"
          >
            Sign in
          </Link>
        </div>
        <p className="mt-10 text-sm text-muted-foreground">
          Don&apos;t want to run it yourself? The hosted version lives at{" "}
          <a href="https://opendm.in" className="underline underline-offset-4">opendm.in</a>.
        </p>
      </main>
      <footer className="mx-auto flex w-full max-w-5xl flex-wrap gap-x-5 gap-y-2 px-6 py-8 text-[13px] text-muted-foreground">
        <span>OpenDM — open source (MIT)</span>
        <Link href="/privacy-policy" className="transition-colors hover:text-foreground">Privacy Policy</Link>
        <Link href="/terms" className="transition-colors hover:text-foreground">Terms</Link>
        <Link href="/data-deletion" className="transition-colors hover:text-foreground">Data deletion</Link>
      </footer>
    </div>
  );
}
