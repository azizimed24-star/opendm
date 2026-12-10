/**
 * Facebook create defaults keywords to Any-comment (2026-11-29).
 *
 * Recurring bug: every new Facebook comment-DM automation was born
 * with keywords NULL and never fired — 3098ac55 (created 2026-11-29),
 * edf67b3a (2026-11-28) and c430ead5 (2026-11-20) all sat at 0 DMs
 * with 0 jobs until a manual `UPDATE keywords = ARRAY['*ANY*']`.
 * Root cause: the editor sends `keywords: null` when a new funnel is
 * saved without picking keywords or the "any comment" toggle, and the
 * create API stored the NULL verbatim. NULL/empty keywords never
 * match (see keywordMatch.ts — null/empty never enables wildcard
 * mode), so no comment could ever enqueue a job.
 *
 * Fix: the create paths (legacy POST + workspace-mode POST + the
 * duplicate insert) resolve keywords through resolveCreateKeywords —
 * an fb_comment_dm with null/empty/missing keywords stores the
 * explicit '*ANY*' token instead. IG behaviour is unchanged (their
 * creates always carry keywords), and fb_dm_reply is untouched
 * (keywords do not gate DM replies).
 *
 * Pins:
 *  - helper: fb_comment_dm + null/undefined/[]/blank-only → ['*ANY*'];
 *    explicit keywords kept; IG comment_dm + null → null (verbatim);
 *    fb_dm_reply + null → null.
 *  - API (legacy POST, flag OFF): FB create with no keywords stores
 *    ['*ANY*']; with [] stores ['*ANY*']; with ['LINK'] keeps
 *    ['LINK']; IG create with no keywords still stores null.
 *  - duplicate: duplicating a dormant NULL-keywords fb_comment_dm
 *    stores ['*ANY*'] on the copy instead of minting a second dormant
 *    automation; an IG duplicate keeps null.
 *  - the defaulted row is a real wildcard: isExplicitWildcardAutomation
 *    recognises ['*ANY*'], so the FB engine's any-comment branch
 *    fires for it (the match itself is pinned in keyword-match.test.ts).
 */
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { FakeSupabase } from './helpers/fakeSupabase';

const fake = new FakeSupabase();

vi.mock('@/lib/auth', () => ({
  getAuthenticatedUser: vi.fn(),
  unauthorized: () => Response.json({ error: 'Unauthorized' }, { status: 401 }),
}));
vi.mock('@/lib/supabase/service', () => ({ createServiceClient: vi.fn() }));

import { POST } from '@/app/api/automations/route';
import { getAuthenticatedUser } from '@/lib/auth';
import { createServiceClient } from '@/lib/supabase/service';
import {
  isExplicitWildcardAutomation,
  resolveCreateKeywords,
} from '@/lib/automation/keywordMatch';
import { buildDuplicateInsertRow } from '@/lib/automation/duplicate';
import type { CreateAutomationInput } from '@/lib/api/schemas';
import type { SupabaseClient } from '@supabase/supabase-js';

const mockAuth = vi.mocked(getAuthenticatedUser);

const OWNER = { id: 'user-owner', email: 'owner@example.com' };
const WS_A = '11111111-1111-4111-8111-111111111111';
const ACCT_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const PAGE_A = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';

let savedFlag: string | undefined;
function setFlag(on: boolean): void {
  if (on) process.env['WORKSPACE_RUNTIME_ENABLED'] = 'true';
  else delete process.env['WORKSPACE_RUNTIME_ENABLED'];
}

beforeEach(() => {
  savedFlag = process.env['WORKSPACE_RUNTIME_ENABLED'];
  setFlag(false);
  fake.calls.length = 0;
  fake.replaceRows('instagram_accounts', [
    { id: ACCT_A, user_id: OWNER.id, workspace_id: WS_A, username: 'acct-a', is_active: true },
  ]);
  fake.replaceRows('facebook_pages', [
    { id: PAGE_A, user_id: OWNER.id, workspace_id: WS_A, name: 'Tech Hacks AI', is_active: true },
  ]);
  fake.replaceRows('automations', []);
  vi.mocked(createServiceClient).mockImplementation(() => fake as unknown as SupabaseClient);
  mockAuth.mockReset();
  mockAuth.mockResolvedValue(OWNER);
});

afterEach(() => {
  if (savedFlag === undefined) delete process.env['WORKSPACE_RUNTIME_ENABLED'];
  else process.env['WORKSPACE_RUNTIME_ENABLED'] = savedFlag;
});

const postFb = (name: string, extra: Record<string, unknown> = {}) =>
  POST(
    new Request('https://app.your-instance.example.com/api/automations', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ facebookPageId: PAGE_A, name, type: 'fb_comment_dm', ...extra }),
    }),
  );

const postIg = (name: string, extra: Record<string, unknown> = {}) =>
  POST(
    new Request('https://app.your-instance.example.com/api/automations', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ instagramAccountId: ACCT_A, name, type: 'comment_dm', ...extra }),
    }),
  );

const stored = (name: string) => fake.rows('automations').find((r) => r['name'] === name);

