# Publishing HeaderMod

Store submission is scripted per store: `publish-chrome.sh` (Chrome Web Store
API V2), `publish-edge.sh` (Edge Add-ons Publish API v1.1), and
`publish-firefox.sh` (AMO). This document covers the Chrome flow in detail and
the shared configuration rules. **No credential values belong in this repo** —
only variable names are documented here.

## Shared rules

- Bump `version` in all three manifests (`chrome/`, `edge/`, `firefox/`)
  together, add a `CHANGELOG.md` entry, commit and push first. Stores reject
  re-submitting an already-live version number.
- Run `node scripts/check.mjs` before packaging (the Chrome script runs it
  for you; Edge/Firefox packaging does not).
- Credentials live outside the repo. Locally that is `.secrets.env` in the
  **parent** folder that holds the sibling extension repos
  (`../.secrets.env` relative to this repo), shared with
  dynamics-365-text-resizer. The repo path itself does not matter — only the
  sibling layout does. On a Windows-drive mount (WSL `drvfs`), `chmod` does
  not restrict that file; treat it as readable by anything with filesystem
  access to the drive.
- Explicit environment variables always win over the secrets file, so CI can
  inject configuration and no secrets file needs to exist there. Point
  `CHROME_WEBSTORE_SECRETS_FILE` (or `SECRETS_FILE`) elsewhere to override the
  default location.

## Chrome Web Store

### Configuration

| Variable | What it is |
| --- | --- |
| `CHROME_WEBSTORE_PUBLISHER_ID` | Publisher UUID from the Developer Dashboard |
| `CHROME_WEBSTORE_ITEM_HEADERMOD` | HeaderMod item ID — the ID in the store listing URL in `README.md`. Not the Dynamics 365 Text Resizer item; the script echoes the target item ID on every run so a swap is visible in the log |
| `CHROME_SERVICE_ACCOUNT` | Service-account email linked to the publisher (local flow) |
| `CHROME_WEBSTORE_ACCESS_TOKEN` | Optional pre-minted short-lived token, scope `https://www.googleapis.com/auth/chromewebstore` (CI flow; when set, gcloud is not used) |

One-time server-side setup (already done for this publisher; listed so a new
machine/account can reproduce it):

1. Google Cloud project with `chromewebstore.googleapis.com` enabled and a
   dedicated service account. **No service-account JSON key** — none is needed
   and none should be created.
2. In the Chrome Web Store Developer Dashboard, publisher **Settings →
   Management → Service account** contains that service account's email. This
   specific field grants API access; "Trusted tester accounts" and "Members"
   do not. Only one service account is allowed per publisher, and the same
   one serves both extensions under this publisher.
3. The human identity that runs the script locally has
   `roles/iam.serviceAccountTokenCreator` on the service account.

Local machine setup: install `gcloud`, then in a real interactive terminal
(not an automation bridge that closes stdin):

```bash
gcloud auth login --no-launch-browser
gcloud config set project <gcp-project-id>
```

The script mints the service-account token through the IAM Credentials REST
API with the explicit `chromewebstore` scope, because
`gcloud auth print-access-token --impersonate-service-account --scopes=...`
silently ignores `--scopes` and produces a token the store API rejects. The
old OAuth client/refresh-token flow is dead (revoked) — do not resurrect it.

### Commands

Run from the repo root, wherever it is cloned:

```bash
./publish-chrome.sh --status    # read-only: published/submitted state
./publish-chrome.sh --dry-run   # checks + package + fetchStatus; no upload
./publish-chrome.sh             # upload draft revision only, submit nothing
./publish-chrome.sh --publish   # upload + submit for review
```

Recommended supervised sequence for a release: `--dry-run`, then upload-only
and eyeball the draft in the Developer Dashboard, then `--publish` (it
re-uploads the same deterministic package before submitting — that is
expected). If the script is not executable after a fresh clone, run it as
`bash publish-chrome.sh ...` or `chmod +x publish-chrome.sh`.

Safety behaviour built into the script:

- Refuses unknown arguments; the default no-flag mode uploads a draft but
  never submits, and only `--publish` submits.
- Validates config shapes (item ID / publisher UUID) and names missing
  variables without printing values; tokens are never printed or logged.
- Runs `scripts/check.mjs`, builds a deterministic zip (sorted entries, fixed
  timestamps), and verifies `manifest.json` at the zip root with the expected
  version before uploading. The package SHA-256 is printed.
- Refuses to proceed if the manifest version is not newer than the published
  version, if another revision is already submitted/pending review, if a
  previous async upload is still processing, or if the item is taken down /
  warned.
- Polls async upload processing (`IN_PROGRESS` → `lastAsyncUploadState`)
  until `SUCCEEDED`; anything else aborts before publishing.
- Submits with `publishType: DEFAULT_PUBLISH` and `blockOnWarnings: true`
  (no `skipReview`). On a publish-call failure it re-checks status before
  advising a retry, so a landed submission is not blindly repeated.
- Reports `PENDING_REVIEW` as "submitted, not live yet" — the published
  revision keeps showing the old version until Google's review completes.
  Track it with `--status`; do not re-run `--publish` while a submission is
  pending (the script will refuse).

Tests (hermetic, stubbed `curl`, no network or real credentials):

```bash
bash scripts/test-publish-chrome.sh
```

### GitHub Actions (optional)

A manual `workflow_dispatch` workflow (`publish-chrome.yml`, delivered as a
patch because the Muse GitHub App cannot push workflow files) runs the same
script with Workload Identity Federation — no stored key, no refresh token:

- Repository **variables** (identifiers, not secrets):
  `CHROME_WEBSTORE_PUBLISHER_ID`, `CHROME_WEBSTORE_ITEM_HEADERMOD`,
  `CHROME_SERVICE_ACCOUNT`, and `GCP_WORKLOAD_IDENTITY_PROVIDER`
  (`projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>`).
- The WIF pool provider must be restricted to this repository
  (`attribute.repository == 'ibaciu6/headermod'`), and the resulting principal
  granted `roles/iam.workloadIdentityUser` on the same service account that
  is linked to the publisher.
- The workflow mints a `chromewebstore`-scoped access token via
  `google-github-actions/auth` (`token_format: access_token`) and passes it
  as `CHROME_WEBSTORE_ACCESS_TOKEN`. It only runs from `main`, defaults to
  `dry-run`, serializes runs with a concurrency group, and sits behind the
  `chrome-web-store` GitHub Environment so a required-reviewer rule can gate
  it. Until the WIF provider exists, keep publishing locally — the workflow
  will fail at the auth step, before touching the store.

## Edge and Firefox

`publish-edge.sh <product-id> <package.zip> [notes]` and
`publish-firefox.sh <addon-slug> <package.zip> [notes]` read their credentials
(`EDGE_CLIENT_ID`/`EDGE_API_KEY`, `MOZILLA_JWT_ISSUER`/`MOZILLA_JWT_SECRET`,
plus the per-project `EDGE_PRODUCT_ID_HEADERMOD` / `AMO_SLUG_HEADERMOD`) from
the same parent-folder `.secrets.env`. Package first (see README), then call
them. The local one-shot wrapper that submits to all three stores lives
outside this repo on purpose and is not committed.
