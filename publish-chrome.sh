#!/usr/bin/env bash
# Publish/update HeaderMod on the Chrome Web Store via API V2.
#
# Usage:
#   ./publish-chrome.sh --dry-run   # checks + package + fetchStatus only.
#                                   # No upload, no publish. Safe to repeat.
#   ./publish-chrome.sh --status    # fetchStatus only (read-only).
#   ./publish-chrome.sh             # checks + package + upload only.
#                                   # Uploads a draft revision; nothing is
#                                   # submitted for review / goes live.
#   ./publish-chrome.sh --publish   # upload, then submit (DEFAULT_PUBLISH,
#                                   # blockOnWarnings=true) and report the
#                                   # submitted revision state.
#
# Configuration comes from the environment, optionally supplemented by a
# secrets file (default: ../.secrets.env relative to this repo, i.e. the
# parent folder shared by the sibling extension repos). Explicit environment
# variables win over the file, so CI can inject everything and no file needs
# to exist there. Override the file location with
# CHROME_WEBSTORE_SECRETS_FILE (or SECRETS_FILE).
#
# Required:
#   CHROME_WEBSTORE_PUBLISHER_ID     publisher ID (Developer Dashboard)
#   CHROME_WEBSTORE_ITEM_HEADERMOD   HeaderMod item ID (NOT the Dynamics one)
#   CHROME_SERVICE_ACCOUNT           service-account email linked to the
#                                    publisher (local gcloud impersonation)
#     -- or --
#   CHROME_WEBSTORE_ACCESS_TOKEN     pre-minted short-lived token with the
#                                    chromewebstore scope (CI / Workload
#                                    Identity Federation). When set, gcloud
#                                    and CHROME_SERVICE_ACCOUNT are unused.
#
# Never hardcode or print credentials/tokens here. See PUBLISHING.md.
# Docs: https://developer.chrome.com/docs/webstore/using-api
#       https://developer.chrome.com/docs/webstore/service-accounts
#       https://developer.chrome.com/docs/webstore/api/reference/rest

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAME_PREFIX="headermod"
API_BASE="https://chromewebstore.googleapis.com"
SCOPE="https://www.googleapis.com/auth/chromewebstore"
UPLOAD_POLL_ATTEMPTS="${CWS_UPLOAD_POLL_ATTEMPTS:-30}"
UPLOAD_POLL_INTERVAL="${CWS_UPLOAD_POLL_INTERVAL:-10}"
PUBLISH_POLL_ATTEMPTS="${CWS_PUBLISH_POLL_ATTEMPTS:-5}"
PUBLISH_POLL_INTERVAL="${CWS_PUBLISH_POLL_INTERVAL:-5}"

usage() {
  sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

MODE="upload"
if [ "$#" -gt 1 ]; then
  echo "Too many arguments. Run with --help." >&2; exit 2
fi
case "${1:-}" in
  "") MODE="upload" ;;
  --dry-run) MODE="dry-run" ;;
  --status) MODE="status" ;;
  --publish) MODE="publish" ;;
  --help|-h) usage; exit 0 ;;
  *) echo "Unknown argument: $1 (expected --dry-run, --status, --publish, or no argument)" >&2; exit 2 ;;
esac

# ── Configuration: environment wins, secrets file fills the gaps ───────────
CONFIG_VARS=(
  CHROME_WEBSTORE_PUBLISHER_ID
  CHROME_WEBSTORE_ITEM_HEADERMOD
  CHROME_SERVICE_ACCOUNT
  CHROME_WEBSTORE_ACCESS_TOKEN
)
declare -A PRESET=()
for var in "${CONFIG_VARS[@]}"; do
  if [ -n "${!var:-}" ]; then PRESET["$var"]="${!var}"; fi
done

SECRETS_FILE="${CHROME_WEBSTORE_SECRETS_FILE:-${SECRETS_FILE:-$SCRIPT_DIR/../.secrets.env}}"
if [ -f "$SECRETS_FILE" ]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
elif [ -n "${CHROME_WEBSTORE_SECRETS_FILE:-}" ] || [ -n "${SECRETS_FILE:-}" ]; then
  echo "Secrets file not found: $SECRETS_FILE" >&2; exit 1
fi
for var in "${CONFIG_VARS[@]}"; do
  if [ -n "${PRESET[$var]:-}" ]; then export "$var=${PRESET[$var]}"; fi
done

