/**
 * Site-wide security header set.
 *
 * The SAME six values are declared in next.config.ts `headers()` —
 * keep both in sync. Next.js `headers()` applies to page and route
 * responses, but NOT to redirect responses returned by middleware
 * (NextResponse.redirect), so middleware stamps these onto its own
 * redirects via applySecurityHeaders() (the 307s from protected
 * routes to /login carried no headers
 * while the /login target had the full set).
 * tests/redirect-security-headers.test.ts pins the two declarations
 * equal, so a value changed in one place without the other fails.
 */
export const SECURITY_HEADERS: ReadonlyArray<{ key: string; value: string }> = [
  { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' },
  { key: 'X-Content-Type-Options', value: 'nosniff' },
  { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
  { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=()' },
  { key: 'X-Frame-Options', value: 'DENY' },
  { key: 'Content-Security-Policy', value: "frame-ancestors 'none'" },
];

/**
 * Stamp the site-wide security headers onto a response. Takes the
 * minimal `{ headers }` shape (not NextResponse itself) so this
 * stays a dependency-free pure helper: middleware passes its
 * NextResponse, tests pass a plain `{ headers: new Headers() }`.
 */
export function applySecurityHeaders(response: { headers: Headers }): void {
  for (const { key, value } of SECURITY_HEADERS) {
    response.headers.set(key, value);
  }
}
