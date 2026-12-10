/**
 * Meta Graph API client for Instagram messaging.
 *
 * Battle-tested against the live Instagram API. Key facts this
 * module encodes (learned the hard way - do not "simplify" them away):
 *
 *  - Instagram Business Login tokens call graph.instagram.com, NOT graph.facebook.com.
 *  - Button templates (postback buttons) work on graph.instagram.com with
 *    Instagram Login user access tokens - used for the 2-step quick-reply flow.
 *  - Postback payloads carry "SESSION_{uuid}_STEP_{n}" - routing is ALWAYS by
 *    payload, never by visible button text.
 *  - Access tokens are decrypted at call time and never logged.
 */

import { createLogger } from '@/lib/logger';
import { debugLog } from '@/lib/debugLog';
import { classifyMetaError, MetaApiTimeoutError } from '@/lib/instagram/errors';
import { isMockMeta, mockMetaResponse } from '@/lib/meta/mock';

const logger = createLogger('instagram');

export const META_API_VERSION = 'v23.0';
const META_GRAPH_BASE = `https://graph.instagram.com/${META_API_VERSION}`;

/**
 * Per-call timeout for Meta Graph API requests in this module.
 *
 * Meta's messaging endpoints normally answer in well under a second. A
 * call that has not settled in 10s is wedged — observed live 2026-11-28:
 * IG comment-DM jobs hung silently on the Cloudflare Worker after
 * job_started (a plain fetch with no timeout never settles, so the
 * invocation is eventually reaped with the job stranded in 'processing'
 * and no error event anywhere). The timeout turns that silent hang into
 * a catchable MetaApiTimeoutError: the engine retries it as transient
 * before any send, fails it closed after one (see
 * reservationDispositionForError), and getAudienceProfile keeps failing
 * open to null. Follows the repo's existing pattern in
 * src/lib/api/client.ts (AbortController + setTimeout, timeout aborts
 * translated to a typed error) rather than AbortSignal.timeout, so the
 * same code runs on Node, workerd and the Vitest harness.
 */
export const META_API_TIMEOUT_MS = 10_000;

/**
 * fetch() bounded by META_API_TIMEOUT_MS. A timeout aborts the request
 * and rejects with MetaApiTimeoutError; any other failure keeps its
 * original shape. The timeout bounds connection + headers (the observed
 * hang is a fetch that never settles); bodies are small Meta JSON
 * payloads read immediately after.
 */
async function metaFetch(input: string, init: RequestInit, context: string): Promise<Response> {
  if (isMockMeta()) return mockMetaResponse(input, init, context);
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), META_API_TIMEOUT_MS);
  try {
    return await fetch(input, { ...init, signal: controller.signal });
  } catch (err) {
    // Only our own timeout abort becomes a timeout error: this helper
    // creates the controller, so no caller-supplied signal can abort it.
    // Name-based check (not instanceof Error): the abort rejection is a
    // DOMException, which is not an Error instance in Node.
    if ((err as { name?: unknown } | null)?.name === 'AbortError') {
      throw new MetaApiTimeoutError(META_API_TIMEOUT_MS, context);
    }
    throw err;
  } finally {
    clearTimeout(timer);
  }
}

interface MetaSendMessageResponse {
  recipient_id: string;
  message_id: string;
}

interface MetaErrorResponse {
  error?: {
    message: string;
    type: string;
    code: number;
    error_subcode?: number;
    fbtrace_id?: string;
  };
}

export interface QuickReply {
  /** Visible button label - Meta limit: 20 characters */
  title: string;
  /** Hidden payload: "SESSION_{uuid}_STEP_{n}". The routing key. */
  payload: string;
}

/**
 * Who receives the message.
 *
 *  - { id }        → general messaging (requires the 24h engagement window)
 *  - { commentId } → a PRIVATE REPLY to a comment. This is Meta's purpose-built
 *    comment-to-DM channel: its own allowance (750 private replies/hour,
 *    separate from the ~200/h messaging cap) and it is valid for 7 days after
 *    the comment. Always prefer this for comment-triggered opening DMs.
 */
