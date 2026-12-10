/**
 * Area 4 — OAuth account ownership (src/app/api/instagram/callback/route.ts).
 * The REAL route handler is invoked with mocked dependencies: Meta settings,
 * the Instagram OAuth/API modules (no network), the debug logger, env, and
 * the service client (backed by the in-memory fake). Token encryption is the
 * REAL AES-256-GCM code with a test key.
 *
 * Regression target (Phase C Fix 1): a connect for an IG account already
 * owned by a DIFFERENT user must be rejected with zero writes.
 */

import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { FakeSupabase } from './helpers/fakeSupabase';
import { decrypt } from '@/lib/crypto';

const fake = new FakeSupabase();
const TOKEN_KEY = 'ab'.repeat(32); // 64 hex chars = 32-byte test key
const CALLER_ID = 'caller-user-id';
const IG_ID = 'IG-100';

// Mutable settings override for the fail-closed tests below (vitest mock
// factories may only reference top-level variables prefixed with `mock`).
let mockSettingsOverride: Record<string, unknown> | null = null;

vi.mock('@/lib/settings', () => ({
  getMetaSettings: async () =>
    mockSettingsOverride ?? {
      metaAppId: '1234567890123456',
      instagramAppId: '1111111111111111',
      metaAppSecret: 'app-secret',
      metaFbAppSecret: null,
      webhookVerifyToken: 'token',
      setupCompleted: true,
    },
}));
vi.mock('@/lib/supabase/service', () => ({ createServiceClient: vi.fn() }));
vi.mock('@/lib/instagram/oauth', () => ({
  verifyOAuthState: vi.fn(),
  exchangeCodeForToken: async () => ({ access_token: 'short-lived-token' }),
  exchangeForLongLivedToken: async () => ({ access_token: 'long-lived-token', expires_in: 5184000 }),
  getInstagramProfile: async () => ({
    user_id: 'IG-100',
    username: 'creator',
    name: 'Creator',
    profile_picture_url: null,
  }),
}));
vi.mock('@/lib/instagram/api', () => ({ subscribeToWebhookFields: vi.fn(async () => {}) }));
vi.mock('@/lib/debugLog', () => ({ debugLog: vi.fn() }));
vi.mock('@/lib/env', () => ({
  getAppUrl: () => 'https://app.your-instance.example.com',
  getEnv: () => ({ TOKEN_ENCRYPTION_KEY: 'ab'.repeat(32) }),
}));

import { GET } from '@/app/api/instagram/callback/route';
import { verifyOAuthState } from '@/lib/instagram/oauth';
import { subscribeToWebhookFields } from '@/lib/instagram/api';
import { createServiceClient } from '@/lib/supabase/service';
import type { SupabaseClient } from '@supabase/supabase-js';

const mockVerifyState = vi.mocked(verifyOAuthState);
const mockSubscribe = vi.mocked(subscribeToWebhookFields);

function callbackRequest(): Request {
  return new Request('https://app.your-instance.example.com/api/instagram/callback?code=auth-code&state=state-jwt');
}

function location(res: Response): string {
  return res.headers.get('location') ?? '';
}

beforeEach(() => {
  fake.calls.length = 0;
  fake.replaceRows('instagram_accounts', []);
  fake.replaceRows('profiles', []);
  vi.mocked(createServiceClient).mockImplementation(() => fake as unknown as SupabaseClient);
  mockVerifyState.mockReset();
  mockVerifyState.mockResolvedValue({ userId: CALLER_ID });
  mockSubscribe.mockClear();
  mockSettingsOverride = null;
});

describe('GET /api/instagram/callback — separate Instagram app ID (2026-11-24)', () => {
  it('missing Instagram app ID fails closed with setup_required before any token exchange', async () => {
    mockSettingsOverride = {
      metaAppId: '1234567890123456',
      instagramAppId: null,
      metaAppSecret: 'app-secret',
      metaFbAppSecret: null,
      webhookVerifyToken: 'token',
      setupCompleted: true,
    };
    const res = await GET(callbackRequest());
    expect(res.status).toBe(302);
    expect(location(res)).toContain('instagram_error=setup_required');
    // Nothing was written: the guard runs before the exchange.
    expect(fake.rows('instagram_accounts')).toHaveLength(0);
  });
});

