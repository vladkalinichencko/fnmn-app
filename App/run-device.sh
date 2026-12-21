#!/bin/zsh
set -e -o pipefail
if [[ -z $1 || $1 == --all ]]; then
  paired=$(xcrun devicectl list devices --quiet --json-output - | python3 -c '
import json, sys
for device in json.load(sys.stdin)["result"]["devices"]:
    connection = device["connectionProperties"]
    if connection.get("pairingState") != "paired" or connection.get("transportType") not in ("localNetwork", "wired"):
        continue
    if device["hardwareProperties"]["deviceType"] in ("iPhone", "iPad"):
        print(device["identifier"])
')
  if [[ -z $paired ]]; then
    echo "No paired iPhone or iPad found. Check Wi-Fi or connect by cable." >&2
    exit 1
  fi
  targets=(${(f)paired})
  if [[ -z $1 ]]; then
    targets=("$targets[1]")
  fi
else
  targets=("$@")
fi
DERIVED=${TMPDIR:-/tmp}/reed-device-build
cd "$(dirname "$0")"
xcodebuild -project REED.xcodeproj -scheme REED -destination "generic/platform=iOS" -derivedDataPath "$DERIVED" -allowProvisioningUpdates build | grep -E "error:|BUILD"
failed=0
for device in "$targets[@]"; do
  if ! xcrun devicectl device install app --device "$device" "$DERIVED/Build/Products/Debug-iphoneos/REED.app"; then
    echo "$device: install failed" >&2
    failed=1
  elif ! xcrun devicectl device process launch --terminate-existing --device "$device" local.reed.reader; then
    echo "$device: installed, launch failed" >&2
    failed=1
  else
    echo "$device: installed and launched"
  fi
done
exit "$failed"
