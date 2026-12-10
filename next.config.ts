import type { NextConfig } from 'next';
import path from 'node:path';

// Baseline security headers, applied site-wide via headers().
// Deliberately no full enforcing CSP: only frame-ancestors 'none'.
const securityHeaders = [
  { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' },
  { key: 'X-Content-Type-Options', value: 'nosniff' },
  { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
  { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=()' },
  { key: 'X-Frame-Options', value: 'DENY' },
  { key: 'Content-Security-Policy', value: "frame-ancestors 'none'" },
];

const nextConfig: NextConfig = {
  poweredByHeader: false,
  // Instagram CDN thumbnails and Supabase Storage images are rendered with
  // plain <img> tags throughout the app, so the image optimizer is unused.
  // Keeping it disabled makes the build identical on Vercel and Cloudflare.
  images: { unoptimized: true },
  webpack(config, { webpack }) {
    // Ignore native .node binaries if a dependency ships them.
    config.plugins.push(new webpack.IgnorePlugin({ resourceRegExp: /\.node$/ }));
    // motion-dom reduced-motion fix: the loader rewrites the valueless
    // "(prefers-reduced-motion)" query motion-dom 12.43.0 reads (true in
    // every Chrome session, freezing animations) to the standard valued
    // query. Real reduced-motion preferences are still honoured.
    config.module.rules.push({
      test: /motion-dom[/\\]dist[/\\](es[/\\]render[/\\]utils[/\\]reduced-motion[/\\]index\.mjs|cjs[/\\]index\.js)$/,
      use: [
        {
          loader: path.resolve(
            process.cwd(),
            'scripts/webpack/motion-dom-reduced-motion-loader.cjs',
          ),
        },
      ],
    });
    return config;
  },
  // P0 readiness (2026-11-30): /privacy was a 404 while the policy
  // lives at /privacy-policy — redirect it permanently.
  async redirects() {
    return [{ source: "/privacy", destination: "/privacy-policy", permanent: true }];
  },
  async headers() {
    return [{ source: '/:path*', headers: securityHeaders }];
  },
};

export default nextConfig;
