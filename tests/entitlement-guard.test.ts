/**
 * Usage gate (self-hosted): every gate passes, the context thunk is
 * never invoked, and the usage counters count only is_active rows
 * scoped by workspace or user.
 */
import { describe, it, expect, afterEach } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import { createFakeSupabase } from './helpers/fake-supabase';
import {
  evaluateEntitlementGate,
  planLimitResponse,
  countUserActiveAutomations,
  countUserInstagramAccounts,
  countWorkspaceActiveAutomations,
  countWorkspaceInstagramAccounts,
  countWorkspaceDmsThisMonth,
  countUserDmsThisMonth,
  monthStartUtc,
} from '@/lib/entitlements/guard';

const WS = '50000000-0000-4000-8000-000000000001';
const USER = 'user-guard-1';
const ON = { ENTITLEMENTS_ENFORCED: 'true' };
// Default flipped ON 2026-11-30 (P0 review fix C1) — "flag off" must now
// be pinned explicitly; an empty env no longer means off.
const OFF = { ENTITLEMENTS_ENFORCED: 'false' };
const FUTURE = '2027-01-01T00:00:00.000Z';
const PAST = '2026-01-01T00:00:00.000Z';

function subRow(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    id: 'sub-guard-1',
    workspace_id: WS,
    plan_id: 'creator-pro',
    lifecycle_status: 'active',
    provider: 'card',
    provider_subscription_id: null,
    provider_customer_id: null,
    billing_period: 'monthly',
    amount_minor: 50_000,
    currency: 'INR',
    current_period_start: '2026-10-01T00:00:00.000Z',
    current_period_end: FUTURE,
    trial_ends_at: null,
    cancel_at_period_end: false,
    raw: {},
    ...overrides,
  };
}

describe('usage gate — self-hosted installs are unlimited', () => {
  it('never resolves context, computes no check, never blocks', async () => {
    const fake = createFakeSupabase({ subscriptions: [subRow()] });
    let resolved = false;
    const gate = await evaluateEntitlementGate(fake.client as unknown as SupabaseClient, {
      dimension: 'instagramAccounts',
      env: OFF,
      resolveContext: async () => {
        resolved = true;
        return { workspaceId: WS, usage: { instagramAccounts: 999 } };
      },
    });
    expect(gate.blocked).toBe(false);
    expect(gate.check).toBeNull();
    expect(gate.message).toBeNull();
    expect(resolved).toBe(false);
  });
});

describe('entitlement guard — usage counters', () => {
  it('count only is_active rows, in the requested scope', async () => {
    const fake = createFakeSupabase({
      instagram_accounts: [
        { id: 'a1', user_id: USER, workspace_id: WS, is_active: true },
        { id: 'a2', user_id: USER, workspace_id: WS, is_active: true },
        { id: 'a3', user_id: USER, workspace_id: WS, is_active: false },
        { id: 'a4', user_id: 'someone-else', workspace_id: 'other-ws', is_active: true },
      ],
      automations: [
        { id: 'm1', user_id: USER, workspace_id: WS, is_active: true },
        { id: 'm2', user_id: USER, workspace_id: null, is_active: true },
        { id: 'm3', user_id: USER, workspace_id: WS, is_active: false },
      ],
    });
    const db = fake.client as unknown as SupabaseClient;
    expect(await countWorkspaceInstagramAccounts(db, WS)).toBe(2);
    expect(await countUserInstagramAccounts(db, USER)).toBe(2);
    expect(await countWorkspaceActiveAutomations(db, WS)).toBe(1);
    expect(await countUserActiveAutomations(db, USER)).toBe(2);
  });

  // Monthly DM counters (Free cap 1,000/month, owner 2026-12-02):
  // only dm_jobs rows marked 'sent' inside the current calendar
  // month count — queued rows, last month's sends and other
  // workspaces' sends do not.
  it('countWorkspaceDmsThisMonth counts only this-month sent rows for the workspace', async () => {
    const now = new Date('2026-12-15T12:00:00Z');
    expect(monthStartUtc(now)).toBe('2026-12-01T00:00:00.000Z');
    const fake = createFakeSupabase({
      dm_jobs: [
        { id: 'j1', workspace_id: WS, status: 'sent', sent_at: '2026-12-02T10:00:00.000Z' },
        { id: 'j2', workspace_id: WS, status: 'sent', sent_at: '2026-12-14T23:59:59.000Z' },
        { id: 'j3', workspace_id: WS, status: 'sent', sent_at: '2026-11-30T23:59:59.000Z' },
        { id: 'j4', workspace_id: WS, status: 'queued', sent_at: null },
        { id: 'j5', workspace_id: WS, status: 'failed', sent_at: null },
        { id: 'j6', workspace_id: 'other-ws', status: 'sent', sent_at: '2026-12-03T10:00:00.000Z' },
        { id: 'j7', workspace_id: null, status: 'sent', sent_at: '2026-12-03T10:00:00.000Z' },
      ],
    });
    const db = fake.client as unknown as SupabaseClient;
    expect(await countWorkspaceDmsThisMonth(db, WS, now)).toBe(2);
    expect(await countWorkspaceDmsThisMonth(db, 'other-ws', now)).toBe(1);
  });

  it('countUserDmsThisMonth counts the owner’s sent rows across their automations', async () => {
    const now = new Date('2026-12-15T12:00:00Z');
    const fake = createFakeSupabase({
      automations: [
        { id: 'm1', user_id: USER, workspace_id: null },
        { id: 'm2', user_id: USER, workspace_id: null },
        { id: 'm3', user_id: 'someone-else', workspace_id: null },
      ],
      dm_jobs: [
        { id: 'j1', automation_id: 'm1', workspace_id: null, status: 'sent', sent_at: '2026-12-02T10:00:00.000Z' },
        { id: 'j2', automation_id: 'm2', workspace_id: null, status: 'sent', sent_at: '2026-12-05T10:00:00.000Z' },
        { id: 'j3', automation_id: 'm2', workspace_id: null, status: 'sent', sent_at: '2026-11-20T10:00:00.000Z' },
        { id: 'j4', automation_id: 'm3', workspace_id: null, status: 'sent', sent_at: '2026-12-02T10:00:00.000Z' },
        { id: 'j5', automation_id: 'm1', workspace_id: null, status: 'queued', sent_at: null },
      ],
    });
    const db = fake.client as unknown as SupabaseClient;
    expect(await countUserDmsThisMonth(db, USER, now)).toBe(2);
    expect(await countUserDmsThisMonth(db, 'someone-else', now)).toBe(1);
    expect(await countUserDmsThisMonth(db, 'nobody', now)).toBe(0);
  });
});

