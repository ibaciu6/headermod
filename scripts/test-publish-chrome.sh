#!/usr/bin/env bash
# Hermetic tests for publish-chrome.sh: stub curl, fake IDs/token, no network.
# Run: bash scripts/test-publish-chrome.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['version'])" "$ROOT/chrome/manifest.json")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
export STUB_LOG="$WORK/calls.log"
export STUB_STATE="$WORK/state"
: >"$STUB_LOG"; : >"$STUB_STATE"

cat >"$WORK/bin/curl" <<'STUBEOF'
#!/usr/bin/env python3
import json, os, sys

args = sys.argv[1:]
out_file, method, data, url = None, "GET", "", ""
i = 0
while i < len(args):
    a = args[i]
    if a == "-o": out_file = args[i + 1]; i += 2
    elif a == "-w": i += 2
    elif a == "-X": method = args[i + 1]; i += 2
    elif a == "-H": i += 2  # headers (incl. Authorization) are never logged
    elif a in ("-d", "--data-binary"): data = args[i + 1]; i += 2
    elif a.startswith("http"): url = a; i += 1
    else: i += 1

with open(os.environ["STUB_LOG"], "a") as fh:
    fh.write(f"{method} {url} {data}\n")

state_path = os.environ["STUB_STATE"]
state = open(state_path).read().split()
version = os.environ["STUB_VERSION"]

def save():
    open(state_path, "w").write(" ".join(state))

if ":generateAccessToken" in url:
    body = {"accessToken": "stub-minted-token"}
elif url.endswith(":fetchStatus"):
    published = os.environ.get("STUB_PUBLISHED", "0.0.1")
    submitted_state = os.environ.get("STUB_SUBMITTED_STATE", "")
    async_state = ""
    if "uploaded" in state and os.environ.get("STUB_ASYNC"):
        polls = state.count("async-poll")
        state.append("async-poll"); save()
        async_state = "IN_PROGRESS" if polls == 0 else "SUCCEEDED"
    body = {
        "publishedItemRevisionStatus": {
            "state": "PUBLISHED",
            "distributionChannels": [{"crxVersion": published}],
        },
        "lastAsyncUploadState": async_state,
    }
    if "published-call" in state:
        submitted_state = "PENDING_REVIEW"
    if submitted_state:
        body["submittedItemRevisionStatus"] = {
            "state": submitted_state,
            "distributionChannels": [{"crxVersion": version}],
        }
elif url.endswith(":upload"):
    state.append("uploaded"); save()
    upload_state = os.environ.get("STUB_UPLOAD_STATE", "SUCCEEDED")
    body = {"uploadState": upload_state}
    if upload_state == "SUCCEEDED":
        body["crxVersion"] = version
elif url.endswith(":publish"):
    state.append("published-call"); save()
    body = {"state": "PENDING_REVIEW"}
else:
    body = {"error": f"unexpected url {url}"}

payload = json.dumps(body)
if out_file:
    open(out_file, "w").write(payload)
else:
    sys.stdout.write(payload)
sys.stdout.write("200")
STUBEOF
chmod +x "$WORK/bin/curl"

export PATH="$WORK/bin:$PATH"
export STUB_VERSION="$VERSION"
export CHROME_WEBSTORE_PUBLISHER_ID="11111111-2222-3333-4444-555555555555"
export CHROME_WEBSTORE_ITEM_HEADERMOD="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
export CHROME_WEBSTORE_ACCESS_TOKEN="stub-token-never-logged"
export CWS_UPLOAD_POLL_INTERVAL=0 CWS_PUBLISH_POLL_INTERVAL=0
# Point at an empty file so the developer's real ../.secrets.env is never read.
: >"$WORK/empty.env"
export CHROME_WEBSTORE_SECRETS_FILE="$WORK/empty.env"
unset CHROME_SERVICE_ACCOUNT || true

failures=0
check() { # check <description> <condition...>
  local desc="$1"; shift
  if "$@"; then echo "ok - $desc"; else echo "FAIL - $desc" >&2; failures=$((failures + 1)); fi
}
reset_stub() { : >"$STUB_LOG"; : >"$STUB_STATE"; unset STUB_PUBLISHED STUB_SUBMITTED_STATE STUB_ASYNC STUB_UPLOAD_STATE; }
log_has() { grep -q "$1" "$STUB_LOG"; }
log_lacks() { ! grep -q "$1" "$STUB_LOG"; }