export type DmRecipient = { id: string } | { commentId: string };

function recipientJson(recipient: DmRecipient): Record<string, string> {
  return 'commentId' in recipient ? { comment_id: recipient.commentId } : { id: recipient.id };
}

function recipientLabel(recipient: DmRecipient): string {
  return 'commentId' in recipient ? `comment ${recipient.commentId} (private reply)` : recipient.id;
}

function throwFromMetaResponse(context: string, status: number, body: MetaErrorResponse): never {
  const code = body.error?.code;
  const subcode = body.error?.error_subcode;
  const message = body.error?.message ?? `Unknown Meta API error (${context}, HTTP ${status})`;
  throw classifyMetaError(message, code, subcode);
}

/** Sends a text DM (optionally with a postback button via button template). */
export async function sendInstagramDm(
  igAccountIgsid: string,
  recipient: DmRecipient,
  messageText: string,
  accessToken: string,
  quickReply?: QuickReply
): Promise<string> {
  let messageBody: Record<string, unknown>;
  if (quickReply?.title.trim()) {
    messageBody = {
      attachment: {
        type: 'template',
        payload: {
          template_type: 'button',
          text: messageText.slice(0, 640), // button template text limit
          buttons: [
            {
              type: 'postback',
              title: quickReply.title.trim().slice(0, 20),
              payload: quickReply.payload,
            },
          ],
        },
      },
    };
  } else {
    messageBody = { text: messageText };
  }

  const to = recipientLabel(recipient);
  debugLog('instagram', 'info', 'dm_send_attempt', 'processing', `Sending DM to ${to}`, {
    igAccountIgsid,
    recipient: to,
    hasQuickReply: !!quickReply,
    // Metadata only (Phase 10.3 §8): never persist message content - not
    // even a preview - in debug_events. Length preserves debuggability.
    messageLength: messageText.length,
  });

  const res = await metaFetch(`${META_GRAPH_BASE}/${igAccountIgsid}/messages?access_token=${accessToken}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ recipient: recipientJson(recipient), message: messageBody }),
  }, 'sendInstagramDm');

  const data = (await res.json()) as MetaSendMessageResponse & MetaErrorResponse;

  if (!res.ok) {
    logger.error(
      { igAccountIgsid, recipient: to, status: res.status, metaCode: data.error?.code, metaMessage: data.error?.message },
      'DM send failed'
    );
    debugLog('instagram', 'error', 'dm_send_failed', 'error',
      `DM to ${to} FAILED - Meta error ${data.error?.code}: ${data.error?.message ?? 'unknown'}`,
      { igAccountIgsid, recipient: to, httpStatus: res.status, metaErrorCode: data.error?.code, fbtrace_id: data.error?.fbtrace_id });
    throwFromMetaResponse('sendInstagramDm', res.status, data);
  }

  debugLog('instagram', 'info', 'dm_sent', 'ok', `DM sent to ${to} - messageId=${data.message_id}`, {
    igAccountIgsid,
    recipient: to,
    messageId: data.message_id,
  });
  return data.message_id;
}

export interface LinkButtonConfig {
  title: string;
  url: string;
}

/**
 * Sends a DM as a button template with one or more tappable web_url LINK buttons
 * (up to Meta's 3-button limit) - far cleaner than pasting a raw URL into the text.
 *
 * Supports both:
 *  - sendInstagramLinkButtonDm(igAccountIgsid, recipient, messageText, buttonTitle, url, accessToken)
 *  - sendInstagramLinkButtonDm(igAccountIgsid, recipient, messageText, buttonsArray, accessToken)
 *
 * The multi-button form is release-prep's production implementation, ported
 * in Phase 5 for the flow engine (graph send_dm nodes carry up to 3 buttons);
 * the single-button form behaves exactly as before.
 *
 * IMPORTANT (learned from production tools): Meta occasionally rejects button
 * templates for certain recipients/URL combinations. Callers should catch
 * MetaApiError and fall back to sendInstagramDm with the link inline.
 */
export async function sendInstagramLinkButtonDm(
  igAccountIgsid: string,
  recipient: DmRecipient,
  messageText: string,
  buttonOrButtons: string | LinkButtonConfig[],
  urlOrToken: string,
  maybeAccessToken?: string
): Promise<string> {
  let buttons: LinkButtonConfig[];
  let accessToken: string;

  if (Array.isArray(buttonOrButtons)) {
    buttons = buttonOrButtons;
    accessToken = urlOrToken;
  } else {
    buttons = [{ title: buttonOrButtons, url: urlOrToken }];
    accessToken = maybeAccessToken!;
  }

  const to = recipientLabel(recipient);
  const metaButtons = buttons.slice(0, 3).map((b) => ({
    type: 'web_url',
    url: b.url,
    title: b.title.trim().slice(0, 20) || 'Open link',
  }));

  const body = {
    recipient: recipientJson(recipient),
    message: {
      attachment: {
        type: 'template',
        payload: {
          template_type: 'button',
          text: messageText.slice(0, 640),
          buttons: metaButtons,
        },
      },
    },
  };

  debugLog('instagram', 'info', 'link_button_dm_attempt', 'processing', `Sending link-button DM to ${to}`, {
    igAccountIgsid,
    recipient: to,
    buttonCount: metaButtons.length,
  });

  const res = await metaFetch(`${META_GRAPH_BASE}/${igAccountIgsid}/messages?access_token=${accessToken}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  }, 'sendInstagramLinkButtonDm');

  const data = (await res.json()) as MetaSendMessageResponse & MetaErrorResponse;
  if (!res.ok) {
    debugLog('instagram', 'warn', 'link_button_dm_failed', 'error',
      `Link-button DM to ${to} rejected - ${data.error?.code}: ${data.error?.message ?? 'unknown'} (caller falls back to inline link)`,
      { igAccountIgsid, recipient: to, httpStatus: res.status, metaErrorCode: data.error?.code });
    throwFromMetaResponse('sendInstagramLinkButtonDm', res.status, data);
  }

  debugLog('instagram', 'info', 'link_button_dm_sent', 'ok', `Link-button DM sent to ${to} - messageId=${data.message_id}`, {
    igAccountIgsid,
    recipient: to,
    messageId: data.message_id,
  });
  return data.message_id;
}