describe('GET /api/instagram/callback ownership guard', () => {
  it('REJECTS a foreign-owned account: redirect error + zero writes of any kind', async () => {
    fake.seed('instagram_accounts', [
      { id: 'row-foreign', user_id: 'someone-else', instagram_user_id: IG_ID, username: 'creator' },
    ]);
    const res = await GET(callbackRequest());
    expect(res.status).toBe(302);
    expect(location(res)).toContain('instagram_error=account_already_connected');

    // No takeover: no insert, no update, not even the profiles backfill.
    expect(fake.callsFor('instagram_accounts', 'insert')).toHaveLength(0);
    expect(fake.callsFor('instagram_accounts', 'update')).toHaveLength(0);
    expect(fake.callsFor('profiles')).toHaveLength(0);
    expect(mockSubscribe).not.toHaveBeenCalled();

    // The original row is untouched and still belongs to its owner.
    const row = fake.rows('instagram_accounts')[0]!;
    expect(row['user_id']).toBe('someone-else');
  });

  it('same-owner reconnect: updates tokens in place, addressed by row id', async () => {
    fake.seed('instagram_accounts', [
      {
        id: 'row-own',
        user_id: CALLER_ID,
        instagram_user_id: IG_ID,
        username: 'old-name',
        access_token_encrypted: 'old-token-value',
      },
    ]);
    const res = await GET(callbackRequest());
    expect(location(res)).toContain('instagram_connected=true');

    expect(fake.callsFor('instagram_accounts', 'insert')).toHaveLength(0);
    const updates = fake.callsFor('instagram_accounts', 'update');
    expect(updates).toHaveLength(1);
    expect(updates[0]!.filters).toContainEqual({ column: 'id', op: 'eq', value: 'row-own' });

    const row = fake.rows('instagram_accounts')[0]!;
    expect(row['user_id']).toBe(CALLER_ID);
    // The stored token is the NEW long-lived token, AES-256-GCM encrypted.
    expect(decrypt(row['access_token_encrypted'] as string, TOKEN_KEY)).toBe('long-lived-token');
    expect(mockSubscribe).toHaveBeenCalledWith(IG_ID, 'long-lived-token');
  });

  it('first-time connect: inserts a new row owned by the caller', async () => {
    const res = await GET(callbackRequest());
    expect(location(res)).toContain('instagram_connected=true');
    expect(fake.callsFor('instagram_accounts', 'insert')).toHaveLength(1);
    const row = fake.rows('instagram_accounts')[0]!;
    expect(row['user_id']).toBe(CALLER_ID);
    expect(row['instagram_user_id']).toBe(IG_ID);
    expect(decrypt(row['access_token_encrypted'] as string, TOKEN_KEY)).toBe('long-lived-token');
  });

  it('insert race lost to a FOREIGN winner (23505): rejected, winner untouched, no blind upsert', async () => {
    fake.failNextInsert(
      'instagram_accounts',
      { message: 'duplicate key value violates unique constraint', code: '23505' },
      { id: 'row-winner', user_id: 'someone-else', instagram_user_id: IG_ID, username: 'creator' }
    );
    const res = await GET(callbackRequest());
    expect(location(res)).toContain('instagram_error=account_already_connected');
    expect(fake.callsFor('instagram_accounts', 'update')).toHaveLength(0);
    expect(fake.rows('instagram_accounts')[0]!['user_id']).toBe('someone-else');
  });

  it('insert race lost to the SAME caller (23505): falls back to the id-addressed update', async () => {
    fake.failNextInsert(
      'instagram_accounts',
      { message: 'duplicate key value violates unique constraint', code: '23505' },
      { id: 'row-winner', user_id: CALLER_ID, instagram_user_id: IG_ID, username: 'creator' }
    );
    const res = await GET(callbackRequest());
    expect(location(res)).toContain('instagram_connected=true');
    const updates = fake.callsFor('instagram_accounts', 'update');
    expect(updates).toHaveLength(1);
    expect(updates[0]!.filters).toContainEqual({ column: 'id', op: 'eq', value: 'row-winner' });
  });
});

// ── Bug 2 enforcement: plan Instagram-account limit (2026-11-09) ───
// Before this fix, connecting accounts never consulted the
// entitlement service, so Free users (limit: 1 account) could bind
// unlimited accounts (public-readiness-audit.md Bug 2). The gate sits
// in the callback — the one server point where a NEW account row is
// created — and only with ENTITLEMENTS_ENFORCED=true. Reconnects of
// an existing row are never gated (no new slot is consumed).
describe('GET /api/instagram/callback — webhook-subscribe degradation (2026-11-09, item K)', () => {
  it('a subscribeToWebhookFields failure AFTER the account write still completes the connect', async () => {
    mockSubscribe.mockRejectedValueOnce(new Error('meta subscribe exploded: token detail'));
    const res = await GET(callbackRequest());
    expect(res.status).toBe(302);
    const loc = location(res);
    expect(loc).toContain('instagram_connected=true');
    expect(loc).not.toContain('server_error');
    // The internal error message must never ride the redirect URL.
    expect(loc).not.toContain('debug=');
    expect(loc).not.toContain('meta subscribe exploded');
    // The account row WAS written before the subscribe attempt.
    expect(fake.rows('instagram_accounts')).toHaveLength(1);
  });

  it('no redirect from this route ever carries a debug= parameter', async () => {
    const res = await GET(callbackRequest());
    expect(location(res)).not.toContain('debug=');
  });
});
