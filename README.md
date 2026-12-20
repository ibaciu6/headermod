# HeaderMod

A Chrome, Edge, and Firefox extension that modifies HTTP request and response headers per profile. A clean Manifest V3 rebuild of the header-modifier workflow, built on the `declarativeNetRequest` API.

**[Privacy Policy](https://ibaciu6.github.io/headermod/privacy-policy.html)**

- **[Chrome Web Store](https://chromewebstore.google.com/detail/headermod/bdhjghbopbckkcajjpgmldpnbmnhmcdk)**
- **[Firefox Add-ons](https://addons.mozilla.org/en-US/firefox/addon/headermod-app/)**
- **[Microsoft Edge Add-ons](https://microsoftedge.microsoft.com/addons/detail/headermod/bcgbggjjicefpjejompcdmobfeopkfkg)**

## Features

- Multiple named profiles of request/response header rules
- Per-rule enable/disable
- URL filters (regex) and resource-type filters
- Tab lock — apply a profile only to the active tab
- Pause / resume all rules without deleting them
- Cloud backup — timestamped profile snapshots via `chrome.storage.sync`
- Import / export profiles as JSON

## Folder structure

```
chrome/    MV3 source for the Chrome Web Store (declarativeNetRequest, service worker)
edge/      MV3 source for Microsoft Edge Add-ons (identical to chrome/ — same Chromium engine)
firefox/   MV3 source for Firefox Add-ons / AMO (declarativeNetRequest, background scripts + gecko settings)
docs/      GitHub Pages site (landing page, privacy policy)
```

`chrome/` and `edge/` are byte-for-byte identical — Edge is Chromium-based and uses the same
Manifest V3 `background.service_worker` model, so no manifest changes are needed. A dedicated
`edge/` folder (rather than reusing `chrome/`) exists only so each store package can be built,
versioned, and submitted independently. `firefox/manifest.json` is the one file that actually
differs:

- **Chrome / Edge** use `background.service_worker`.
- **Firefox** uses `background.scripts` (Firefox has no extension service worker) and adds `browser_specific_settings.gecko` (extension id `headermod@ibaciu6`, `strict_min_version` 128.0 — the baseline for `declarativeNetRequest` session rules and `modifyHeaders`).

All other runtime files (`background.js`, popup, scripts, styles, images) are identical across all three.

## Build the store packages

```bash
cd chrome  && zip -r -X ../dist/headermod-1.0.2-chrome.zip  . -x '.*'
cd edge    && zip -r -X ../dist/headermod-1.0.2-edge.zip    . -x '.*'
cd firefox && zip -r -X ../dist/headermod-1.0.2-firefox.zip . -x '.*'
```

## Load unpacked for testing

- **Chrome:** `chrome://extensions` → Developer mode → Load unpacked → select `chrome/`.
- **Edge:** `edge://extensions` → Developer mode → Load unpacked → select `edge/`.
- **Firefox:** `about:debugging` → This Firefox → Load Temporary Add-on → select `firefox/manifest.json`.

## Development

`chrome/` and `edge/` must stay byte-for-byte identical, and `firefox/` may differ
only in `manifest.json`. Verify before packaging:

```bash
node scripts/check.mjs
```

The checker validates manifest/version/permission parity across the three builds,
shared-file sync, icon presence, and JavaScript syntax. Bump `version` in all
three manifests together and add a `CHANGELOG.md` entry per release. Store
submission uses `publish-chrome.sh` / `publish-edge.sh` / `publish-firefox.sh`;
their credentials live outside the repo and are never committed. See
[PUBLISHING.md](PUBLISHING.md) for the Chrome Web Store flow
(`--dry-run` / `--status` / upload / `--publish`), configuration variables,
and the optional GitHub Actions setup.

## Privacy

HeaderMod transmits no data to the developer or any third party. Profiles and settings are stored locally (and synced across your own browser profile via `chrome.storage.sync` if browser sync is enabled). See the [Privacy Policy](https://ibaciu6.github.io/headermod/privacy-policy.html).

## License

MIT
