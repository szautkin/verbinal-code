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
# Toolchain stamps App Store Connect's ingest validation expects on upload.
PLIST="$APP/Contents/Info.plist"
SDKV="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 14.0)"
/usr/libexec/PlistBuddy -c "Add :DTPlatformName string macosx" "$PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTSDKName string macosx${SDKV}" "$PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :BuildMachineOSBuild string $(sw_vers -buildVersion)" "$PLIST" 2>/dev/null || true
if [[ -n "${PROFILE:-}" ]]; then
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
fi

echo "▸ signing…"
IDENTITY="${IDENTITY:--}"   # "-" = ad-hoc (sandbox still enforced — the honest local test build)
codesign --force \
  --entitlements "$NATIVE/VerbinalCode.entitlements" \
  --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

# TRUST NOTHING: prove the bundle is LAUNCHABLE and the signature wrapped the real executable with
# the sandbox entitlement attached to the BINARY. (A missing CFBundleExecutable once produced an
# app that "verified" fine but could not launch and was never sandboxed.)
# NOTE: capture-then-match, never `| grep -q` — with pipefail, grep -q's early exit SIGPIPEs
# codesign and fails the pipeline even on a match.
EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
[[ -x "$APP/Contents/MacOS/$EXEC_NAME" ]] \
  || { echo "✗ CFBundleExecutable '$EXEC_NAME' is not an executable in Contents/MacOS — the app cannot launch" >&2; exit 1; }
SIGN_INFO="$(codesign -dvv "$APP" 2>&1)"
[[ "$SIGN_INFO" == *"Executable="*"Contents/MacOS/$EXEC_NAME"* ]] \
  || { echo "✗ signature did not wrap Contents/MacOS/$EXEC_NAME" >&2; exit 1; }
# Assert the entitlement VALUE is true, not merely that the key is present — a <false/> or a comment
# containing "app-sandbox" would pass a substring test on an app that isn't actually sandboxed.
ENT_PLIST="$(mktemp -t verbinal-ent).plist"
codesign -d --entitlements "$ENT_PLIST" --xml "$APP/Contents/MacOS/$EXEC_NAME" 2>/dev/null || true
SANDBOX_VALUE="$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$ENT_PLIST" 2>/dev/null || echo missing)"
rm -f "$ENT_PLIST"
[[ "$SANDBOX_VALUE" == "true" ]] \
  || { echo "✗ app-sandbox entitlement is '$SANDBOX_VALUE' (must be true) on the binary" >&2; exit 1; }
echo "  signed with: $IDENTITY (launchable; app-sandbox=true verified on the binary)"

if $MAS; then
  [[ "$IDENTITY" != "-" ]] || { echo "--mas needs IDENTITY (Apple Distribution cert)" >&2; exit 1; }
  [[ -n "${INSTALLER_IDENTITY:-}" ]] || { echo "--mas needs INSTALLER_IDENTITY" >&2; exit 1; }
  echo "▸ building App Store package…"
  productbuild --component "$APP" /Applications \
    --sign "$INSTALLER_IDENTITY" "build/VerbinalCode.pkg"
  echo "  upload build/VerbinalCode.pkg with Transporter (or xcrun altool/notarytool per current docs)"
fi

echo "✓ done: $APP"
