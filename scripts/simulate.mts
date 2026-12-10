/**
 * Webhook simulator — fire a correctly signed fake Meta webhook at a
 * running OpenDM instance, so you can test automations without a
 * Meta app or App Review.
 *
 * Usage:
 *   META_APP_SECRET=<secret from Setup Wizard> \
 *   IG_ACCOUNT_ID=<instagram_user_id of a connected account> \
 *   npm run simulate -- comment "LINK"
 *   npm run simulate -- dm "hello"
 *   npm run simulate -- postback "SESSION_<uuid>_STEP_1"
 *
 * Run the app with MOCK_META=1 so the resulting DM send is logged
 * ("[MOCK_META] would call Meta Graph API") instead of delivered:
 *   MOCK_META=1 npm run dev
 *
 * Env:
 *   SIMULATE_URL   base URL of the instance (default http://localhost:3000)
 *   META_APP_SECRET  Instagram app secret saved in the Setup Wizard (signing)
 *   IG_ACCOUNT_ID  instagram_user_id of the connected account to target
 *   POST_ID        media id for comment events (default: simulate-post-1)
 *   FROM_ID        sender IGSID (default: simulate-fan-1)
 *   FROM_USERNAME  sender username (default: simulate_fan)
 */
import { createHmac, randomUUID } from 'node:crypto';

const baseUrl = (process.env['SIMULATE_URL'] ?? 'http://localhost:3000').replace(/\/$/, '');
const secret = process.env['META_APP_SECRET'];
const igAccountId = process.env['IG_ACCOUNT_ID'];
const postId = process.env['POST_ID'] ?? 'simulate-post-1';
const fromId = process.env['FROM_ID'] ?? 'simulate-fan-1';
const fromUsername = process.env['FROM_USERNAME'] ?? 'simulate_fan';

function fail(message: string): never {
  console.error(`simulate: ${message}`);
  process.exit(1);
}

if (!secret) fail('META_APP_SECRET is required (the Instagram app secret saved in the Setup Wizard)');
if (!igAccountId) fail('IG_ACCOUNT_ID is required (instagram_user_id of a connected account)');

const [kind, ...rest] = process.argv.slice(2);
const text = rest.join(' ');
if (!kind || !['comment', 'dm', 'postback'].includes(kind) || !text) {
  fail('usage: npm run simulate -- <comment|dm|postback> "<text or payload>"');
}

const nowSec = Math.floor(Date.now() / 1000);
const entry: Record<string, unknown> = { id: igAccountId, time: nowSec };

if (kind === 'comment') {
  entry['changes'] = [
    {
      field: 'comments',
      value: {
        from: { id: fromId, username: fromUsername },
        media: { id: postId },
        id: `simulate-comment-${randomUUID()}`,
        text,
      },
    },
  ];
} else if (kind === 'dm') {
  entry['messaging'] = [
    {
      sender: { id: fromId },
      recipient: { id: igAccountId },
      timestamp: Date.now(),
      message: { mid: `simulate-mid-${randomUUID()}`, text },
    },
  ];
} else {
  entry['messaging'] = [
    {
      sender: { id: fromId },
      recipient: { id: igAccountId },
      timestamp: Date.now(),
      postback: { title: text, payload: text },
    },
  ];
}

const body = JSON.stringify({ object: 'instagram', entry: [entry] });
const signature = `sha256=${createHmac('sha256', secret).update(body).digest('hex')}`;

const res = await fetch(`${baseUrl}/api/webhook`, {
  method: 'POST',
  headers: { 'content-type': 'application/json', 'x-hub-signature-256': signature },
  body,
});

console.log(`POST ${baseUrl}/api/webhook (${kind}: ${JSON.stringify(text)}) -> ${res.status}`);
console.log(await res.text());
if (!res.ok) process.exit(1);
console.log('Check the server log for the queued job and the [MOCK_META] would-send line.');
