import type { Metadata } from "next";
import { SignupForm } from "@/components/auth/SignupForm";
import { LogoMark, LogoWordmark } from "@/components/ui/Logo";
import { ThemeToggle } from "@/components/ui/ThemeToggle";

export const metadata: Metadata = {
    title: "Create account",
    robots: { index: false },
};

export default function SignupPage() {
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
                    Create your account
                </h1>
                <p className="mt-3 max-w-md text-center text-[15px] text-muted-foreground">
                    First time here? Create the account, then run the Setup Wizard with your Meta app.
                </p>
                <div className="mt-10 flex w-full justify-center">
                    <SignupForm />
                </div>
                <p className="mt-6 text-center text-[13px] text-muted-foreground">
                    Already have an account?{" "}
                    <a href="/login" className="font-medium text-foreground underline underline-offset-4">
                        Sign in
                    </a>
                </p>
            </main>
        </div>
    );
}
