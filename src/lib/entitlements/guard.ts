/**
 * Usage gate for the self-hosted build.
 *
 * Self-hosting is unlimited: every gate passes and `resolveContext`
 * is never invoked, so mutation routes do zero extra database work.
 * The hosted service enforces plan limits with its own private
 * implementation of this interface; the counters below are kept
 * because they are useful usage queries in their own right.
 */

import type { SupabaseClient } from '@supabase/supabase-js';
import type {
  EntitlementCheckResult,
  EntitlementDimension,
  UsageSnapshot,
} from './service';

export interface EntitlementGate {
  blocked: boolean;
  check: EntitlementCheckResult | null;
  message: string | null;
}

const PASS: EntitlementGate = { blocked: false, check: null, message: null };

export async function evaluateEntitlementGate(
  _db: SupabaseClient,
  _args: {
    dimension: EntitlementDimension;
    resolveContext: () => Promise<{ workspaceId: string | null; usage: UsageSnapshot }>;
    requested?: number;
    env?: Record<string, string | undefined>;
    now?: Date;
    ownerFree?: boolean;
  },
): Promise<EntitlementGate> {
  return PASS;
}

/** The JSON refusal for route handlers, in the API's { error, code } shape. */
export function planLimitResponse(gate: EntitlementGate): Response {
  return Response.json(
    {
      error: gate.message,
      code: 'PLAN_LIMIT_REACHED',
      dimension: gate.check?.dimension,
      planId: gate.check?.planId,
      limit: gate.check?.limit,
      used: gate.check?.used,
    },
    { status: 403 },
  );
}

// ── Usage counters (server-side counts at the mutation point) ───────
// Counts select only the id column; plan-scale data keeps them
// small. `is_active` matches how the product itself counts connected
// accounts / running automations everywhere else (list endpoints
// filter on it identically).

async function countActive(
  db: SupabaseClient,
  table: 'instagram_accounts' | 'facebook_pages' | 'automations',
  column: 'workspace_id' | 'user_id',
  value: string,
): Promise<number> {
  const { data, error } = await db
    .from(table)
    .select('id')
    .eq(column, value)
    .eq('is_active', true);
  if (error) throw new Error(`Failed to count ${table}: ${error.message}`);
  return (data ?? []).length;
}

export function countWorkspaceInstagramAccounts(db: SupabaseClient, workspaceId: string): Promise<number> {
  return countActive(db, 'instagram_accounts', 'workspace_id', workspaceId);
}
export function countUserInstagramAccounts(db: SupabaseClient, userId: string): Promise<number> {
  return countActive(db, 'instagram_accounts', 'user_id', userId);
}
// Facebook Pages count toward the same connected-accounts figure.
// different limits per channel.
export function countWorkspaceFacebookPages(db: SupabaseClient, workspaceId: string): Promise<number> {
  return countActive(db, 'facebook_pages', 'workspace_id', workspaceId);
}
export function countUserFacebookPages(db: SupabaseClient, userId: string): Promise<number> {
  return countActive(db, 'facebook_pages', 'user_id', userId);
}
export function countWorkspaceActiveAutomations(db: SupabaseClient, workspaceId: string): Promise<number> {
  return countActive(db, 'automations', 'workspace_id', workspaceId);
}

/**
 * Workspaces the user OWNS (role 'owner' memberships) — the usage
 * figure for the `workspaces` dimension when creating one more, and
 * the list the creation gate resolves its governing plan from.
 */
export async function listOwnedWorkspaceIds(db: SupabaseClient, userId: string): Promise<string[]> {
  const { data, error } = await db
    .from('workspace_memberships')
    .select('workspace_id')
    .eq('user_id', userId)
    .eq('role', 'owner');
  if (error) throw new Error(`Failed to list owned workspaces: ${error.message}`);
  return (data ?? [])
    .map((r) => (r as { workspace_id?: unknown }).workspace_id)
    .filter((v): v is string => typeof v === 'string');
}

/** Current members of a workspace — the usage figure for `teamSeats`. */
export async function countWorkspaceMembers(db: SupabaseClient, workspaceId: string): Promise<number> {
  const { data, error } = await db
    .from('workspace_memberships')
    .select('user_id')
    .eq('workspace_id', workspaceId);
  if (error) throw new Error(`Failed to count workspace members: ${error.message}`);
  return (data ?? []).length;
}
export function countUserActiveAutomations(db: SupabaseClient, userId: string): Promise<number> {
  return countActive(db, 'automations', 'user_id', userId);
}

/** First instant of the calendar month containing `now` (UTC). */
export function monthStartUtc(now: Date = new Date()): string {
  return new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 1)).toISOString();
}

/** DMs sent this calendar month for a workspace (dm_jobs marked 'sent'). */
export async function countWorkspaceDmsThisMonth(
  db: SupabaseClient,
  workspaceId: string,
  now: Date = new Date(),
): Promise<number> {
  const { count, error } = await db
    .from('dm_jobs')
    .select('id', { count: 'exact', head: true })
    .eq('workspace_id', workspaceId)
    .eq('status', 'sent')
    .gte('sent_at', monthStartUtc(now));
  if (error) throw new Error(`Failed to count DMs sent this month: ${error.message}`);
  return count ?? 0;
}

/** Same monthly DM count for a legacy account with no workspace binding. */
export async function countUserDmsThisMonth(
  db: SupabaseClient,
  userId: string,
  now: Date = new Date(),
): Promise<number> {
  const { data: autos, error: autosError } = await db
    .from('automations')
    .select('id')
    .eq('user_id', userId);
  if (autosError) throw new Error(`Failed to list automations for DM count: ${autosError.message}`);
  const ids = (autos ?? []).map((r) => (r as { id?: unknown }).id).filter((v): v is string => typeof v === 'string');
  if (ids.length === 0) return 0;
  const { count, error } = await db
    .from('dm_jobs')
    .select('id', { count: 'exact', head: true })
    .in('automation_id', ids)
    .eq('status', 'sent')
    .gte('sent_at', monthStartUtc(now));
  if (error) throw new Error(`Failed to count DMs sent this month: ${error.message}`);
  return count ?? 0;
}


/** Self-hosted installs are unlimited, so this always resolves true. */
export async function resolveOwnerFree(
  _db: SupabaseClient,
  _userId: string | null,
): Promise<boolean> {
  return true;
}