/** Posts a public reply to a comment. Non-fatal - DM still sends on failure. */
export async function replyToComment(commentId: string, replyText: string, accessToken: string): Promise<void> {
  debugLog('instagram', 'info', 'comment_reply_attempt', 'processing', `Replying to comment ${commentId}`, {
    commentId,
    // Metadata only (Phase 10.3 §8): no reply content in debug_events.
    replyLength: replyText.length,
  });

  const res = await metaFetch(`${META_GRAPH_BASE}/${commentId}/replies`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ message: replyText, access_token: accessToken }),
  }, 'replyToComment');

  if (!res.ok) {
    const body = (await res.json().catch(() => ({}))) as MetaErrorResponse;
    logger.warn({ commentId, status: res.status, metaCode: body.error?.code }, 'Comment reply failed - continuing');
    debugLog('instagram', 'warn', 'comment_reply_failed', 'error',
      `Comment reply to ${commentId} failed - ${body.error?.code}: ${body.error?.message ?? 'unknown'} (DM will still send)`,
      { commentId, httpStatus: res.status });
  } else {
    debugLog('instagram', 'info', 'comment_reply_sent', 'ok', `Public reply posted to comment ${commentId}`, { commentId });
  }
}

/** Sends the ask-to-follow generic template (Visit Profile + confirm postback). */
export async function sendAskToFollowDm(
  igAccountIgsid: string,
  recipientIgsid: string,
  accessToken: string,
  options: {
    message: string;
    creatorUsername: string;
    visitProfileButtonTitle: string;
    confirmButtonTitle: string;
    confirmPayload: string;
  }
): Promise<string> {
  // Generic template title limit: 80 chars
  const title = options.message.length <= 80 ? options.message : options.message.slice(0, 77) + '…';

  const body = {
    recipient: { id: recipientIgsid },
    message: {
      attachment: {
        type: 'template',
        payload: {
          template_type: 'generic',
          elements: [
            {
              title,
              buttons: [
                {
                  type: 'web_url',
                  url: `https://www.instagram.com/${options.creatorUsername}/`,
                  title: options.visitProfileButtonTitle.slice(0, 20),
                },
                {
                  type: 'postback',
                  payload: options.confirmPayload,
                  title: options.confirmButtonTitle.slice(0, 20),
                },
              ],
            },
          ],
        },
      },
    },
  };

  const res = await metaFetch(`${META_GRAPH_BASE}/${igAccountIgsid}/messages?access_token=${accessToken}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  }, 'sendAskToFollowDm');

  const data = (await res.json()) as MetaSendMessageResponse & MetaErrorResponse;
  if (!res.ok) {
    debugLog('instagram', 'error', 'ask_follow_dm_failed', 'error',
      `Ask-to-follow DM to ${recipientIgsid} FAILED - ${data.error?.code}: ${data.error?.message ?? 'unknown'}`,
      { igAccountIgsid, recipientIgsid, httpStatus: res.status });
    throwFromMetaResponse('sendAskToFollowDm', res.status, data);
  }
  debugLog('instagram', 'info', 'ask_follow_dm_sent', 'ok', `Ask-to-follow DM sent to ${recipientIgsid}`, {
    igAccountIgsid,
    recipientIgsid,
    messageId: data.message_id,
  });
  return data.message_id;
}

/** Sends a card (generic template) DM with image/title/subtitle/URL buttons. */
export async function sendInstagramCardDm(
  igAccountIgsid: string,
  recipientIgsid: string,
  accessToken: string,
  card: { imageUrl?: string; title?: string; subtitle?: string; buttons?: { title: string; url: string }[] }
): Promise<string> {
  const element: Record<string, unknown> = {
    title: (card.title ?? '').slice(0, 80) || ' ',
  };
  if (card.subtitle) element['subtitle'] = card.subtitle.slice(0, 80);
  if (card.imageUrl) element['image_url'] = card.imageUrl;
  if (card.buttons?.length) {
    element['buttons'] = card.buttons.slice(0, 3).map((btn) => ({
      type: 'web_url',
      url: btn.url,
      title: btn.title.slice(0, 20),
    }));
  }

  const res = await metaFetch(`${META_GRAPH_BASE}/${igAccountIgsid}/messages?access_token=${accessToken}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      recipient: { id: recipientIgsid },
      message: { attachment: { type: 'template', payload: { template_type: 'generic', elements: [element] } } },
    }),
  }, 'sendInstagramCardDm');

  const data = (await res.json()) as MetaSendMessageResponse & MetaErrorResponse;
  if (!res.ok) {
    debugLog('instagram', 'error', 'card_dm_failed', 'error',
      `Card DM to ${recipientIgsid} FAILED - ${data.error?.code}: ${data.error?.message ?? 'unknown'}`,
      { igAccountIgsid, recipientIgsid, httpStatus: res.status });
    throwFromMetaResponse('sendInstagramCardDm', res.status, data);
  }
  debugLog('instagram', 'info', 'card_dm_sent', 'ok', `Card DM sent to ${recipientIgsid}`, {
    igAccountIgsid,
    recipientIgsid,
    messageId: data.message_id,
  });
  return data.message_id;
}

