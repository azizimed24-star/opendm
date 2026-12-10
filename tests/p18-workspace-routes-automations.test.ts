/**
 * Programme 18 / Phase D — workspace-mode automations routes.
 *
 * Pins, against the FakeSupabase harness:
 *  - flag OFF ⇒ legacy behaviour (list scoped by user_id; by-id PUT
 *    scoped by user_id) — the pre-P18 contract, unchanged;
 *  - flag ON ⇒ member lists/creates in own workspace only; viewer reads
 *    but cannot write; a user with two workspaces sees only the selected
 *    workspace's rows; foreign automation/account ids ⇒ 404 with zero
 *    mutation; create with a foreign account is rejected; a created
 *    automation is stamped with the ctx workspace_id (TW-1).
 */
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { FakeSupabase } from './helpers/fakeSupabase';

const fake = new FakeSupabase();

vi.mock('@/lib/auth', () => ({
  getAuthenticatedUser: vi.fn(),
  unauthorized: () => Response.json({ error: 'Unauthorized' }, { status: 401 }),
}));
vi.mock('@/lib/supabase/service', () => ({ createServiceClient: vi.fn() }));

import { GET, POST } from '@/app/api/automations/route';
import { PUT, DELETE } from '@/app/api/automations/[id]/route';
import { getAuthenticatedUser } from '@/lib/auth';
import { createServiceClient } from '@/lib/supabase/service';
import type { SupabaseClient } from '@supabase/supabase-js';

const mockAuth = vi.mocked(getAuthenticatedUser);

const WS_A = '11111111-1111-4111-8111-111111111111';
const WS_B = '22222222-2222-4222-8222-222222222222';
const ACCT_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ACCT_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const ACCT_NULL = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const PAGE_A = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const PAGE_NULL = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';

const OWNER_A = { id: 'user-owner-a', email: 'oa@example.com' };
const MEMBER_A = { id: 'user-member-a', email: 'ma@example.com' };
const VIEWER_A = { id: 'user-viewer-a', email: 'va@example.com' };
const DUAL = { id: 'user-dual', email: 'dual@example.com' };
const OUTSIDER = { id: 'user-outsider', email: 'out@example.com' };

let savedFlag: string | undefined;
function setFlag(on: boolean): void {
  if (on) process.env['WORKSPACE_RUNTIME_ENABLED'] = 'true';
  else delete process.env['WORKSPACE_RUNTIME_ENABLED'];
}

function seedAll(): void {
  fake.replaceRows('workspace_memberships', [
    { workspace_id: WS_A, user_id: OWNER_A.id, role: 'owner' },
    { workspace_id: WS_A, user_id: MEMBER_A.id, role: 'member' },
    { workspace_id: WS_A, user_id: VIEWER_A.id, role: 'viewer' },
    { workspace_id: WS_A, user_id: DUAL.id, role: 'member' },
    { workspace_id: WS_B, user_id: DUAL.id, role: 'member' },
  ]);
  fake.replaceRows('instagram_accounts', [
    { id: ACCT_A, user_id: OWNER_A.id, workspace_id: WS_A, username: 'acct-a', is_active: true },
    { id: ACCT_B, user_id: 'user-owner-b', workspace_id: WS_B, username: 'acct-b', is_active: true },
  ]);
  fake.replaceRows('automations', [
    { id: 'auto-a1', user_id: OWNER_A.id, workspace_id: WS_A, instagram_account_id: ACCT_A, name: 'A one', type: 'comment_dm', is_active: true, flow_graph: null, created_at: '2026-11-05T10:00:00Z' },
    { id: 'auto-a2', user_id: OWNER_A.id, workspace_id: WS_A, instagram_account_id: ACCT_A, name: 'A two', type: 'comment_dm', is_active: true, flow_graph: null, created_at: '2026-11-05T09:00:00Z' },
    { id: 'auto-b1', user_id: 'user-owner-b', workspace_id: WS_B, instagram_account_id: ACCT_B, name: 'B one', type: 'comment_dm', is_active: true, flow_graph: null, created_at: '2026-11-05T11:00:00Z' },
    { id: 'auto-legacy', user_id: OWNER_A.id, workspace_id: null, instagram_account_id: ACCT_A, name: 'Legacy', type: 'comment_dm', is_active: true, flow_graph: null, created_at: '2026-11-04T10:00:00Z' },
  ]);
}

beforeEach(() => {
  savedFlag = process.env['WORKSPACE_RUNTIME_ENABLED'];
  fake.calls.length = 0;
  seedAll();
  vi.mocked(createServiceClient).mockImplementation(() => fake as unknown as SupabaseClient);
  mockAuth.mockReset();
});