MISSING=()
[ -n "${CHROME_WEBSTORE_PUBLISHER_ID:-}" ] || MISSING+=(CHROME_WEBSTORE_PUBLISHER_ID)
[ -n "${CHROME_WEBSTORE_ITEM_HEADERMOD:-}" ] || MISSING+=(CHROME_WEBSTORE_ITEM_HEADERMOD)
if [ -z "${CHROME_WEBSTORE_ACCESS_TOKEN:-}" ] && [ -z "${CHROME_SERVICE_ACCOUNT:-}" ]; then
  MISSING+=("CHROME_SERVICE_ACCOUNT (or CHROME_WEBSTORE_ACCESS_TOKEN)")
fi
if [ "${#MISSING[@]}" -gt 0 ]; then
  echo "Missing required configuration: ${MISSING[*]}" >&2
  echo "Set them in the environment or in $SECRETS_FILE (see PUBLISHING.md)." >&2
  exit 1
fi

# Shape checks catch swapped/truncated IDs before any network call. Item IDs
# are 32 chars from a-p; publisher IDs are UUIDs. Values themselves are
# public identifiers, safe to echo so the target is unambiguous in logs.
if ! [[ "$CHROME_WEBSTORE_ITEM_HEADERMOD" =~ ^[a-p]{32}$ ]]; then
  echo "CHROME_WEBSTORE_ITEM_HEADERMOD does not look like a Chrome Web Store item ID (32 chars, a-p)." >&2
  exit 1
fi
if ! [[ "$CHROME_WEBSTORE_PUBLISHER_ID" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
  echo "CHROME_WEBSTORE_PUBLISHER_ID does not look like a publisher UUID." >&2
  exit 1
fi
RESOURCE_NAME="publishers/${CHROME_WEBSTORE_PUBLISHER_ID}/items/${CHROME_WEBSTORE_ITEM_HEADERMOD}"

for tool in curl python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Required tool not found: $tool" >&2; exit 1; }
done
[ -f "$SCRIPT_DIR/chrome/manifest.json" ] || { echo "Missing $SCRIPT_DIR/chrome/manifest.json" >&2; exit 1; }

VERSION="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['version'])" "$SCRIPT_DIR/chrome/manifest.json")"
if ! [[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,3}$ ]]; then
  echo "chrome/manifest.json version '$VERSION' is not a valid extension version." >&2; exit 1
fi

echo "HeaderMod Chrome Web Store — mode: $MODE"
echo "  Item:     $CHROME_WEBSTORE_ITEM_HEADERMOD"
echo "  Manifest: $VERSION"

# ── Local validation (parity/syntax across chrome/edge/firefox) ────────────
if [ "$MODE" != "status" ]; then
  command -v node >/dev/null 2>&1 || { echo "node not found — needed for scripts/check.mjs" >&2; exit 1; }
  echo "→ Running scripts/check.mjs ..."
  node "$SCRIPT_DIR/scripts/check.mjs"
fi

# ── Auth: pre-minted token (CI/WIF) or local gcloud impersonation ──────────
ACCESS_TOKEN="${CHROME_WEBSTORE_ACCESS_TOKEN:-}"
cleanup_tokens() { unset ACCESS_TOKEN CHROME_WEBSTORE_ACCESS_TOKEN CALLER_TOKEN 2>/dev/null || true; }
trap cleanup_tokens EXIT

if [ -n "$ACCESS_TOKEN" ]; then
  echo "→ Using pre-minted CHROME_WEBSTORE_ACCESS_TOKEN (value not printed)."
