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

mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BINARY_PATH" "$APP_BUNDLE/Contents/MacOS/REEDServer"
chmod +x "$APP_BUNDLE/Contents/MacOS/REEDServer"

ICON_SOURCE="$PACKAGE_DIR/companion.icon"
if [[ -d "$ICON_SOURCE" ]]; then
  TMP_PLIST="$APP_BUNDLE/Contents/Resources/.icon-partial.plist"
  actool "$ICON_SOURCE" \
    --compile "$APP_BUNDLE/Contents/Resources" \
    --platform macosx \
    --minimum-deployment-target 15.0 \
    --app-icon companion \
    --output-partial-info-plist "$TMP_PLIST" \
    --enable-on-demand-resources NO \
    --target-device mac >/dev/null
  mv "$TMP_PLIST" "$HOME/.Trash/companion-partial-$(date +%Y%m%d-%H%M%S)-$$.plist"
fi

ICONS_DIR="$PACKAGE_DIR/icons"
if [[ -f "$ICONS_DIR/menu bar icon white.svg" ]]; then
  cp "$ICONS_DIR/menu bar icon white.svg" "$APP_BUNDLE/Contents/Resources/menu bar icon white.svg"
  if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 36 -h 36 "$ICONS_DIR/menu bar icon white.svg" -o "$APP_BUNDLE/Contents/Resources/menubar-white.png"
  fi
fi
if [[ -f "$ICONS_DIR/menu bar icon inverted.svg" ]]; then
  cp "$ICONS_DIR/menu bar icon inverted.svg" "$APP_BUNDLE/Contents/Resources/menu bar icon inverted.svg"
  if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 36 -h 36 "$ICONS_DIR/menu bar icon inverted.svg" -o "$APP_BUNDLE/Contents/Resources/menubar-inverted.png"
  fi
fi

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
  <key>CFBundleIconFile</key>
  <string>companion</string>
  <key>CFBundleIconName</key>
  <string>companion</string>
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

SIGN_IDENTITY="${REED_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [[ -n "$SIGN_IDENTITY" ]]; then
  codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE" >/dev/null
else
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi
echo "Built $APP_BUNDLE"