afterEach(() => {
  if (savedFlag === undefined) delete process.env['WORKSPACE_RUNTIME_ENABLED'];
  else process.env['WORKSPACE_RUNTIME_ENABLED'] = savedFlag;
});

const byId = (id: string) => ({ params: Promise.resolve({ id }) });

describe('flag OFF — legacy behaviour preserved', () => {
  beforeEach(() => setFlag(false));

  it('GET list is scoped by user_id (workspace_id is ignored)', async () => {
    mockAuth.mockResolvedValue(OWNER_A);
    const res = await GET(new Request('https://app.your-instance.example.com/api/automations'));
    expect(res.status).toBe(200);
    const body = (await res.json()) as { automations: Array<{ id: string }> };
    // Legacy scope = every row with user_id = caller, incl. the
    // NULL-workspace legacy row and excluding B's row.
    expect(body.automations.map((a) => a.id).sort()).toEqual(['auto-a1', 'auto-a2', 'auto-legacy']);
    const select = fake.callsFor('automations', 'select')[0]!;
    expect(select.filters).toContainEqual({ column: 'user_id', op: 'eq', value: OWNER_A.id });
  });

  it('PUT by-id updates the caller-owned automation; foreign id ⇒ 404', async () => {
    mockAuth.mockResolvedValue(OWNER_A);
    const ok = await PUT(
      new Request('https://app.your-instance.example.com/api/automations/auto-a1', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: 'Renamed' }),
      }),
      byId('auto-a1'),
    );
    expect(ok.status).toBe(200);
    expect(fake.rows('automations').find((r) => r['id'] === 'auto-a1')!['name']).toBe('Renamed');

    const foreign = await PUT(
      new Request('https://app.your-instance.example.com/api/automations/auto-b1', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: 'Hijack' }),
      }),
      byId('auto-b1'),
    );
    expect(foreign.status).toBe(404);
    expect(fake.rows('automations').find((r) => r['id'] === 'auto-b1')!['name']).toBe('B one');
  });
});