else
  # gcloud's --impersonate-service-account silently ignores --scopes and
  # mints a cloud-platform token the store API rejects, so mint via the IAM
  # Credentials REST API, which honours the explicit chromewebstore scope.
  # Requires: gcloud logged in as an identity with
  # roles/iam.serviceAccountTokenCreator on CHROME_SERVICE_ACCOUNT, and that
  # service account entered in the Developer Dashboard publisher Settings →
  # Management → Service account field (not Trusted testers / Members).
  command -v gcloud >/dev/null 2>&1 || source "$HOME/google-cloud-sdk/path.bash.inc" 2>/dev/null || true
  command -v gcloud >/dev/null 2>&1 || { echo "gcloud not found — install it and run: gcloud auth login --no-launch-browser (see PUBLISHING.md)" >&2; exit 1; }
  echo "→ Minting service-account access token via IAM Credentials ..."
  CALLER_TOKEN="$(gcloud auth print-access-token 2>/dev/null || true)"
  if [ -z "$CALLER_TOKEN" ]; then
    echo "gcloud has no active login — run in a real terminal: gcloud auth login --no-launch-browser" >&2
    exit 1
  fi
  TOKEN_BODY_FILE="$(mktemp)"
  TOKEN_CODE="$(curl -sS -o "$TOKEN_BODY_FILE" -w '%{http_code}' -X POST \
    -H "Authorization: Bearer ${CALLER_TOKEN}" \
    -H 'Content-Type: application/json' \
    -d "{\"scope\": [\"${SCOPE}\"]}" \
    "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${CHROME_SERVICE_ACCOUNT}:generateAccessToken")" || {
      rm -f "$TOKEN_BODY_FILE"; echo "Token mint request failed (network/curl error)." >&2; exit 1; }
  unset CALLER_TOKEN
  if [ "$TOKEN_CODE" != "200" ]; then
    echo "Failed to mint service-account token (HTTP $TOKEN_CODE). Check the serviceAccountTokenCreator grant; response withheld." >&2
    rm -f "$TOKEN_BODY_FILE"; exit 1
  fi
  ACCESS_TOKEN="$(python3 -c "import sys,json; print(json.load(open(sys.argv[1])).get('accessToken',''))" "$TOKEN_BODY_FILE")"
  rm -f "$TOKEN_BODY_FILE"
  [ -n "$ACCESS_TOKEN" ] || { echo "Token mint returned no accessToken." >&2; exit 1; }
  echo "✓ Got service-account access token (value not printed)."
fi

# ── HTTP helper: captures body, never prints the Authorization header ──────
HTTP_BODY=""
HTTP_CODE=""
api_call() {
  local method="$1" url="$2"; shift 2
  local body_file; body_file="$(mktemp)"
  if ! HTTP_CODE="$(curl -sS -o "$body_file" -w '%{http_code}' -X "$method" \
      -H "Authorization: Bearer ${ACCESS_TOKEN}" "$@" "$url")"; then
    rm -f "$body_file"
    echo "Request failed (network/curl error): $method $url" >&2
    return 1
  fi
  HTTP_BODY="$(cat "$body_file")"; rm -f "$body_file"
  case "$HTTP_CODE" in
    2*) return 0 ;;
    *)
      echo "API error: $method $url → HTTP $HTTP_CODE" >&2
      # Error bodies carry no credentials; show a bounded, redacted excerpt.
      printf '%s' "$HTTP_BODY" | python3 -c "
import sys, re
body = sys.stdin.read()[:4000]
print(re.sub(r'(?i)bearer\s+\S+', 'Bearer <redacted>', body), file=sys.stderr)
"
      return 1
      ;;
  esac
}

# Parse a fetchStatus body into shell variables (tab-separated, no eval).
PUBLISHED_VERSION=""; PUBLISHED_STATE=""; SUBMITTED_VERSION=""; SUBMITTED_STATE=""
LAST_ASYNC_UPLOAD_STATE=""; ITEM_FLAGS=""
parse_status() {
  local parsed
  parsed="$(printf '%s' "$HTTP_BODY" | python3 -c "
import sys, json
d = json.load(sys.stdin)
def rev(key):
    r = d.get(key) or {}
    chans = r.get('distributionChannels') or []
    version = chans[0].get('crxVersion','') if chans else ''
    return version, r.get('state','')
pub_v, pub_s = rev('publishedItemRevisionStatus')
sub_v, sub_s = rev('submittedItemRevisionStatus')
flags = ','.join(k for k in ('takenDown','warned') if d.get(k))
print('\x1f'.join([pub_v, pub_s, sub_v, sub_s, d.get('lastAsyncUploadState',''), flags]))
")" || { echo "Could not parse fetchStatus response." >&2; exit 1; }
  # Unit separator, not tab: IFS whitespace would collapse empty fields and
  # shift lastAsyncUploadState into the submitted-revision slots.
  IFS=$'\x1f' read -r PUBLISHED_VERSION PUBLISHED_STATE SUBMITTED_VERSION SUBMITTED_STATE LAST_ASYNC_UPLOAD_STATE ITEM_FLAGS <<<"$parsed"
}

fetch_status() {
  api_call GET "${API_BASE}/v2/${RESOURCE_NAME}:fetchStatus" || exit 1
  parse_status
}

version_gt() { # version_gt A B → true if A > B (dotted numeric)
  python3 -c "
import sys
def parts(v): return [int(x) for x in v.split('.')] + [0] * (4 - len(v.split('.')))
sys.exit(0 if parts(sys.argv[1]) > parts(sys.argv[2]) else 1)
" "$1" "$2"
}

