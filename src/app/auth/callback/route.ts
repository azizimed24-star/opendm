/**
 * /auth/callback — Supabase auth code exchange (email confirmation
 * links, OAuth providers). Sets session cookies and forwards to the
 * dashboard. Anonymous identities are signed straight back out.
 */

import { NextResponse, type NextRequest } from 'next/server';
import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: NextRequest): Promise<NextResponse> {
  const { searchParams } = new URL(request.url);
  const code = searchParams.get('code');
  const error = searchParams.get('error');

  if (error) {
    return NextResponse.redirect(new URL(`/login?auth_error=${encodeURIComponent(error)}`, request.url));
  }
  if (!code) {
    return NextResponse.redirect(new URL('/', request.url));
  }

  const cookieStore = await cookies();
  const supabase = createServerClient(
    process.env['NEXT_PUBLIC_SUPABASE_URL']!,
    process.env['NEXT_PUBLIC_SUPABASE_ANON_KEY']!,
    {
      cookies: {
        getAll: () => cookieStore.getAll(),
        setAll: (cookiesToSet) => {
          cookiesToSet.forEach(({ name, value, options }) => cookieStore.set(name, value, options));
        },
      },
    }
  );

  const { data: exchangeData, error: exchangeError } = await supabase.auth.exchangeCodeForSession(code);
  if (exchangeError) {
    return NextResponse.redirect(new URL(`/login?auth_error=${encodeURIComponent(exchangeError.message)}`, request.url));
  }

  const exchangedUser = exchangeData.user ?? exchangeData.session?.user ?? null;
  if (!exchangedUser || exchangedUser.is_anonymous) {
    await supabase.auth.signOut();
    return NextResponse.redirect(
      new URL(`/login?auth_error=${encodeURIComponent('This account is not provisioned for this instance.')}`, request.url)
    );
  }

  return NextResponse.redirect(new URL('/dashboard', request.url));
}
