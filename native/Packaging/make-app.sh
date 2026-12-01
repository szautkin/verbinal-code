#!/bin/bash
# Build the SANDBOXED Verbinal Code.app through the Xcode project — the very target Xcode archives for the App
# Store — signed ad hoc so it runs here and on CI without an Apple account, then prove it is what we ship.
#
#   ./make-app.sh               # → build/Verbinal Code.app (Apple silicon)
#   UNIVERSAL=1 ./make-app.sh   # arm64 + x86_64
#
# App Store builds are made in Xcode: open native/VerbinalCode.xcodeproj → Product ▸ Archive → Distribute App
# (see dev_info/appstore-readiness.md). Identity, version and signing live in the target's settings; the build
# number and commit are stamped automatically by the target's "Stamp build number + commit" phase.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Verbinal Code.app"
DD="build/DerivedData"
ARCHS_ARG=(); [[ "${UNIVERSAL:-0}" == "1" ]] && ARCHS_ARG=("ARCHS=arm64 x86_64")

echo "▸ building the VerbinalCode target (Release, ad-hoc signed)…"
xcodebuild -project ../VerbinalCode.xcodeproj -scheme VerbinalCode -configuration Release \
  -derivedDataPath "$DD" -destination 'generic/platform=macOS' \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  ${ARCHS_ARG[@]+"${ARCHS_ARG[@]}"} -quiet build
rm -rf "$APP"
ditto "$DD/Build/Products/Release/Verbinal Code.app" "$APP"

# TRUST NOTHING: prove the bundle is LAUNCHABLE, the signature wraps the real executable, and the sandbox
# entitlement is TRUE on the binary. (A missing CFBundleExecutable once produced an app that "verified" fine
# but could not launch and was never sandboxed.) Capture-then-match, never `| grep -q`: with pipefail, grep -q's
# early exit SIGPIPEs the producer and fails the pipeline even on a match.
PLIST="$APP/Contents/Info.plist"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null || true; }
EXEC_NAME="$(plist CFBundleExecutable "$PLIST")"
EXE="$APP/Contents/MacOS/$EXEC_NAME"
[[ -n "$EXEC_NAME" && -x "$EXE" ]] || { echo "✗ CFBundleExecutable '$EXEC_NAME' is not an executable in Contents/MacOS" >&2; exit 1; }
codesign --verify --strict "$APP"
SIGN_INFO="$(codesign -dvv "$APP" 2>&1)"
[[ "$SIGN_INFO" == *"Executable="*"Contents/MacOS/$EXEC_NAME"* ]] || { echo "✗ signature did not wrap $EXEC_NAME" >&2; exit 1; }
ENT_PLIST="$(mktemp -t verbinal-ent).plist"
codesign -d --entitlements "$ENT_PLIST" --xml "$EXE" 2>/dev/null || true
SANDBOX="$(plist com.apple.security.app-sandbox "$ENT_PLIST")"
GROUP="$(plist com.apple.security.application-groups:0 "$ENT_PLIST")"
rm -f "$ENT_PLIST"
[[ "$SANDBOX" == "true" ]] || { echo "✗ app-sandbox entitlement is '$SANDBOX' (must be true) on the binary" >&2; exit 1; }
[[ -n "$GROUP" ]] || { echo "✗ the App Group entitlement is missing (the MCP bridge needs it)" >&2; exit 1; }

# The icon lives in Assets.car (CFBundleIconName = AppIcon), which must hold every size up to 1024 px — the
# App Store's required 512@2x. actool's AppIcon.icns beside it carries only the small sizes; that is normal
# for Xcode builds (the shipped Verbinal app's Xcode 27 archives are identical), so it is not what we check.
CAR="$APP/Contents/Resources/Assets.car"
[[ -f "$CAR" && -f "$APP/Contents/Resources/$(plist CFBundleIconFile "$PLIST").icns" ]] \
  || { echo "✗ the compiled icon (Assets.car + AppIcon.icns) is missing" >&2; exit 1; }
ICON_WIDTHS="$(xcrun assetutil --info "$CAR" 2>/dev/null | python3 -c 'import json,sys
print(" ".join(str(w) for w in sorted({r.get("PixelWidth") for r in json.load(sys.stdin) if r.get("Name") == "AppIcon" and r.get("PixelWidth")})))')"
[[ " $ICON_WIDTHS " == *" 1024 "* ]] || { echo "✗ Assets.car has no 1024 px AppIcon (has: $ICON_WIDTHS)" >&2; exit 1; }
[[ -f "$APP/Contents/Resources/PrivacyInfo.xcprivacy" ]] || { echo "✗ no privacy manifest in Resources" >&2; exit 1; }

# The version the About panel shows: MARKETING_VERSION + the automatic build number + the commit.
VERSION="$(plist CFBundleShortVersionString "$PLIST")"; BUILD="$(plist CFBundleVersion "$PLIST")"
COMMIT="$(plist VerbinalGitCommit "$PLIST")"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "✗ version '$VERSION' is not 1–3 dot-separated numbers" >&2; exit 1; }
[[ "$BUILD" =~ ^[0-9]+$ && -n "$COMMIT" ]] || { echo "✗ build number/commit not stamped ('$BUILD', '$COMMIT')" >&2; exit 1; }

# Shipped binary links zero tree-sitter (it is a test-only dependency of ParserKit).
SYMS="$(nm -a "$EXE" 2>/dev/null || true)"
if [[ "$SYMS" =~ ts_parser|ts_tree|tree_sitter|SwiftTreeSitter ]]; then
  echo "✗ tree-sitter symbols linked into the app (must be test-only)" >&2; exit 1
fi

echo "  $(plist CFBundleName "$PLIST") $VERSION (build $BUILD) from $COMMIT · $(plist CFBundleIdentifier "$PLIST")"
echo "  $(lipo -archs "$EXE") · app-sandbox=true · App Group $GROUP · icon up to 1024 px ✓ · privacy manifest ✓"
echo "✓ done: $APP"