echo "→ Checking current store state (fetchStatus) ..."
fetch_status
echo "  Published: ${PUBLISHED_VERSION:-<none>} (${PUBLISHED_STATE:-no published revision})"
if [ -n "$SUBMITTED_STATE" ]; then
  echo "  Submitted: ${SUBMITTED_VERSION:-<unknown>} (${SUBMITTED_STATE})"
fi
[ -n "$LAST_ASYNC_UPLOAD_STATE" ] && echo "  Last async upload: $LAST_ASYNC_UPLOAD_STATE"

if [ "$MODE" = "status" ]; then
  echo "✓ Status check complete (read-only, nothing changed)."
  exit 0
fi

# ── Guards: never re-submit what is live, pending, or not newer ────────────
if [ -n "$ITEM_FLAGS" ]; then
  echo "Item is flagged ($ITEM_FLAGS) in the store — resolve that in the Developer Dashboard first." >&2
  exit 1
fi
if [ -n "$PUBLISHED_VERSION" ] && ! version_gt "$VERSION" "$PUBLISHED_VERSION"; then
  echo "Manifest version $VERSION is not newer than published $PUBLISHED_VERSION — bump all three manifests first." >&2
  exit 1
fi
case "$SUBMITTED_STATE" in
  ""|*REJECT*|PUBLISHED) ;;
  *)
    echo "A revision is already submitted (${SUBMITTED_VERSION:-unknown}, state $SUBMITTED_STATE)." >&2
    echo "Refusing to upload/publish over it. Wait for review, or cancel the submission in the Dashboard, then retry." >&2
    exit 1
    ;;
esac
case "$LAST_ASYNC_UPLOAD_STATE" in
  IN_PROGRESS|UPLOAD_IN_PROGRESS)
    echo "A previous upload is still processing ($LAST_ASYNC_UPLOAD_STATE) — wait, then re-run." >&2
    exit 1
    ;;
esac

# ── Package deterministically and verify the zip itself ────────────────────
DIST_DIR="$SCRIPT_DIR/dist"
mkdir -p "$DIST_DIR"
PACKAGE_ZIP="$DIST_DIR/${NAME_PREFIX}-${VERSION}-chrome.zip"
echo "→ Packaging chrome/ → dist/${NAME_PREFIX}-${VERSION}-chrome.zip ..."
python3 - "$SCRIPT_DIR/chrome" "$PACKAGE_ZIP" "$VERSION" <<'PYEOF'
import hashlib, json, os, sys, zipfile

src, out, version = sys.argv[1], sys.argv[2], sys.argv[3]
entries = []
for root, dirs, files in os.walk(src):
    dirs[:] = sorted(d for d in dirs if not d.startswith("."))
    for name in sorted(files):
        if name.startswith("."):
            continue
        full = os.path.join(root, name)
        entries.append((os.path.relpath(full, src), full))
entries.sort()
if "manifest.json" not in [arc for arc, _ in entries]:
    sys.exit("chrome/manifest.json missing — refusing to package")

