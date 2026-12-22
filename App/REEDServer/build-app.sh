#!/bin/zsh
set -euo pipefail

PACKAGE_DIR="${0:A:h}"
REPO_ROOT="${PACKAGE_DIR:h:h}"
SERVER_SCRIPT="$REPO_ROOT/server/reed-server.sh"
APP_BUNDLE="${1:-$PACKAGE_DIR/.build/release/REED Companion.app}"

cd "$PACKAGE_DIR"
swift build -c release

BINARY_PATH="$PACKAGE_DIR/.build/release/REEDServer"
if [[ ! -x "$BINARY_PATH" ]]; then
  echo "error: built binary not found at $BINARY_PATH" >&2
  exit 1
fi

if [[ -e "$APP_BUNDLE" ]]; then
  TRASH_TARGET="$HOME/.Trash/REED Companion-$(date +%Y%m%d-%H%M%S)-$$.app"
  mv "$APP_BUNDLE" "$TRASH_TARGET"
fi

mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp "$BINARY_PATH" "$APP_BUNDLE/Contents/MacOS/REEDServer"
chmod +x "$APP_BUNDLE/Contents/MacOS/REEDServer"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>REED Companion</string>
  <key>CFBundleExecutable</key>
  <string>REEDServer</string>
  <key>CFBundleIdentifier</key>
  <string>local.reed.server-ui</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>REED Companion</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>REEDServerScriptPath</key>
  <string>$SERVER_SCRIPT</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
echo "Built $APP_BUNDLE"