describe('flag ON — workspace mode', () => {
  beforeEach(() => setFlag(true));

  it('member lists ONLY the selected workspace automations', async () => {
    mockAuth.mockResolvedValue(MEMBER_A);
    const res = await GET(new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`));
    expect(res.status).toBe(200);
    const body = (await res.json()) as { automations: Array<{ id: string }> };
    expect(body.automations.map((a) => a.id).sort()).toEqual(['auto-a1', 'auto-a2']);
  });

  it('header selector wins over the query selector', async () => {
    mockAuth.mockResolvedValue(DUAL);
    const res = await GET(
      new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`, {
        headers: { 'x-workspace-id': WS_B },
      }),
    );
    expect(res.status).toBe(200);
    const body = (await res.json()) as { automations: Array<{ id: string }> };
    expect(body.automations.map((a) => a.id)).toEqual(['auto-b1']);
  });

  it('a two-workspace user sees only the selected workspace in each selection', async () => {
    mockAuth.mockResolvedValue(DUAL);
    const resA = await GET(new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`));
    const bodyA = (await resA.json()) as { automations: Array<{ id: string }> };
    expect(bodyA.automations.map((a) => a.id).sort()).toEqual(['auto-a1', 'auto-a2']);
    const resB = await GET(new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_B}`));
    const bodyB = (await resB.json()) as { automations: Array<{ id: string }> };
    expect(bodyB.automations.map((a) => a.id)).toEqual(['auto-b1']);
  });

  it('non-member is denied with no data; missing selector fails closed', async () => {
    mockAuth.mockResolvedValue(OUTSIDER);
    const denied = await GET(new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`));
    expect(denied.status).toBe(403);
    const deniedBody = (await denied.json()) as { automations?: unknown };
    expect(deniedBody.automations).toBeUndefined();

    mockAuth.mockResolvedValue(MEMBER_A);
    const noSelector = await GET(new Request('https://app.your-instance.example.com/api/automations'));
    expect(noSelector.status).toBe(400);
  });

  it('viewer can read but cannot create', async () => {
    mockAuth.mockResolvedValue(VIEWER_A);
    const list = await GET(new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`));
    expect(list.status).toBe(200);

    const create = await POST(
      new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ instagramAccountId: ACCT_A, name: 'Viewer made', type: 'comment_dm' }),
      }),
    );
    expect(create.status).toBe(403);
    expect(fake.rows('automations').some((r) => r['name'] === 'Viewer made')).toBe(false);
  });

  it('member creates in own workspace; the new row is stamped with the ctx workspace_id', async () => {
    mockAuth.mockResolvedValue(MEMBER_A);
    const res = await POST(
      new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ instagramAccountId: ACCT_A, name: 'Member made', type: 'comment_dm' }),
      }),
    );
    expect(res.status).toBe(201);
    const stored = fake.rows('automations').filter((r) => r['name'] === 'Member made');
    expect(stored).toHaveLength(1);
    expect(stored[0]!['workspace_id']).toBe(WS_A);
    expect(stored[0]!['user_id']).toBe(MEMBER_A.id);
  });

  it('create with a FOREIGN account is rejected and inserts nothing', async () => {
    mockAuth.mockResolvedValue(MEMBER_A);
    const before = fake.rows('automations').length;
    const res = await POST(
      new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ instagramAccountId: ACCT_B, name: 'Cross tenant', type: 'comment_dm' }),
      }),
    );
    expect(res.status).toBe(404);
    expect(fake.rows('automations')).toHaveLength(before);
  });

  it("A's automation addressed under B's context ⇒ PUT 404 + zero mutation; DELETE 404 + row survives", async () => {
    mockAuth.mockResolvedValue(DUAL);
    const put = await PUT(
      new Request(`https://app.your-instance.example.com/api/automations/auto-a1?workspace=${WS_B}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: 'Hijack' }),
      }),
      byId('auto-a1'),
    );
    expect(put.status).toBe(404);
    expect(fake.rows('automations').find((r) => r['id'] === 'auto-a1')!['name']).toBe('A one');

    const del = await DELETE(
      new Request(`https://app.your-instance.example.com/api/automations/auto-a1?workspace=${WS_B}`, { method: 'DELETE' }),
      byId('auto-a1'),
    );
    expect(del.status).toBe(404);
    expect(fake.rows('automations').some((r) => r['id'] === 'auto-a1')).toBe(true);
  });

  it('member updates and deletes in own workspace; viewer write is denied with zero mutation', async () => {
    mockAuth.mockResolvedValue(MEMBER_A);
    const put = await PUT(
      new Request(`https://app.your-instance.example.com/api/automations/auto-a2?workspace=${WS_A}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: 'A two renamed' }),
      }),
      byId('auto-a2'),
    );
    expect(put.status).toBe(200);
    expect(fake.rows('automations').find((r) => r['id'] === 'auto-a2')!['name']).toBe('A two renamed');

    mockAuth.mockResolvedValue(VIEWER_A);
    const viewerPut = await PUT(
      new Request(`https://app.your-instance.example.com/api/automations/auto-a1?workspace=${WS_A}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: 'Viewer hijack' }),
      }),
      byId('auto-a1'),
    );
    expect(viewerPut.status).toBe(403);
    expect(fake.rows('automations').find((r) => r['id'] === 'auto-a1')!['name']).toBe('A one');

    mockAuth.mockResolvedValue(MEMBER_A);
    const del = await DELETE(
      new Request(`https://app.your-instance.example.com/api/automations/auto-a2?workspace=${WS_A}`, { method: 'DELETE' }),
      byId('auto-a2'),
    );
    expect(del.status).toBe(200);
    expect(fake.rows('automations').some((r) => r['id'] === 'auto-a2')).toBe(false);
  });

  it('list with a foreign accountId filter ⇒ 404 (filter cannot widen scope)', async () => {
    mockAuth.mockResolvedValue(MEMBER_A);
    const res = await GET(
      new Request(`https://app.your-instance.example.com/api/automations?workspace=${WS_A}&accountId=${ACCT_B}`),
    );
    expect(res.status).toBe(404);
  });
});