tmp = out + ".tmp"
with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zf:
    for arc, full in entries:
        info = zipfile.ZipInfo(arc, date_time=(1980, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        with open(full, "rb") as fh:
            zf.writestr(info, fh.read())
os.replace(tmp, out)

with zipfile.ZipFile(out) as zf:
    names = zf.namelist()
    if names.count("manifest.json") != 1:
        sys.exit("Package does not contain manifest.json at its root")
    manifest = json.loads(zf.read("manifest.json"))
    if manifest.get("version") != version:
        sys.exit(f"Zip manifest version {manifest.get('version')} != {version}")
size = os.path.getsize(out)
if size == 0:
    sys.exit("Package is empty")
digest = hashlib.sha256(open(out, "rb").read()).hexdigest()
print(f"✓ Package verified: {len(names)} files, {size} bytes, sha256 {digest}")
PYEOF

if [ "$MODE" = "dry-run" ]; then
  echo
  echo "✓ Dry run complete: config, auth, fetchStatus, checks and packaging all OK."
  echo "  Nothing was uploaded or submitted. Next steps:"
  echo "    ./publish-chrome.sh            # upload draft revision only"
  echo "    ./publish-chrome.sh --publish  # upload + submit for review"
  exit 0
fi

# ── Upload, polling async processing until it settles ──────────────────────
echo "→ Uploading package ..."
api_call POST "${API_BASE}/upload/v2/${RESOURCE_NAME}:upload" \
  -H 'Content-Type: application/zip' \
  --data-binary "@${PACKAGE_ZIP}" || exit 1

UPLOAD_STATE="$(printf '%s' "$HTTP_BODY" | python3 -c "import sys,json; print(json.load(sys.stdin).get('uploadState',''))")"
UPLOADED_VERSION="$(printf '%s' "$HTTP_BODY" | python3 -c "import sys,json; print(json.load(sys.stdin).get('crxVersion',''))")"
echo "  Upload state: ${UPLOAD_STATE:-<missing>}${UPLOADED_VERSION:+ (crxVersion $UPLOADED_VERSION)}"

attempt=0
while [ "$UPLOAD_STATE" = "IN_PROGRESS" ] || [ "$UPLOAD_STATE" = "UPLOAD_IN_PROGRESS" ]; do
  attempt=$((attempt + 1))
  if [ "$attempt" -gt "$UPLOAD_POLL_ATTEMPTS" ]; then
    echo "Upload still processing after $UPLOAD_POLL_ATTEMPTS polls — check fetchStatus/Dashboard before retrying; do not publish yet." >&2
    exit 1
  fi
  sleep "$UPLOAD_POLL_INTERVAL"
  fetch_status
  UPLOAD_STATE="$LAST_ASYNC_UPLOAD_STATE"
  echo "  [$attempt/$UPLOAD_POLL_ATTEMPTS] async upload state: ${UPLOAD_STATE:-<missing>}"
done

if [ "$UPLOAD_STATE" != "SUCCEEDED" ]; then
  echo "Upload did not succeed (state: ${UPLOAD_STATE:-<missing>}). Not publishing." >&2
  printf '%s\n' "$HTTP_BODY" >&2
  exit 1
fi
if [ -n "$UPLOADED_VERSION" ] && [ "$UPLOADED_VERSION" != "$VERSION" ]; then
  echo "Store reports uploaded crxVersion $UPLOADED_VERSION, expected $VERSION — not publishing." >&2
  exit 1
fi
echo "✓ Upload succeeded."

if [ "$MODE" = "upload" ]; then
  echo
  echo "Draft revision $VERSION uploaded; nothing submitted for review."
  echo "Inspect it in the Developer Dashboard, then submit with:"
  echo "  ./publish-chrome.sh --publish"
  echo "(--publish re-uploads the same package before submitting.)"
  exit 0
fi

# ── Submit for publishing; warnings block ──────────────────────────────────
echo "→ Submitting for publish (DEFAULT_PUBLISH, blockOnWarnings=true) ..."
if ! api_call POST "${API_BASE}/v2/${RESOURCE_NAME}:publish" \
    -H 'Content-Type: application/json' \
    -d '{"publishType":"DEFAULT_PUBLISH","blockOnWarnings":true}'; then
  echo "Publish call failed. Checking status before any retry (it may have landed):" >&2
  fetch_status
  echo "  Published: ${PUBLISHED_VERSION:-<none>} (${PUBLISHED_STATE:-none}); submitted: ${SUBMITTED_VERSION:-<none>} (${SUBMITTED_STATE:-none})" >&2
  exit 1
fi
printf '%s' "$HTTP_BODY" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(f\"  Publish response state: {d.get('state','<missing>')}\")
for w in (d.get('warningInfo') or {}).get('warnings') or []:
    print(f\"  Warning: {w}\")
"

# submittedItemRevisionStatus tracks the NEW revision; the published
# revision keeps reporting the old live version until review completes.
# PENDING_REVIEW is a successful submission, not a failure.
echo "→ Checking submission status ..."
attempt=0
while :; do
  fetch_status
  if [ "$PUBLISHED_VERSION" = "$VERSION" ] && [ -z "$SUBMITTED_STATE" ]; then
    echo "✓ $VERSION is published and live."
    break
  fi
  case "$SUBMITTED_STATE" in
    *REJECT*)
      echo "Submission rejected (state $SUBMITTED_STATE). See the Developer Dashboard." >&2
      exit 1
      ;;
    PUBLISHED)
      echo "✓ $VERSION is published and live."
      break
      ;;
    "")
      attempt=$((attempt + 1))
      if [ "$attempt" -gt "$PUBLISH_POLL_ATTEMPTS" ]; then
        echo "Submitted, but no submitted revision visible yet. Verify with ./publish-chrome.sh --status before retrying anything." >&2
        exit 1
      fi
      echo "  [$attempt/$PUBLISH_POLL_ATTEMPTS] submitted revision not visible yet ..."
      sleep "$PUBLISH_POLL_INTERVAL"
      ;;
    *)
      echo "✓ Submitted successfully — $VERSION is $SUBMITTED_STATE in Google's review queue, NOT live yet."
      echo "  Currently live: ${PUBLISHED_VERSION:-<none>}. Track it with ./publish-chrome.sh --status"
      break
      ;;
  esac
done
