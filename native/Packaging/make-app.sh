#!/bin/bash
# Bundle the SwiftPM release binary into a signable Verbinal Code.app — the whole path from
# `swift build` to a Mac App Store submission candidate without an Xcode project.
#
#   ./make-app.sh                          # ad-hoc signed .app (local testing of the SANDBOXED build)
#   IDENTITY="Apple Distribution: …" \
#   INSTALLER_IDENTITY="3rd Party Mac Developer Installer: …" \
#   PROFILE=path/to/mas.provisionprofile \
#   ./make-app.sh --mas                    # signed .app + .pkg for App Store Connect (Transporter)
#
# Before a REAL submission (see dev_info/appstore-readiness.md, items 1–3):
#   • replace the placeholder team/bundle ids (A4ABW5VD88.com.codebg.VerbinalCode) in
#     ../VerbinalCode.entitlements, Info.plist.template, MetaRepo/AppContainer.swift, MCP/MCPServer.swift
#   • create the App Group + MAS provisioning profile in the developer portal
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Verbinal Code.app"
NATIVE=".."
MAS=false; [[ "${1:-}" == "--mas" ]] && MAS=true

echo "▸ building release binary…"
(cd "$NATIVE" && swift build -c release 2>&1 | tail -1)
BIN="$NATIVE/.build/release/VerbinalCode"
[[ -x "$BIN" ]] || { echo "release binary missing at $BIN" >&2; exit 1; }

echo "▸ assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/VerbinalCode"
cp Info.plist.template "$APP/Contents/Info.plist"
cp VerbinalCode.icns "$APP/Contents/Resources/VerbinalCode.icns"
cp PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
if [[ -n "${PROFILE:-}" ]]; then
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
fi

echo "▸ signing…"
IDENTITY="${IDENTITY:--}"   # "-" = ad-hoc (sandbox still enforced — the honest local test build)
codesign --force --options runtime \
  --entitlements "$NATIVE/VerbinalCode.entitlements" \
  --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "  signed with: $IDENTITY"

if $MAS; then
  [[ "$IDENTITY" != "-" ]] || { echo "--mas needs IDENTITY (Apple Distribution cert)" >&2; exit 1; }
  [[ -n "${INSTALLER_IDENTITY:-}" ]] || { echo "--mas needs INSTALLER_IDENTITY" >&2; exit 1; }
  echo "▸ building App Store package…"
  productbuild --component "$APP" /Applications \
    --sign "$INSTALLER_IDENTITY" "build/VerbinalCode.pkg"
  echo "  upload build/VerbinalCode.pkg with Transporter (or xcrun altool/notarytool per current docs)"
fi

echo "✓ done: $APP"
