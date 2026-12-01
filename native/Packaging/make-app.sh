#!/bin/bash
# Bundle the SwiftPM release binary into a signable Verbinal Code.app — the whole path from
# `swift build` to a Mac App Store submission candidate without an Xcode project.
#
#   ./make-app.sh                          # ad-hoc signed .app (local testing of the SANDBOXED build)
#   IDENTITY="Apple Distribution: …" \
#   INSTALLER_IDENTITY="3rd Party Mac Developer Installer: …" \
#   PROFILE=path/to/mas.provisionprofile \
#   ./make-app.sh --mas                    # signed .app + .pkg for App Store Connect (Transporter)
#   UNIVERSAL=1 ./make-app.sh [--mas]      # arm64 + x86_64 (Intel Macs); default is Apple silicon only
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

# UNIVERSAL=1 builds arm64 + x86_64 (Intel Macs still run macOS 14, this app's minimum). Off by default: the
# Intel slice launches under Rosetta here, but Intel-GPU behaviour can only be proven on an Intel Mac.
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  echo "▸ building universal (arm64 + x86_64) release binary…"
  (cd "$NATIVE" && swift build -c release --arch arm64 --arch x86_64 2>&1 | tail -1)
  BIN="$NATIVE/.build/out/Products/Release/VerbinalCode"
else
  echo "▸ building release binary…"
  (cd "$NATIVE" && swift build -c release 2>&1 | tail -1)
  BIN="$NATIVE/.build/release/VerbinalCode"
fi
[[ -x "$BIN" ]] || { echo "release binary missing at $BIN" >&2; exit 1; }
echo "  architectures: $(lipo -archs "$BIN")"

echo "▸ assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/VerbinalCode"
cp Info.plist.template "$APP/Contents/Info.plist"
cp PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"

