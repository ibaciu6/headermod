# Changelog

## 1.0.3 — 2026-12-31

- Version bump for the first real CI publish via wepub (Chrome, Firefox,
  Edge) on the `v1.0.3` tag; no extension code changes.

- Hardened `publish-chrome.sh` (Chrome Web Store API V2): true `--dry-run`
  (checks + package + `fetchStatus`, no upload) and `--status` modes,
  environment-first configuration for CI (pre-minted
  `CHROME_WEBSTORE_ACCESS_TOKEN` via Workload Identity Federation, no secrets
  file or gcloud needed), deterministic packaging with zip verification,
  guards against re-submitting the live version or overwriting a pending
  submission, async-upload polling, and `blockOnWarnings` submission.
  Added `PUBLISHING.md` and hermetic stub tests
  (`scripts/test-publish-chrome.sh`). No extension code changes.

## 1.0.2 — 2026-12-20

- Added `homepage_url` to all three manifests.
- Added `scripts/check.mjs` parity/syntax checker (chrome=edge byte-identical,
  firefox differs only in manifest, version/permission parity).
- README: Development/release section, package names updated to current version.
- Fixed placeholder Dependabot config (empty ecosystem) to `github-actions`.

## 1.0.1

- Fixed stale `lockedTabId` surviving a closed locked tab.

## 1.0.0

- Initial release: MV3 `declarativeNetRequest` header profiles for Chrome,
  Edge, and Firefox, with tab lock, pause, cloud backup, and import/export.
