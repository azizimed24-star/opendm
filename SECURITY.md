# Security Policy

OpenDM handles Meta access tokens, so security reports are taken seriously.

## Reporting

Please do **not** open a public issue for a vulnerability. Report it
privately through GitHub's private vulnerability reporting on this
repository (Security tab -> Report a vulnerability). If that is not
available, contact the maintainers through the hosted service at
opendm.in and mark the message as a security report.

Include: affected version/commit, impact, and reproduction steps
(a simulator command or test is ideal). Please do not include real
tokens or other people's data.

## Scope

In scope: token storage/encryption, webhook signature verification,
auth and workspace isolation, the setup wizard guard, data deletion.
Out of scope: vulnerabilities in Meta/Supabase themselves, and
self-hosted instances running with `MOCK_META=1` in production
(that flag disables real sends by design; never enable it live).

## Response

We aim to acknowledge within 72 hours and to ship a fix or mitigation
before public disclosure. Credit is given in the release notes unless
you prefer otherwise.
