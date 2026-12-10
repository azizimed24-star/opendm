/**
 * OpenDM logo - a chat bubble with a lightning bolt.
 *
 * Owner order 2026-11-30: the mark is now an orange-to-pink gradient
 * (orange #F97316 bottom-left → pink #EC4899 top-right), replacing
 * the old solid-orange mark everywhere. The same gradient lives in
 * public/logo.svg and src/app/icon.svg (favicon) — keep all three
 * in sync. Used in the sidebar, login page, loader, and favicon.
 */

import { useId } from 'react';
import { cn } from '@/lib/utils';
import { BRAND_ORANGE, BRAND_PINK } from '@/lib/brand';

export const OPEN_AUTODM_ORANGE = BRAND_ORANGE;
export const OPEN_AUTODM_PINK = BRAND_PINK;

export function LogoMark({ className }: { className?: string }) {
  const gradientId = useId();
  return (
    <svg viewBox="0 0 64 64" className={cn('w-8 h-8', className)} fill="none" aria-label="OpenDM logo">
      <defs>
        <linearGradient id={gradientId} x1="0" y1="1" x2="1" y2="0">
          <stop offset="0%" stopColor="#F97316" />
          <stop offset="100%" stopColor="#EC4899" />
        </linearGradient>
      </defs>
      {/* Chat bubble - orange-to-pink gradient */}
      <path
        d="M32 6C17.6 6 6 16.4 6 29.3c0 7.4 3.8 14 9.8 18.3-.3 3.4-1.5 6.4-3.6 8.9-.5.6 0 1.6.8 1.5 4.9-.6 9-2.4 12.1-4.8 2.2.5 4.6.8 6.9.8 14.4 0 26-10.4 26-23.4S46.4 6 32 6Z"
        fill={`url(#${gradientId})`}
      />
      {/* Lightning bolt */}
      <path
        d="M35.8 15.5 24 32.2c-.4.6 0 1.4.7 1.4h6.4l-2.9 12.6c-.2 1 1.1 1.6 1.7.8L41.9 30c.4-.6 0-1.4-.7-1.4h-6.5l2.8-12.3c.2-1-1.1-1.6-1.7-.8Z"
        fill="white"
      />
    </svg>
  );
}

export function LogoWordmark({ className, compact = false }: { className?: string; compact?: boolean }) {
  return (
    <span className={cn('font-heading font-bold tracking-widest uppercase', className)}>
      {compact ? (
        'AutoDM'
      ) : (
        <>
          open-<span className="text-[#F97316]">autoDM</span>
        </>
      )}
    </span>
  );
}
