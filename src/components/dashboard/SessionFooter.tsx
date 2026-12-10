"use client";

/** Session footer: signed-in email, legal links, sign out. */

import { useState } from "react";
import Link from "next/link";
import { CircleNotch, SignOut } from "@/components/phosphor";
import { createBrowserClient } from "@/lib/supabase";
import { cn } from "@/lib/utils";

export function SessionFooter({
    email,
    collapsed = false,
    onNavigate,
}: {
    email: string | null;
    collapsed?: boolean;
    onNavigate?: () => void;
}) {
    const [signingOut, setSigningOut] = useState(false);

    const handleSignOut = async () => {
        setSigningOut(true);
        const supabase = createBrowserClient();
        await supabase.auth.signOut();
        window.location.href = "/login";
    };

    if (collapsed) {
        return (
            <div className="flex justify-center pt-2.5">
                <button
                    onClick={() => void handleSignOut()}
                    disabled={signingOut}
                    title={email ? `Sign out (${email})` : "Sign out"}
                    aria-label="Sign out"
                    className="p-2 rounded-lg text-muted-foreground hover:text-destructive hover:bg-muted/60 disabled:opacity-60 transition-colors focus:outline-none focus-visible:ring-2 focus-visible:ring-ring/40"
                >
                    {signingOut ? <CircleNotch className="w-4 h-4 animate-spin" /> : <SignOut className="w-4 h-4" />}
                </button>
            </div>
        );
    }

    return (
        <div className="pt-2.5 px-1">
            {email && (
                <div className="px-2 pb-1">
                    <p className="text-[11px] text-muted-foreground">Signed in as</p>
                    <p className="text-[11px] text-foreground/80 font-medium break-all">{email}</p>
                </div>
            )}
            <div className="mt-1 flex items-center gap-1 px-2 text-[11px] text-muted-foreground">
                <Link href="/privacy-policy" className="hover:text-foreground transition-colors" onClick={onNavigate}>
                    Privacy
                </Link>
                <span aria-hidden="true">·</span>
                <Link href="/terms" className="hover:text-foreground transition-colors" onClick={onNavigate}>
                    Terms
                </Link>
            </div>
            <button
                onClick={() => void handleSignOut()}
                disabled={signingOut}
                className={cn(
                    "mt-1.5 w-full flex items-center gap-2 px-2 py-1.5 rounded-lg text-[12.5px] font-medium",
                    "text-muted-foreground hover:text-destructive hover:bg-muted/60 disabled:opacity-60 transition-colors",
                    "focus:outline-none focus-visible:ring-2 focus-visible:ring-ring/40"
                )}
            >
                {signingOut ? <CircleNotch className="w-3.5 h-3.5 animate-spin" /> : <SignOut className="w-3.5 h-3.5" />}
                {signingOut ? "Signing out…" : "Sign out"}
            </button>
        </div>
    );
}
