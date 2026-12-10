/**
 * Instance-owner identity for self-hosted installs.
 *
 * The owner is whoever the operator names in the deployment
 * environment: OWNER_USER_ID (Supabase user UUID) or OWNER_EMAIL.
 * OWNER_USER_ID wins when both are set. When neither is set this
 * returns false for everyone, so owner-only surfaces (re-running
 * the Setup Wizard after first setup) fail closed until the
 * operator configures an owner. No identity is hardcoded.
 */

export function isInstanceOwner(
  user: { id?: string | null; email?: string | null } | null | undefined,
): boolean {
  if (!user) return false;
  const ownerId = process.env['OWNER_USER_ID']?.trim();
  if (ownerId) return user.id === ownerId;
  const ownerEmail = process.env['OWNER_EMAIL']?.trim().toLowerCase();
  if (ownerEmail) return (user.email ?? '').toLowerCase() === ownerEmail;
  return false;
}
