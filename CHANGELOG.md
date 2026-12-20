# Changelog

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