/**
 * Instagram User Profile API - available for any user who has messaged the
 * business (always our case: a button tap IS a message). Exposes username and
 * `is_user_follow_business` - the same follow signal commercial tools use for
 * "require follow" gates.
 */
export interface AudienceProfile {
  username: string | null;
  followsBusiness: boolean | null;
}

export async function getAudienceProfile(
  audienceIgsid: string,
  accessToken: string
): Promise<AudienceProfile | null> {
  try {
    // Bounded by META_API_TIMEOUT_MS via metaFetch: a wedged profile
    // call must settle as a fail-open null (see the catch below), never
    // strand the job in 'processing' the way the untimed fetch did
    // live on 2026-11-28.
    const res = await metaFetch(
      `${META_GRAPH_BASE}/${audienceIgsid}?fields=username,is_user_follow_business&access_token=${accessToken}`,
      {},
      'getAudienceProfile'
    );
    if (!res.ok) {
      const body = (await res.json().catch(() => ({}))) as MetaErrorResponse;
      debugLog('instagram', 'warn', 'profile_fetch_failed', 'error',
        `Profile fetch for ${audienceIgsid} failed - ${body.error?.code}: ${body.error?.message ?? `HTTP ${res.status}`}`,
        { audienceIgsid, httpStatus: res.status });
      return null;
    }
    const data = (await res.json()) as { username?: string; is_user_follow_business?: boolean };
    return {
      username: data.username ?? null,
      followsBusiness: typeof data.is_user_follow_business === 'boolean' ? data.is_user_follow_business : null,
    };
  } catch (err) {
    logger.warn({ audienceIgsid, err }, 'Profile fetch network error');
    return null;
  }
}

