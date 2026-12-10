import type { Metadata } from "next";
import { cookies, headers } from "next/headers";
import { Sidebar, MobileSidebar } from "@/components/dashboard/Sidebar";
import { Topbar } from "@/components/dashboard/Topbar";
import { ScrollMorph } from "@/components/ui/ScrollMorph";
import { PageTransition } from "@/components/motion/primitives";
import { readWorkspaceFlags } from "@/lib/tenancy/workspaceFlags";
import { WorkspaceProvider } from "@/components/workspace/WorkspaceProvider";
import { createServerClient } from "@/lib/supabase";
import { readVerifiedUserEmail } from "@/lib/verifiedUserEmailHeader";

/** The signed-in console is never indexed. */
export const metadata: Metadata = {
    robots: { index: false, follow: false },
};

/** Verified user email for the shell, from middleware header or session. */
async function readVerifiedUser(): Promise<{ id: string | null; email: string | null } | null> {
    try {
        const headerStore = await headers();
        const fromHeader = readVerifiedUserEmail(headerStore);
        if (fromHeader) return { id: null, email: fromHeader };
    } catch {
        // Fall through to the getUser() fallback below.
    }
    try {
        const cookieStore = await cookies();
        const supabase = createServerClient(cookieStore);
        const {
            data: { user },
        } = await supabase.auth.getUser();
        if (!user) return null;
        return { id: user.id, email: user.email ?? null };
    } catch {
        return null;
    }
}

export default async function MainLayout({
    children,
}: {
    children: React.ReactNode;
}) {
    const workspaceRuntimeEnabled = readWorkspaceFlags(process.env).workspaceRuntimeEnabled;
    const verifiedUser = await readVerifiedUser();
    const userEmail = verifiedUser?.email ?? null;
    return (
        <WorkspaceProvider workspaceRuntimeEnabled={workspaceRuntimeEnabled}>
        <div className="h-screen bg-background text-foreground flex overflow-hidden">

            {/* Desktop Sidebar (Collapsible) */}
            <Sidebar workspaceRuntimeEnabled={workspaceRuntimeEnabled} userEmail={userEmail} />

            {/* Mobile drawer (opened by the Topbar hamburger) */}
            <MobileSidebar workspaceRuntimeEnabled={workspaceRuntimeEnabled} userEmail={userEmail} />

            {/* Main Content Area */}
            <div className="flex-1 flex flex-col overflow-hidden relative z-10">
                <Topbar />

                <ScrollMorph />
                <main className="flex-1 overflow-y-auto p-4 md:p-8 lg:p-10 scroll-smooth">
                    <PageTransition>{children}</PageTransition>
                </main>
            </div>
        </div>
        </WorkspaceProvider>
    );
}
