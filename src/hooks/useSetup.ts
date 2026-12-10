'use client';

import { useQuery, useMutation, useQueryClient } from '@tanstack/react-query';
import { apiClient } from '@/lib/api/client';

export interface SetupStatus {
  configured: boolean;
  /** Whether the caller is the instance owner (OWNER_USER_ID / OWNER_EMAIL). */
  isAdmin?: boolean;
  metaAppId: string | null;
  /** Instagram app ID (2026-11-24) — owner-only, same redaction as metaAppId. */
  metaInstagramAppId: string | null;
  webhookVerifyToken: string | null;
  webhookUrl: string;
  oauthRedirectUri: string;
  facebookOAuthRedirectUri: string;
  appUrl: string;
  cronSnippet: string;
}

export function useSetupStatus() {
  return useQuery({
    queryKey: ['setup-status'],
    queryFn: () => apiClient<SetupStatus>('/setup'),
    staleTime: 30 * 1000,
  });
}

export function useSaveSetup() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: { metaAppId: string; metaInstagramAppId?: string; metaAppSecret: string; metaFbAppSecret?: string }) =>
      apiClient<{ success: boolean; webhookVerifyToken: string; webhookUrl: string; oauthRedirectUri: string }>('/setup', {
        method: 'POST',
        body: JSON.stringify(payload),
      }),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['setup-status'] });
    },
  });
}