/**
 * Real follow check. Returns: true = follows · false = does not follow ·
 * null = unknown (API error / field unavailable). Callers must FAIL OPEN on
 * null - never block a legitimate person because the check itself hiccuped.
 */
export async function checkUserFollowsBusiness(
  audienceIgsid: string,
  accessToken: string
): Promise<boolean | null> {
  const profile = await getAudienceProfile(audienceIgsid, accessToken);
  const follows = profile?.followsBusiness ?? null;
  if (follows !== null) {
    debugLog('instagram', 'info', 'follow_check', 'ok',
      `Follow check: ${audienceIgsid} ${follows ? 'FOLLOWS' : 'does NOT follow'} the account`,
      { audienceIgsid, follows });
  }
  return follows;
}

/**
 * Subscribes an IG account to webhook fields. Meta requires this per-account
 * call in addition to the app-level webhook URL - without it, NO events fire.
 */
export const WEBHOOK_SUBSCRIBED_FIELDS = 'comments,messages,messaging_postbacks,message_reactions,message_edit';

export async function subscribeToWebhookFields(igUserId: string, accessToken: string): Promise<{ ok: boolean; body: string }> {
  const params = new URLSearchParams({ subscribed_fields: WEBHOOK_SUBSCRIBED_FIELDS, access_token: accessToken });
  const res = await fetch(`https://graph.instagram.com/${META_API_VERSION}/${igUserId}/subscribed_apps`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: params.toString(),
  });
  const body = await res.text();
  if (!res.ok) {
    // NEW-2 (Phase 10.5): never log the raw upstream body — it is arbitrary
    // upstream content and the logger scrubber only redacts secret-SHAPED
    // values. Sanitized metadata only: status, body length, parsed Meta
    // error code when the body happens to be Meta error JSON.
    let metaCode: number | undefined;
    try {
      metaCode = (JSON.parse(body) as MetaErrorResponse).error?.code;
    } catch {
      /* non-JSON upstream body — length + status still logged */
    }
    logger.warn(
      { igUserId, status: res.status, bodyLength: body.length, metaCode },
      'Webhook field subscription failed'
    );
  } else {
    debugLog('oauth', 'info', 'webhook_subscribe', 'ok', `Webhook fields subscribed for ${igUserId}`, {
      fields: WEBHOOK_SUBSCRIBED_FIELDS,
    });
  }
  return { ok: res.ok, body };
}

export async function getSubscribedFields(igUserId: string, accessToken: string): Promise<{ ok: boolean; fields: string[]; raw: string }> {
  const res = await fetch(`https://graph.instagram.com/${META_API_VERSION}/${igUserId}/subscribed_apps?access_token=${accessToken}`);
  const raw = await res.text();
  if (!res.ok) return { ok: false, fields: [], raw };
  type SubscribedAppsResponse = { data?: Array<{ subscribed_fields?: string[] }>; subscribed_fields?: string[] };
  let parsed: SubscribedAppsResponse = {};
  try {
    parsed = JSON.parse(raw) as SubscribedAppsResponse;
  } catch {
    /* ignore */
  }
  const fields = parsed.data?.[0]?.subscribed_fields ?? parsed.subscribed_fields ?? [];
  return { ok: true, fields, raw };
}
