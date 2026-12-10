import { describe, it, expect, afterEach, vi } from 'vitest';
import { isMockMeta, mockMetaResponse } from '@/lib/meta/mock';
import { sendInstagramDm } from '@/lib/instagram/api';

describe('mock Meta mode', () => {
  afterEach(() => {
    delete process.env['MOCK_META'];
    vi.unstubAllEnvs();
  });

  it('is off unless MOCK_META=1', () => {
    expect(isMockMeta()).toBe(false);
    process.env['MOCK_META'] = '1';
    expect(isMockMeta()).toBe(true);
  });

  it('is ignored in production unless explicitly allowed', () => {
    process.env['MOCK_META'] = '1';
    vi.stubEnv('NODE_ENV', 'production');
    delete process.env['MOCK_META_ALLOW_PROD'];
    try {
      expect(isMockMeta()).toBe(false);
      process.env['MOCK_META_ALLOW_PROD'] = '1';
      expect(isMockMeta()).toBe(true);
    } finally {
      delete process.env['MOCK_META_ALLOW_PROD'];
    }
  });

  it('returns a synthetic send success without network', async () => {
    const res = mockMetaResponse(
      'https://graph.instagram.com/v23.0/123/messages?access_token=secret-token',
      { method: 'POST', body: JSON.stringify({ message: { text: 'hi' } }) },
      'test'
    );
    expect(res.ok).toBe(true);
    const data = await res.json();
    expect(data.message_id).toMatch(/^mock-/);
  });

  it('sendInstagramDm short-circuits in mock mode', async () => {
    process.env['MOCK_META'] = '1';
    const messageId = await sendInstagramDm('123', { id: '456' }, 'hello', 'fake-token');
    expect(messageId).toMatch(/^mock-/);
  });
});