# Version — automatic, nothing to hand-edit here. The marketing version has ONE home, AppInfo.marketingVersion
# (the same constant unpackaged runs show in About). The build number is the git commit count, so every upload is
# higher than the last (BUILD_NUMBER=… overrides, e.g. after a history rewrite). The commit is stamped too, so a
# store build names the exact source it came from — which is why --mas refuses uncommitted changes.
VERSION="$(sed -nE 's/^[[:space:]]*static let marketingVersion = "([0-9]+(\.[0-9]+){0,2})".*/\1/p' "$NATIVE/Sources/VerbinalCode/App/AppInfo.swift")"
[[ -n "$VERSION" ]] || { echo "✗ could not read AppInfo.marketingVersion" >&2; exit 1; }
BUILD="${BUILD_NUMBER:-$(git -C "$NATIVE" rev-list --count HEAD)}"
[[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "✗ build number '$BUILD' must be a whole number" >&2; exit 1; }
COMMIT="$(git -C "$NATIVE" rev-parse --short=10 HEAD)"
if [[ -n "$(git -C "$NATIVE" status --porcelain)" ]]; then
  if $MAS && [[ "${ALLOW_DIRTY:-0}" != "1" ]]; then
    echo "✗ --mas with uncommitted changes: commit first, so build $BUILD names its exact source (or ALLOW_DIRTY=1)" >&2; exit 1
  fi
  COMMIT="$COMMIT-dirty"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" \
  -c "Add :VerbinalGitCommit string $COMMIT" "$APP/Contents/Info.plist"
echo "  version $VERSION (build $BUILD) from $COMMIT"

# The app icon, generated from the ONE source (AppIcon.appiconset) at every build — never a stale binary blob:
#   • VerbinalCode.icns via iconutil, which packs every size including ic10 (512@2x = 1024 px); App Store upload
#     rejects an icns without it (ITMS-90236), and the committed one once lacked it;
#   • Assets.car via actool — the compiled catalog CFBundleIconName=AppIcon refers to, as an Xcode build ships.
ICONWORK="$(mktemp -d)"
cp -R AppIcon.appiconset "$ICONWORK/VerbinalCode.iconset"
rm -f "$ICONWORK/VerbinalCode.iconset/Contents.json" "$ICONWORK/VerbinalCode.iconset/icon_1024x1024.png"
iconutil -c icns "$ICONWORK/VerbinalCode.iconset" -o "$APP/Contents/Resources/VerbinalCode.icns"
mkdir -p "$ICONWORK/Assets.xcassets" && cp -R AppIcon.appiconset "$ICONWORK/Assets.xcassets/AppIcon.appiconset"
xcrun actool --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
  --app-icon AppIcon --output-partial-info-plist "$ICONWORK/partial.plist" "$ICONWORK/Assets.xcassets" >/dev/null
rm -rf "$ICONWORK"
ICNS_TYPES="$(python3 -c 'import struct,sys
d=open(sys.argv[1],"rb").read(); i=8; t=[]
while i < len(d): t.append(d[i:i+4].decode()); i += struct.unpack(">I", d[i+4:i+8])[0]
print(" ".join(t))' "$APP/Contents/Resources/VerbinalCode.icns")"
[[ " $ICNS_TYPES " == *" ic10 "* ]] || { echo "✗ VerbinalCode.icns lacks ic10 (the 1024 px image): $ICNS_TYPES" >&2; exit 1; }
[[ -f "$APP/Contents/Resources/Assets.car" ]] || { echo "✗ actool produced no Assets.car" >&2; exit 1; }

# Toolchain stamps App Store Connect's ingest validation expects (what an Xcode archive writes). A missing or
# made-up value risks "invalid toolchain" rejections, so for --mas every value must come from the real toolchain.
PLIST="$APP/Contents/Info.plist"
SDKV="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
SDKB="$(xcrun --sdk macosx --show-sdk-build-version 2>/dev/null || true)"
XCV="$(xcodebuild -version 2>/dev/null | head -1 | awk '{print $2}')"           # e.g. 26.1 / 16.4.1
XCB="$(xcodebuild -version 2>/dev/null | sed -n 2p | awk '{print $3}')"          # e.g. 17B100
if [[ -z "$SDKV" || -z "$SDKB" || -z "$XCV" || -z "$XCB" ]]; then
  $MAS && { echo "✗ --mas needs a full Xcode toolchain (xcodebuild + macOS SDK) for the DT* stamps" >&2; exit 1; }
  echo "  ⚠ no full Xcode toolchain found — DT* stamps skipped (fine for local testing only)"
else
  IFS=. read -r XMAJ XMIN XPATCH <<< "$XCV"
  DTXCODE="$(printf '%d%d%d' "$XMAJ" "${XMIN:-0}" "${XPATCH:-0}")"; (( ${#DTXCODE} < 4 )) && DTXCODE="0$DTXCODE"
  for kv in "DTPlatformName string macosx" "DTPlatformVersion string $SDKV" "DTPlatformBuild string $SDKB" \
            "DTSDKName string macosx$SDKV" "DTSDKBuild string $SDKB" "DTXcode string $DTXCODE" \
            "DTXcodeBuild string $XCB" "DTCompiler string com.apple.compilers.llvm.clang.1_0" \
            "BuildMachineOSBuild string $(sw_vers -buildVersion)"; do
    /usr/libexec/PlistBuddy -c "Add :$kv" "$PLIST" 2>/dev/null || true
  done
  echo "  toolchain stamps: Xcode $XCV ($XCB), macOS SDK $SDKV ($SDKB)"
fi
if [[ -n "${PROFILE:-}" ]]; then
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
fi

echo "▸ signing…"
IDENTITY="${IDENTITY:--}"   # "-" = ad-hoc (sandbox still enforced — the honest local test build)
ENTITLEMENTS="$NATIVE/VerbinalCode.entitlements"
if $MAS; then
  # A store build's signature must carry its identity: com.apple.application-identifier (TEAM.bundle-id) and
  # com.apple.developer.team-identifier, matching the provisioning profile — without them TestFlight/App Store
  # ingest refuses the build (ITMS-90886). The team comes from TEAM_ID, or the "(TEAMID)" in the identity name.
  [[ -n "${PROFILE:-}" ]] || { echo "✗ --mas needs PROFILE (the Mac App Store provisioning profile)" >&2; exit 1; }
  TEAM="${TEAM_ID:-$(sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p' <<< "$IDENTITY")}"
  [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || { echo "✗ --mas needs TEAM_ID (or an IDENTITY ending in '(TEAMID)')" >&2; exit 1; }
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
  GROUP="$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' "$ENTITLEMENTS")"
  [[ "$GROUP" == "$TEAM."* ]] || { echo "✗ App Group '$GROUP' must start with the team prefix '$TEAM.' (checklist item 1)" >&2; exit 1; }
  ENTITLEMENTS="$(mktemp -t verbinal-mas).entitlements"
  cp "$NATIVE/VerbinalCode.entitlements" "$ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM.$BUNDLE_ID" "$ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM" "$ENTITLEMENTS"
fi
codesign --force \
  --entitlements "$ENTITLEMENTS" \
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
