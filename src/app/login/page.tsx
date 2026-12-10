import type { Metadata } from "next";
import { LoginForm } from "@/components/auth/LoginForm";
import { LogoMark, LogoWordmark } from "@/components/ui/Logo";
import { ThemeToggle } from "@/components/ui/ThemeToggle";

export const metadata: Metadata = {
    title: "Sign in",
    description: "Sign in to your OpenDM console.",
    robots: { index: false },
};

export default function LoginPage() {
    return (
        <div className="flex min-h-screen flex-col bg-background text-foreground">
            <header className="mx-auto flex h-16 w-full max-w-7xl items-center justify-between px-6 lg:px-10">
                <a href="/" className="flex items-center gap-3" aria-label="OpenDM home">
                    <LogoMark className="h-8 w-8" />
                    <LogoWordmark className="text-[15px]" />
                </a>
                <ThemeToggle />
            </header>
            <main className="flex flex-1 flex-col items-center justify-center px-6 py-14">
                <h1 className="text-center font-heading text-2xl font-semibold tracking-tight">
                    Sign in to OpenDM
                </h1>
                <p className="mt-3 max-w-md text-center text-[15px] text-muted-foreground">
                    Your comment-to-DM automation console.
                </p>
                <div className="mt-10 flex w-full justify-center">
                    <LoginForm signupOpen />
                </div>
            </main>
            <footer className="flex flex-wrap items-center justify-center gap-x-5 gap-y-2 px-6 py-8 text-[13px] text-muted-foreground">
                <span>OpenDM</span>
                <a href="/privacy-policy" className="transition-colors hover:text-foreground">Privacy Policy</a>
                <a href="/terms" className="transition-colors hover:text-foreground">Terms</a>
            </footer>
        </div>
    );
}
