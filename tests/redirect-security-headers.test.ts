/**
 * Security headers on middleware redirect responses.
 *
 * Next.js `headers()` (next.config.ts) applies to page and route
 * responses but NOT to redirects returned by middleware — a bare
 * NextResponse.redirect() goes out with no HSTS/CSP/nosniff/DENY.
 * The 307s from protected routes to /login carried no security
 * headers while the /login target
 * had the full set.
 *
 * Pins:
 *  - the lib header set is exactly the six next.config.ts values;
 *  - applySecurityHeaders() stamps all six onto a response;
 *  - next.config.ts still declares the same six values (parity —
 *    the two declarations must not drift apart);
 *  - middleware.ts routes every redirect through
 *    redirectWithSecurityHeaders() — exactly one bare
 *    NextResponse.redirect() remains, inside that helper.
 */
import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { SECURITY_HEADERS, applySecurityHeaders } from '@/lib/securityHeaders';

const EXPECTED: ReadonlyArray<{ key: string; value: string }> = [
  { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' },
  { key: 'X-Content-Type-Options', value: 'nosniff' },
  { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
  { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=()' },
  { key: 'X-Frame-Options', value: 'DENY' },
  { key: 'Content-Security-Policy', value: "frame-ancestors 'none'" },
];

describe('redirect security headers', () => {
  it('declares exactly the six next.config.ts header values', () => {
    expect([...SECURITY_HEADERS]).toEqual(EXPECTED);
  });

  it('stamps all six headers onto a response', () => {
    const response = { headers: new Headers() };
    applySecurityHeaders(response);
    for (const { key, value } of EXPECTED) {
      expect(response.headers.get(key)).toBe(value);
    }
    expect(response.headers.get('Strict-Transport-Security')).toBe(
      'max-age=63072000; includeSubDomains',
    );
  });

  it('next.config.ts still declares the same six values (no drift)', () => {
    const config = readFileSync(join(process.cwd(), 'next.config.ts'), 'utf8');
    for (const { key, value } of EXPECTED) {
      expect(config).toContain(key);
      expect(config).toContain(value);
    }
  });

  it('middleware routes every redirect through the header-stamping helper', () => {
    const middleware = readFileSync(join(process.cwd(), 'src/middleware.ts'), 'utf8');
    // Exactly one bare NextResponse.redirect() in CODE — inside the
    // helper. (The doc comments mention the name too, so only
    // statement-position calls are counted.)
    expect(
      middleware.match(/^\s*(?:const response = |return )NextResponse\.redirect\(/gm)
        ?.length,
    ).toBe(1);
    // Two redirect sites use the helper: protected-route → /login
    // and /login → /dashboard.
    expect(middleware.match(/return redirectWithSecurityHeaders\(/g)?.length).toBe(2);
  });
});
