/**
 * Entitlement types for the self-hosted build.
 *
 * Self-hosting is unlimited (see guard.ts); these types exist so the
 * automation core keeps one stable interface. Plan-limit enforcement
 * lives only in the hosted service.
 */

export type EntitlementDimension =
  | 'instagramAccounts'
  | 'activeAutomations'
  | 'dmsPerMonth'
  | 'teamSeats'
  | 'followUpsPerMonth'
  | 'workspaces';

export interface UsageSnapshot {
  instagramAccounts?: number;
  activeAutomations?: number;
  dmsThisMonth?: number;
  teamSeatsUsed?: number;
  followUpsThisMonth?: number;
  workspacesOwned?: number;
}

export interface EntitlementCheckResult {
  dimension: EntitlementDimension;
  allowed: boolean;
  reason: 'within-limit' | 'at-limit' | 'over-limit';
  limit: number | null;
  used: number;
  planId: string;
  enforced: boolean;
  effectiveAllowed: boolean;
}
