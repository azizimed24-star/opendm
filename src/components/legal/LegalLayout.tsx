import Link from "next/link";
import { LogoMark, LogoWordmark } from "@/components/ui/Logo";

/** Minimal shell for legal pages on a self-hosted instance. */
export function LegalLayout({
  title,
  subtitle,
  children,
}: {
  title: string;
  subtitle?: string;
  lastUpdated?: string;
  activePath?: string;
  children: React.ReactNode;
}) {
  return (
    <div className="flex min-h-screen flex-col bg-background text-foreground">
      <header className="mx-auto flex h-16 w-full max-w-3xl items-center px-6">
        <Link href="/" className="flex items-center gap-3" aria-label="OpenDM home">
          <LogoMark className="h-8 w-8" />
          <LogoWordmark className="text-[15px]" />
        </Link>
      </header>
      <main className="mx-auto w-full max-w-3xl flex-1 px-6 py-12">
        <h1 className="font-heading text-3xl font-semibold tracking-tight">{title}</h1>
        {subtitle && <p className="mt-3 text-[15px] leading-relaxed text-muted-foreground">{subtitle}</p>}
        <div className="mt-8 space-y-6 text-[15px] leading-relaxed [&_h2]:font-heading [&_h2]:text-lg [&_h2]:font-semibold [&_p]:text-muted-foreground [&_li]:text-muted-foreground">
          {children}
        </div>
      </main>
      <footer className="mx-auto flex w-full max-w-3xl flex-wrap gap-x-5 gap-y-2 px-6 py-8 text-[13px] text-muted-foreground">
        <Link href="/privacy-policy" className="hover:text-foreground">Privacy Policy</Link>
        <Link href="/terms" className="hover:text-foreground">Terms</Link>
        <Link href="/data-deletion" className="hover:text-foreground">Data deletion</Link>
      </footer>
    </div>
  );
}
