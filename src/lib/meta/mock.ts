/**
 * Mock Meta mode for local development (MOCK_META=1).
 *
 * When enabled, Instagram/Facebook Graph API calls made through the
 * messaging clients are logged as "would send" and answered with a
 * synthetic success response instead of hitting Meta. This lets a
 * contributor exercise the full webhook -> queue -> send pipeline
 * (see scripts/simulate.ts) without a Meta app, App Review, or a
 * real account. Never enable in production: DMs would silently not
 * be delivered. As a guard, MOCK_META is ignored when
 * NODE_ENV=production unless MOCK_META_ALLOW_PROD=1 is also set
 * (deliberate staging smoke tests only).
 */

import { createLogger } from '@/lib/logger';

const logger = createLogger('mock-meta');

let warnedProdBlock = false;

export function isMockMeta(): boolean {
  if (process.env['MOCK_META'] !== '1') return false;
  if (
    process.env['NODE_ENV'] === 'production' &&
    process.env['MOCK_META_ALLOW_PROD'] !== '1'
  ) {
    if (!warnedProdBlock) {
      warnedProdBlock = true;
      logger.error(
        {},
        'MOCK_META=1 ignored in production (DMs would not be delivered). ' +
          'Unset MOCK_META, or set MOCK_META_ALLOW_PROD=1 only for a deliberate staging smoke test.'
      );
    }
    return false;
  }
  return true;
}

function sanitizedUrl(input: string): string {
  try {
    const url = new URL(input);
    url.searchParams.delete('access_token');
    return `${url.origin}${url.pathname}`;
  } catch {
    return '(unparseable url)';
  }
}

/**
 * Synthetic Graph API success. Shape covers what the messaging
 * clients read: message_id/recipient_id for sends, id for comment
 * replies, data[] for list reads, success for subscriptions.
 */
export function mockMetaResponse(input: string, init: RequestInit, context: string): Response {
  const body = typeof init.body === 'string' ? init.body.slice(0, 500) : undefined;
  logger.info(
    { context, method: init.method ?? 'GET', url: sanitizedUrl(input), body },
    '[MOCK_META] would call Meta Graph API'
  );
  return Response.json({
    message_id: `mock-${Date.now()}`,
    recipient_id: 'mock-recipient',
    id: `mock-${Date.now()}`,
    success: true,
    data: [],
  });
}
