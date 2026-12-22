#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$REPO_ROOT/App/REED.xcodeproj"
SCHEME="REED"
CONFIGURATION="${CONFIGURATION:-Release}"
DERIVED_DATA="$REPO_ROOT/.build/ios-deploy"

TMP_JSON="$(mktemp -t reed-devices.XXXXXX.json)"
trap 'mv "$TMP_JSON" "$HOME/.Trash/$(basename "$TMP_JSON")" 2>/dev/null || true' EXIT

xcrun devicectl list devices --json-output "$TMP_JSON" >/dev/null

DEVICES="$(python3 - "$TMP_JSON" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
for dev in data.get("result", {}).get("devices", []):
    hw = dev.get("hardwareProperties", {})
    conn = dev.get("connectionProperties", {})
    props = dev.get("deviceProperties", {})
    if hw.get("reality") != "physical":
        continue
    if hw.get("platform") != "iOS":
        continue
    if conn.get("pairingState") != "paired":
        continue
    udid = hw.get("udid") or dev.get("identifier")
    name = props.get("name") or udid
    state = conn.get("tunnelState") or "unknown"
    print(f"{udid}\t{name}\t{state}")
PY
)"

if [[ -z "$DEVICES" ]]; then
    echo "No paired physical iOS devices found." >&2
    exit 1
fi

echo "Building $SCHEME ($CONFIGURATION) for iOS devices..."
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -destination "generic/platform=iOS" \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA" \
    -allowProvisioningUpdates \
    build

APP_PATH="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/REED.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "Built app not found at $APP_PATH" >&2
    exit 1
fi

INSTALLED=0
while IFS=$'\t' read -r UDID NAME STATE; do
    echo "Installing onto $NAME ($UDID, $STATE)..."
    if xcrun devicectl device install app --device "$UDID" "$APP_PATH"; then
        INSTALLED=$((INSTALLED + 1))
        echo "Installed on $NAME."
    else
        echo "Failed to install on $NAME." >&2
    fi
done <<< "$DEVICES"

echo "Done: installed on $INSTALLED device(s)."
