# OpenDM

Open-source Instagram and Facebook comment-to-DM automation. Someone comments
a keyword on your post, they get a DM — with follow-up flows, ask-to-follow,
opt-out handling and link tracking built in.

Self-host it free with your own Meta app, or use the hosted version at
[opendm.in](https://opendm.in) if you don't want to run infrastructure or
wait on Meta App Review.

Built on open-autoDM by Harshith Gangone (MIT) — this
repo is the open core that powers the hosted OpenDM service, with our engine
improvements given back.

![OpenDM comment-to-DM flow](docs/assets/demo.gif)

## Features

- **Comment-to-DM** for Instagram and Facebook Pages: keyword triggers
  (exact, contains, wildcard), public replies, private-reply opening DMs
- **DM and story-reply automations**, postback-button flows, follow-up
  messages on a delay
- **Ask-to-follow** gate before delivering the link
- **Opt-out handling**: recipients who opt out are suppressed automatically
- **Link tracking**: sent links are rewritten to `/r/<code>` redirects with
  click counts
- **Rate-limit aware**: job queue with retries, dedup, per-account pacing and
  a circuit breaker that pauses sends on Meta policy blocks
- **Workspaces** with member roles, if you run it for a team
- Tokens and your Meta app secret are **AES-256-GCM encrypted** in your own
  database. Nothing leaves your infrastructure.
- [Example automations](docs/AUTOMATION_EXAMPLES.md): Ready-to-use examples for free guides, giveaways, discount codes, webinar registrations, story-reply resources, and DM keyword menus.

## Quickstart (self-host, ~30 min)

You need: a Supabase project (free), a deployment (Vercel or Cloudflare,
free), and your own Meta developer app (free). Your Instagram account must
be Business or Creator.

Full guide: [docs/SELF_HOSTING.md](docs/SELF_HOSTING.md). Short version:

```bash
git clone <this-repo-url> && cd opendm
npm install
cp .env.example .env.local   # fill in Supabase keys + generated secrets
# create the schema: paste supabase/migrations/20260101000001_core_schema.sql
# into your Supabase SQL editor, or `supabase db push`
npm run dev
```

Then open the app, create your account, and run the **Setup Wizard** — it
walks you through the Meta app, webhook and OAuth wiring, and gives you the
SQL snippet that schedules the background job engine.

> **Complete the Setup Wizard immediately after your first deploy, before
> sharing the URL.** Until setup completes, the first authenticated user
> can claim the instance.

## Test without Meta

Prerequisites: this is not a bare-clone demo — you first need the app
running with Supabase configured, the Setup Wizard completed (it stores
the app secret the simulator signs with), and one connected Instagram
account. With that in place, run with mock sends and fire a signed fake
webhook. Never set `MOCK_META` in production — it is ignored there
unless `MOCK_META_ALLOW_PROD=1` is also set.

```bash
MOCK_META=1 npm run dev

# in another terminal — secret = the Instagram app secret saved in the
# Setup Wizard, account id = instagram_user_id of a connected account
META_APP_SECRET=... IG_ACCOUNT_ID=... npm run simulate -- comment "LINK"
META_APP_SECRET=... IG_ACCOUNT_ID=... npm run simulate -- dm "hello"
```

The server log shows the queued job and a
`[MOCK_META] would call Meta Graph API` line with the DM that would have
been sent. This is the fastest way to reproduce a bug or develop a fix.

## Self-host vs hosted

| | Self-host (this repo) | Hosted ([opendm.in](https://opendm.in)) |
|---|---|---|
| Price | Free | Free tier + paid plans |
| Meta app | Your own; App Review needed to serve the public | Already approved |
| Setup | ~30 min (Supabase + deploy + Meta) | Sign up and connect |
| AI Studio, cross-posting, analytics | Not included | Included |
| Support | GitHub issues/discussions | Included |

## Development

```bash
npm install
npm run dev          # local app
npm run typecheck    # tsc --noEmit
npm test             # vitest suite
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to contribute, and
[docs/TESTING.md](docs/TESTING.md) for end-to-end verification.

## License and trademark

Code is [MIT](LICENSE), including the original open-autoDM copyright notice —
keep it in forks. The **OpenDM name and logo are trademarks** of the hosted
service owner; forks must rebrand and must not imply endorsement.