// ── Bug 2 enforcement (owner-approved 2026-11-09) ──────────────────
// Before this fix, plan limits were display-only: no mutation path
// consulted the entitlement service, so a Free workspace could create
// unlimited active automations (public-readiness-audit.md Bug 2).
// The gate (lib/entitlements/guard.ts) engages only with
// ENTITLEMENTS_ENFORCED=true; flag off ⇒ behaviour is unchanged.
//
// UPDATE (owner directive, 2026-11-10): the activeAutomations
// dimension is UNLIMITED on every plan (catalogue limit = null), so
// the gate — still wired on create/activate — never blocks on count
// any more. The two 2026-11-09 blocking tests below were rewritten
// to pin the new behaviour; other dimensions (IG accounts, seats,
// workspaces) keep their caps and their blocking tests elsewhere.
describe('Bug 2 enforcement — automations (2026-11-09)', () => {
  let savedEnforced: string | undefined;
  beforeEach(() => {
    savedEnforced = process.env['ENTITLEMENTS_ENFORCED'];
    process.env['ENTITLEMENTS_ENFORCED'] = 'true';
    // seedAll() does not manage `subscriptions` (the fake is a module
    // singleton) — start every enforcement test from "no subscription
    // row" (Free) unless the test seeds one itself.
    fake.replaceRows('subscriptions', []);
  });
  afterEach(() => {
    if (savedEnforced === undefined) delete process.env['ENTITLEMENTS_ENFORCED'];
    else process.env['ENTITLEMENTS_ENFORCED'] = savedEnforced;
  });

  const postAuto = (name: string, extra: Record<string, unknown> = {}, ws = true) =>
    POST(
      new Request(`https://app.your-instance.example.com/api/automations${ws ? `?workspace=${WS_A}` : ''}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ instagramAccountId: ACCT_A, name, type: 'comment_dm', ...extra }),
      }),
    );

  describe('workspace mode', () => {
    beforeEach(() => setFlag(true));

    it('Free workspace: creating active automations is never blocked on count (unlimited, owner 2026-11-10)', async () => {
      mockAuth.mockResolvedValue(MEMBER_A);
      // WS_A already holds 2 active automations (auto-a1, auto-a2).
      // Before 2026-11-10 the 4th active create was blocked at the
      // Free limit of 3; automations are unlimited now, so every
      // create passes with ENTITLEMENTS_ENFORCED=true.
      expect((await postAuto('Third active')).status).toBe(201);
      expect((await postAuto('Fourth active')).status).toBe(201);
      expect((await postAuto('Fifth active')).status).toBe(201);
      expect(fake.rows('automations').some((r) => r['name'] === 'Fourth active')).toBe(true);
      // An INACTIVE create was never gated and still is not.
      const inactive = await postAuto('Draft one', { isActive: false });
      expect(inactive.status).toBe(201);
    });

    it('Free workspace: activating an automation beyond the old limit succeeds (unlimited, owner 2026-11-10); editing an active one still works', async () => {
      fake.replaceRows('automations', [
        ...fake.rows('automations'),
        { id: 'auto-a3-off', user_id: OWNER_A.id, workspace_id: WS_A, instagram_account_id: ACCT_A, name: 'A three (off)', type: 'comment_dm', is_active: false, flow_graph: null, created_at: '2026-11-05T08:00:00Z' },
      ]);
      mockAuth.mockResolvedValue(MEMBER_A);
      const third = await postAuto('Third active');
      expect(third.status).toBe(201); // workspace now past the old Free limit of 3 actives

      const activate = await PUT(
        new Request(`https://app.your-instance.example.com/api/automations/auto-a3-off?workspace=${WS_A}`, {
          method: 'PUT',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ is_active: true }),
        }),
        byId('auto-a3-off'),
      );
      expect(activate.status).toBe(200);
      expect(fake.rows('automations').find((r) => r['id'] === 'auto-a3-off')!['is_active']).toBe(true);

      // Editing an already-active automation consumes no new slot.
      const edit = await PUT(
        new Request(`https://app.your-instance.example.com/api/automations/auto-a1?workspace=${WS_A}`, {
          method: 'PUT',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ name: 'A one renamed', is_active: true }),
        }),
        byId('auto-a1'),
      );
      expect(edit.status).toBe(200);
    });

    it('paid plan automations are unlimited too (creator-pro, owner 2026-11-10 — the old 50 cap is gone)', async () => {
      fake.replaceRows('subscriptions', [
        {
          id: 'sub-ws-a', workspace_id: WS_A, plan_id: 'creator-pro', lifecycle_status: 'active',
          provider: 'card', billing_period: 'monthly', amount_minor: 50_000, currency: 'INR',
          current_period_start: '2026-11-01T00:00:00.000Z', current_period_end: '2027-01-01T00:00:00.000Z',
          trial_ends_at: null,
        },
      ]);
      mockAuth.mockResolvedValue(MEMBER_A);
      expect((await postAuto('Paid third')).status).toBe(201);
      expect((await postAuto('Paid fourth')).status).toBe(201);
      expect((await postAuto('Paid fifth')).status).toBe(201);
    });

    it('ENTITLEMENTS_ENFORCED off ⇒ over-limit creates pass exactly as before the fix', async () => {
      delete process.env['ENTITLEMENTS_ENFORCED'];
      mockAuth.mockResolvedValue(MEMBER_A);
      expect((await postAuto('Off third')).status).toBe(201);
      expect((await postAuto('Off fourth')).status).toBe(201);
      expect((await postAuto('Off fifth')).status).toBe(201);
    });
  });

  describe('legacy mode', () => {
    beforeEach(() => setFlag(false));

    // Owner directive, 2026-11-10: automations are unlimited on
    // every plan, so the legacy user-scoped gate — which resolved to
    // the Free plan — no longer blocks at the old limit of 3 either.
    it('Free user past the old user-scoped limit (3 active incl. legacy rows) creates freely (unlimited, owner 2026-11-10)', async () => {
      mockAuth.mockResolvedValue(OWNER_A);
      // OWNER_A owns auto-a1, auto-a2 and auto-legacy — all active.
      const fourth = await postAuto('Legacy fourth', {}, false);
      expect(fourth.status).toBe(201);
      expect(fake.rows('automations').some((r) => r['name'] === 'Legacy fourth')).toBe(true);
      const inactive = await postAuto('Legacy draft', { isActive: false }, false);
      expect(inactive.status).toBe(201);
    });
  });
});

