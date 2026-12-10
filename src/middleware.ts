/**
 * Next.js middleware.
 *  1. Refreshes the Supabase session cookie (required by @supabase/ssr).
 *  2. Protects app routes; redirects unauthenticated users to /login.
 *     Anonymous identities are treated as unauthenticated.
 *  3. Stamps the verified user's email onto forwarded request headers
 *     (display-only, see src/lib/verifiedUserEmailHeader.ts); deleted
 *     when unverified so a client-sent spoof cannot survive.
 *  4. Session-expired signal: a protected-route redirect with a
 *     session cookie present carries ?session=expired.
 *  5. Security headers on every redirect this middleware returns.
 *
 * /api/* is excluded: webhook/cron endpoints must never be touched by
 * session logic, and app API routes authenticate themselves.
 */

import { NextResponse, type NextRequest } from 'next/server';
import { createServerClient } from '@supabase/ssr';
import { applySecurityHeaders } from '@/lib/securityHeaders';
import { VERIFIED_USER_EMAIL_HEADER } from '@/lib/verifiedUserEmailHeader';

const SUPABASE_URL = process.env['NEXT_PUBLIC_SUPABASE_URL']!;
const SUPABASE_ANON_KEY = process.env['NEXT_PUBLIC_SUPABASE_ANON_KEY']!;

/**
 * A Supabase session cookie is present on the request. @supabase/ssr
 * names its session cookies `sb-<project-ref>-auth-token` (split
 * into numbered parts, `.0`/`.1`, when the session is large) and
 * this app sets no cookieOptions.name override, so the default
 * naming applies. Matching on the `auth-token` infix covers the
 * base name and its chunks; no other cookie in this app contains
 * it. Used only to tell an expired session apart from a visitor
 * who was never signed in — never an authorization input.
 */
function hasSupabaseSessionCookie(request: NextRequest): boolean {
  return request.cookies.getAll().some((cookie) => cookie.name.includes('auth-token'));
}

/**
 * Redirect with the site-wide security headers stamped on it.
 * Next.js `headers()` (next.config.ts) applies to page and route
 * responses but NOT to middleware redirect responses — a bare
 * NextResponse.redirect() goes out with no HSTS/CSP/nosniff/DENY
 * at all (redirects from protected routes to /login carried no
 * headers while the /login target had the full set).
 * Every redirect this middleware returns goes
 * through here, never a bare NextResponse.redirect().
 */
function redirectWithSecurityHeaders(url: URL, status?: number): NextResponse {
  const response = NextResponse.redirect(url, status);
  applySecurityHeaders(response);
  return response;
}

export async function middleware(request: NextRequest) {
  let supabaseResponse = NextResponse.next({ request });

  const supabase = createServerClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
    // Secure + SameSite=Lax session cookie. HttpOnly is deliberately
    // not set: the browser Supabase client reads the session from
    // document.cookie; the server re-verifies the JWT every request.
    cookieOptions: { secure: true, sameSite: 'lax', path: '/' },
    cookies: {
      getAll() {
        return request.cookies.getAll();
      },
      setAll(cookiesToSet) {
        cookiesToSet.forEach(({ name, value }) => request.cookies.set(name, value));
        supabaseResponse = NextResponse.next({ request });
        cookiesToSet.forEach(({ name, value, options }) => supabaseResponse.cookies.set(name, value, options));
      },
    },
  });

  // getUser() also refreshes the session token when needed - call it before
  // any redirect decisions.
  const {
    data: { user: verifiedUser },
  } = await supabase.auth.getUser();

  const user = verifiedUser && !verifiedUser.is_anonymous ? verifiedUser : null;

  const pathname = request.nextUrl.pathname;

  const isProtectedRoute =
    pathname.startsWith('/dashboard') ||
    pathname.startsWith('/automations') ||
    pathname.startsWith('/settings') ||
    pathname.startsWith('/setup');

  if (isProtectedRoute && !user) {
    const redirectUrl = request.nextUrl.clone();
    redirectUrl.pathname = '/login';
    // Session-expired signal (see header note 5): a session cookie
    // is present but getUser() could not verify it, so the session
    // expired or was revoked. No cookie at all means simply
    // signed-out. A verified-but-disallowed identity
    // (verifiedUser non-null) is not an expiry either — the session
    // itself is valid, the identity is refused.
    if (!verifiedUser && hasSupabaseSessionCookie(request)) {
      redirectUrl.searchParams.set('session', 'expired');
    }
    return redirectWithSecurityHeaders(redirectUrl);
  }

  if (pathname === '/login' && user) {
    const redirectUrl = request.nextUrl.clone();
    redirectUrl.pathname = '/dashboard';
    return redirectWithSecurityHeaders(redirectUrl);
  }

  // Verified-user email header (see header note 4): the (main)
  // layout reads this instead of running its own getUser() — one
  // fewer Auth round-trip per page load. Set only for the user
  // verified above; DELETED when unverified so a client-sent spoof
  // can never survive into a page render. The final response is
  // rebuilt from the request headers, and every cookie the session
  // refresh set on the original passthrough response is
  // carried over.
  const requestHeaders = new Headers(request.headers);
  if (user?.email) {
    requestHeaders.set(VERIFIED_USER_EMAIL_HEADER, user.email);
  } else {
    requestHeaders.delete(VERIFIED_USER_EMAIL_HEADER);
  }
  const finalResponse = NextResponse.next({ request: { headers: requestHeaders } });
  supabaseResponse.cookies.getAll().forEach((cookie) => {
    finalResponse.cookies.set(cookie);
  });

  return finalResponse;
}

export const config = {
  matcher: [
    /*
     * Everything EXCEPT /api/* (webhook + cron + authenticated app
     * APIs + Meta OAuth callbacks) and static assets.
     */
    '/((?!api/|_next/static|_next/image|favicon.ico|icon.svg|logo.svg).*)',
  ],
};
