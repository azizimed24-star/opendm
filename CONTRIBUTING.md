# Contributing to OpenDM

Thanks for helping. Bug reports, fixes, docs and tests are all welcome.

## Setup

```bash
npm install
cp .env.example .env.local   # Supabase keys + generated secrets
npm run dev
```

You do not need a Meta app to work on most of the engine: run with
`MOCK_META=1 npm run dev` and use the webhook simulator
(`npm run simulate -- comment "LINK"`, see README) to exercise the
webhook -> queue -> send pipeline with logged, not delivered, DMs.
The test suite (`npm test`) runs fully offline against a fake Supabase.

## Before you open a PR

- `npm run typecheck` and `npm test` pass.
- New behaviour has a test. Webhook/queue changes should include a
  simulator reproduction in the PR description.
- No secrets, real account IDs, or personal data in code, tests or fixtures.
  Use obvious placeholders (`1234567890123456`, `your_handle`).
- UI copy is English, minimal. No purple gradients, no sparkle icons,
  no emoji headings.

## Sign-off (DCO)

We use the [Developer Certificate of Origin](https://developercertificate.org/)
instead of a CLA. Add a sign-off line to each commit:

```
Signed-off-by: Your Name <you@example.com>
```

(`git commit -s` does this.) By contributing you agree your code is
licensed under the MIT license, same as the project.

## Reporting bugs

Use the bug template. Include: what you expected, what happened, and —
best of all — a simulator command or failing test that reproduces it.
For security issues, see [SECURITY.md](SECURITY.md); do not open a
public issue.
