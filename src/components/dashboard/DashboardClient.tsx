"use client";

import Link from "next/link";
import { useAutomations } from "@/hooks/useAutomations";
import { useInstagramAccounts } from "@/hooks/useInstagramAccounts";
import { useFacebookPages } from "@/hooks/useFacebookPages";
import { useActivity } from "@/hooks/useActivity";

/**
 * Self-hosted dashboard: connected accounts, automations and recent
 * activity at a glance. No plan or billing surfaces — a self-hosted
 * instance is unlimited.
 */
export default function DashboardClient() {
    const { data: automations, isPending: automationsPending } = useAutomations();
    const { data: igAccounts } = useInstagramAccounts();
    const { data: fbPages } = useFacebookPages();
    const { data: activity } = useActivity(null, 10);

    const activeAutomations = (automations ?? []).filter((a) => a.is_active).length;
    const totalDms = (automations ?? []).reduce((sum, a) => sum + (a.total_dms_sent ?? 0), 0);
    const connected = (igAccounts?.length ?? 0) + (fbPages?.length ?? 0);

    const stats = [
        { label: "Connected accounts", value: connected },
        { label: "Active automations", value: activeAutomations },
        { label: "DMs sent", value: totalDms },
    ];

    return (
        <div className="mx-auto w-full max-w-5xl space-y-8">
            <div>
                <h2 className="text-xl font-heading font-semibold tracking-tight">Dashboard</h2>
                <p className="mt-1 text-sm text-muted-foreground">
                    Comment-to-DM automation for Instagram and Facebook, running on your own infrastructure.
                </p>
            </div>

            <div className="grid gap-4 sm:grid-cols-3">
                {stats.map((stat) => (
                    <div key={stat.label} className="rounded-xl border border-border bg-card p-5">
                        <div className="text-2xl font-heading font-semibold">{stat.value}</div>
                        <div className="mt-1 text-[13px] text-muted-foreground">{stat.label}</div>
                    </div>
                ))}
            </div>

            {connected === 0 && (
                <div className="rounded-xl border border-border bg-card p-5">
                    <h3 className="font-heading font-semibold">Get started</h3>
                    <ol className="mt-2 list-decimal space-y-1 pl-5 text-sm text-muted-foreground">
                        <li>Run the <Link className="underline" href="/setup">Setup Wizard</Link> with your Meta app.</li>
                        <li>Connect an Instagram account or Facebook Page in <Link className="underline" href="/settings">Settings</Link>.</li>
                        <li>Create your first <Link className="underline" href="/automations">automation</Link>.</li>
                    </ol>
                </div>
            )}

            <div className="rounded-xl border border-border bg-card p-5">
                <h3 className="font-heading font-semibold">Recent activity</h3>
                {automationsPending ? (
                    <p className="mt-2 text-sm text-muted-foreground">Loading…</p>
                ) : !activity || activity.length === 0 ? (
                    <p className="mt-2 text-sm text-muted-foreground">No recent events yet.</p>
                ) : (
                    <ul className="mt-3 space-y-2 text-sm">
                        {activity.map((item) => (
                            <li key={item.id} className="flex items-center justify-between gap-4">
                                <span className="truncate">{item.automationName}</span>
                                <span className="shrink-0 text-muted-foreground">
                                    {item.status} · {new Date(item.timestamp).toLocaleString()}
                                </span>
                            </li>
                        ))}
                    </ul>
                )}
            </div>
        </div>
    );
}