# 1. Dry run: fetchStatus only, package built, no upload/publish.
reset_stub
bash "$ROOT/publish-chrome.sh" --dry-run >"$WORK/out1" 2>&1
check "dry-run calls fetchStatus" log_has ":fetchStatus"
check "dry-run does not upload" log_lacks ":upload"
check "dry-run does not publish" log_lacks ":publish"
check "dry-run builds package" test -s "$ROOT/dist/headermod-${VERSION}-chrome.zip"

# 2. Upload with async processing: polls fetchStatus, never publishes.
reset_stub; export STUB_ASYNC=1 STUB_UPLOAD_STATE=IN_PROGRESS
bash "$ROOT/publish-chrome.sh" >"$WORK/out2" 2>&1
check "upload called" log_has ":upload"
check "upload-only does not publish" log_lacks ":publish"
check "async upload polled to success" grep -q "Upload succeeded" "$WORK/out2"

# 3. Publish: blockOnWarnings body, pending review reported as submitted.
reset_stub
bash "$ROOT/publish-chrome.sh" --publish >"$WORK/out3" 2>&1
check "publish called" log_has ":publish"
check "publish blocks on warnings" log_has '"blockOnWarnings":true'
check "pending review reported honestly" grep -q "NOT live yet" "$WORK/out3"

# 4. Already-published version is refused before any upload.
reset_stub; export STUB_PUBLISHED="$VERSION"
if bash "$ROOT/publish-chrome.sh" --dry-run >"$WORK/out4" 2>&1; then
  echo "FAIL - already-published version accepted" >&2; failures=$((failures + 1))
else
  echo "ok - already-published version refused"
fi
check "no upload when already published" log_lacks ":upload"

# 5. A pending submitted revision blocks re-upload.
reset_stub; export STUB_SUBMITTED_STATE="PENDING_REVIEW"
if bash "$ROOT/publish-chrome.sh" --publish >"$WORK/out5" 2>&1; then
  echo "FAIL - pending submission overwritten" >&2; failures=$((failures + 1))
else
  echo "ok - pending submission blocks publish"
fi
check "no upload over pending submission" log_lacks ":upload"

# 6. Unknown argument and missing config fail cleanly, naming variables only.
reset_stub
if bash "$ROOT/publish-chrome.sh" --bogus >"$WORK/out6" 2>&1; then
  echo "FAIL - unknown argument accepted" >&2; failures=$((failures + 1))
else
  echo "ok - unknown argument refused"
fi
if env -u CHROME_WEBSTORE_PUBLISHER_ID -u CHROME_WEBSTORE_ITEM_HEADERMOD \
     -u CHROME_WEBSTORE_ACCESS_TOKEN bash "$ROOT/publish-chrome.sh" --status >"$WORK/out7" 2>&1; then
  echo "FAIL - missing config accepted" >&2; failures=$((failures + 1))
else
  echo "ok - missing config refused"
fi
check "missing config names the variables" grep -q "CHROME_WEBSTORE_ITEM_HEADERMOD" "$WORK/out7"

# 7. Explicit environment wins over the secrets file (CI injection).
reset_stub
printf 'CHROME_WEBSTORE_ITEM_HEADERMOD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n' >"$WORK/wrong.env"
CHROME_WEBSTORE_SECRETS_FILE="$WORK/wrong.env" bash "$ROOT/publish-chrome.sh" --status >"$WORK/out8" 2>&1
check "env item ID wins over secrets file" log_has "items/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:fetchStatus"

# 8. The token never appears in the call log or script output.
check "token not in call log" log_lacks "stub-token-never-logged"
if grep -rq "stub-token-never-logged" "$WORK"/out*; then
  echo "FAIL - token printed in output" >&2; failures=$((failures + 1))
else
  echo "ok - token never printed"
fi

if [ "$failures" -gt 0 ]; then echo "$failures test(s) failed" >&2; exit 1; fi
echo "All publish-chrome.sh tests passed (version $VERSION)."