describe('legacy create stamps the bound account/page workspace_id (2026-11-27 Klout fix)', () => {
  // Regression: POST /api/automations with the workspace flag OFF used
  // to insert workspace_id NULL for every new automation, because the
  // insert never stamped it. The DM engines resolve the workspace from
  // the account/page binding and the dm_sent_log claim FK
  // (fk_dm_sent_log_workspace_automation) requires the
  // (workspace_id, automation_id) pair to exist in automations — so
  // every DM job for such an automation failed at the claim step
  // ("Failed to claim comment for private reply", Postgres 23503).
  // Proven live 2026-11-27: "Klout AI studio" (FB, created 14:41 UTC)
  // had workspace_id NULL while the 9 older FB automations all carry
  // 18867ab0-4b61-407a-83fb-d8c3c6232ef9; all 10 of its jobs failed.
  beforeEach(() => {
    setFlag(false);
    // seedAll() (outer beforeEach) covers instagram_accounts ACCT_A
    // (WS_A) / ACCT_B (WS_B); add an unbound IG account and the FB
    // pages (one bound, one unbound) for the create cases below.
    fake.seed('instagram_accounts', [
      { id: ACCT_NULL, user_id: OWNER_A.id, workspace_id: null, username: 'acct-null', is_active: true },
    ]);
    fake.replaceRows('facebook_pages', [
      { id: PAGE_A, user_id: OWNER_A.id, workspace_id: WS_A, name: 'Page A', is_active: true },
      { id: PAGE_NULL, user_id: OWNER_A.id, workspace_id: null, name: 'Page Null', is_active: true },
    ]);
  });

  const postIg = (name: string, accountId: string) =>
    POST(
      new Request('https://app.your-instance.example.com/api/automations', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ instagramAccountId: accountId, name, type: 'comment_dm' }),
      }),
    );
  const postFb = (name: string, pageId: string) =>
    POST(
      new Request('https://app.your-instance.example.com/api/automations', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ facebookPageId: pageId, name, type: 'fb_comment_dm' }),
      }),
    );
  const stored = (name: string) => fake.rows('automations').find((r) => r['name'] === name);

  it('IG create stamps the bound account workspace_id', async () => {
    mockAuth.mockResolvedValue(OWNER_A);
    const res = await postIg('IG bound', ACCT_A);
    expect(res.status).toBe(201);
    expect(stored('IG bound')!['workspace_id']).toBe(WS_A);
  });

  it('FB create stamps the bound Page workspace_id', async () => {
    mockAuth.mockResolvedValue(OWNER_A);
    const res = await postFb('FB bound', PAGE_A);
    expect(res.status).toBe(201);
    expect(stored('FB bound')!['workspace_id']).toBe(WS_A);
  });

  it('unbound Page creates with workspace_id NULL (legacy behaviour, nothing invented)', async () => {
    mockAuth.mockResolvedValue(OWNER_A);
    const res = await postFb('FB unbound', PAGE_NULL);
    expect(res.status).toBe(201);
    expect(stored('FB unbound')!['workspace_id']).toBeNull();
  });

  it('unbound IG account creates with workspace_id NULL', async () => {
    mockAuth.mockResolvedValue(OWNER_A);
    const res = await postIg('IG unbound', ACCT_NULL);
    expect(res.status).toBe(201);
    expect(stored('IG unbound')!['workspace_id']).toBeNull();
  });
});