describe('resolveCreateKeywords', () => {
  it('fb_comment_dm with null / undefined / [] / blank-only keywords → ["*ANY*"]', () => {
    expect(resolveCreateKeywords('fb_comment_dm', null)).toEqual(['*ANY*']);
    expect(resolveCreateKeywords('fb_comment_dm', undefined)).toEqual(['*ANY*']);
    expect(resolveCreateKeywords('fb_comment_dm', [])).toEqual(['*ANY*']);
    expect(resolveCreateKeywords('fb_comment_dm', ['  ', ''])).toEqual(['*ANY*']);
  });

  it('fb_comment_dm with explicit keywords keeps them (blanks dropped)', () => {
    expect(resolveCreateKeywords('fb_comment_dm', ['LINK'])).toEqual(['LINK']);
    expect(resolveCreateKeywords('fb_comment_dm', ['*ANY*'])).toEqual(['*ANY*']);
    expect(resolveCreateKeywords('fb_comment_dm', ['LINK', '  '])).toEqual(['LINK']);
  });

  it('non-FB types are untouched: null stays null, [] stays []', () => {
    expect(resolveCreateKeywords('comment_dm', null)).toBeNull();
    expect(resolveCreateKeywords('comment_dm', [])).toEqual([]);
    expect(resolveCreateKeywords('comment_dm', ['LINK'])).toEqual(['LINK']);
    expect(resolveCreateKeywords('reel_dm', null)).toBeNull();
    // fb_dm_reply triggers on incoming DMs — keywords do not gate it.
    expect(resolveCreateKeywords('fb_dm_reply', null)).toBeNull();
  });
});

describe('POST /api/automations — FB create defaults keywords', () => {
  it('FB create with no keywords stores ["*ANY*"] (the 3098ac55/edf67b3a bug)', async () => {
    const res = await postFb('FB no keywords');
    expect(res.status).toBe(201);
    expect(stored('FB no keywords')!['keywords']).toEqual(['*ANY*']);
  });

  it('FB create with an explicit empty keywords array stores ["*ANY*"]', async () => {
    const res = await postFb('FB empty keywords', { keywords: [] });
    expect(res.status).toBe(201);
    expect(stored('FB empty keywords')!['keywords']).toEqual(['*ANY*']);
  });

  it('FB create with explicit keywords keeps them', async () => {
    const res = await postFb('FB with keywords', { keywords: ['LINK', 'Jarvis'] });
    expect(res.status).toBe(201);
    expect(stored('FB with keywords')!['keywords']).toEqual(['LINK', 'Jarvis']);
  });

  it('FB create with ["*ANY*"] keeps it', async () => {
    const res = await postFb('FB any mode', { keywords: ['*ANY*'] });
    expect(res.status).toBe(201);
    expect(stored('FB any mode')!['keywords']).toEqual(['*ANY*']);
  });

  it('IG create with no keywords still stores null (IG behaviour unchanged)', async () => {
    const res = await postIg('IG no keywords');
    expect(res.status).toBe(201);
    expect(stored('IG no keywords')!['keywords']).toBeNull();
  });

  it('the defaulted row is a real wildcard for the FB engine', async () => {
    const res = await postFb('FB wildcard check');
    expect(res.status).toBe(201);
    const keywords = stored('FB wildcard check')!['keywords'] as string[];
    expect(isExplicitWildcardAutomation({ keywords })).toBe(true);
  });
});

describe('duplicate — a dormant NULL-keywords FB funnel does not clone dormant', () => {
  const basePayload = (overrides: Partial<CreateAutomationInput> = {}): CreateAutomationInput =>
    ({
      instagramAccountId: null,
      facebookPageId: PAGE_A,
      name: 'Copy of Facebook comment funnel',
      type: 'fb_comment_dm',
      isActive: false,
      aiReplyLanguage: 'en',
      postId: null,
      postThumbnailUrl: null,
      postCaption: null,
      keywords: null,
      commentReplyOptions: [],
      dmOpeningMessageEnabled: true,
      dmOpeningMessage: '',
      dmOpeningMessageVariations: [],
      dmOpeningMessageButtonTitle: null,
      dmOpeningMessageButtonLink: null,
      askToFollowEnabled: false,
      askToFollowMessage: '',
      askToFollowVisitProfileButton: 'Visit Profile',
      askToFollowConfirmButton: "I'm following ✅",
      dmResponses: [],
      followUpEnabled: false,
      followUpDelayMinutes: 60,
      followUpMessage: '',
      ...overrides,
    }) as CreateAutomationInput;

  it('fb_comment_dm duplicate with null keywords stores ["*ANY*"]', () => {
    const row = buildDuplicateInsertRow(basePayload(), OWNER.id, 'dup-1', null);
    expect(row['keywords']).toEqual(['*ANY*']);
    expect(row['type']).toBe('fb_comment_dm');
  });

  it('fb_comment_dm duplicate with explicit keywords keeps them', () => {
    const row = buildDuplicateInsertRow(basePayload({ keywords: ['LINK'] }), OWNER.id, 'dup-2', null);
    expect(row['keywords']).toEqual(['LINK']);
  });

  it('IG duplicate with null keywords still stores null', () => {
    const row = buildDuplicateInsertRow(
      basePayload({ instagramAccountId: ACCT_A, facebookPageId: null, type: 'comment_dm' }),
      OWNER.id,
      'dup-3',
      null,
    );
    expect(row['keywords']).toBeNull();
  });
});
