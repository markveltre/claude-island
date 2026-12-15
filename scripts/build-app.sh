#!/bin/sh
# Builds build/Claude Island.app (release). No install, no login item.
#
# Signing (see scripts/signing.sh). Local builds: $CLAUDE_ISLAND_SIGN_ID, else scripts/local.env
# (gitignored), else ad-hoc. A real identity gives a stable code identity, so macOS remembers
# permissions such as Focus across rebuilds; it is used only if it is in the keychain, else the build
# falls back to ad-hoc.
#
# CLAUDE_ISLAND_PUBLIC=1 (scripts/release.sh): signed with the release certificate "Mark Veltre Apps"
# (required: the build fails without it) and marked as a public build (ClaudeIslandPublicBuild in
# Info.plist), the only kind that turns Sparkle auto-updates on. Local builds never auto-update, so
# they are never replaced by a public build.
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)
APP="$ROOT/build/Claude Island.app"
. "$ROOT/scripts/signing.sh"

if [ "${1:-}" = "--clean" ] || [ "${CLEAN:-0}" = "1" ]; then rm -rf .build build; fi

# Public builds are universal (Apple Silicon + Intel); local builds stay native (faster).
if [ "${CLAUDE_ISLAND_PUBLIC:-0}" = "1" ]; then set -- --arch arm64 --arch x86_64; else set --; fi
swift build -c release --product ClaudeIsland "$@"
BINDIR=$(swift build -c release --product ClaudeIsland "$@" --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BINDIR/ClaudeIsland" "$APP/Contents/MacOS/ClaudeIsland"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp hooks/island-hook "$APP/Contents/Resources/island-hook"
cp hooks/island-answer "$APP/Contents/Resources/island-answer"
chmod 755 "$APP/Contents/Resources/island-hook" "$APP/Contents/Resources/island-answer"
cp Resources/WhatsNew.json "$APP/Contents/Resources/WhatsNew.json"   # the what's-new card (offline)
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate with: swift scripts/make-icon.swift
# Sparkle (auto-updates). Not sandboxed, so its XPC services are not needed (Sparkle docs).
ditto "$BINDIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"

if [ "${CLAUDE_ISLAND_PUBLIC:-0}" = "1" ]; then
  /usr/libexec/PlistBuddy -c "Add :ClaudeIslandPublicBuild bool true" "$APP/Contents/Info.plist"
  # Drop debug-map entries and local symbols: they hold the build machine's source paths.
  strip -S -x "$APP/Contents/MacOS/ClaudeIsland"
  echo "public build: auto-updates on"
else
  echo "local build: auto-updates off"
fi

SIGN_ID=$(claude_island_sign_id)
FW="$APP/Contents/Frameworks/Sparkle.framework"
if [ "${CLAUDE_ISLAND_PUBLIC:-0}" = "1" ]; then
  # Self-signed, so not "valid" to find-identity -v (untrusted root); codesign can still use it.
  # No hardened runtime: a self-signed certificate has no team ID, so library validation would
  # reject Sparkle.framework (and nothing needs it without notarization), same as the ad-hoc releases.
  security find-identity -p codesigning | grep -qF -- "\"$SIGN_ID\"" \
    || { echo "error: release certificate \"$SIGN_ID\" not in the keychain; public builds are never ad-hoc" >&2; exit 1; }
  sign() { codesign --force --timestamp=none --sign "$SIGN_ID" "$@"; }
  echo "signing: release certificate"
elif [ "$SIGN_ID" != "-" ] && security find-identity -v -p codesigning | grep -qF -- "$SIGN_ID"; then
  # Inside out: Sparkle's helpers, the framework, then the app (hardened runtime; same identity, so
  # library validation accepts the framework).
  sign() { codesign --force --options runtime --timestamp=none --sign "$SIGN_ID" "$@"; }
  echo "signing: local development identity"
else
  [ "$SIGN_ID" = "-" ] || echo "warning: signing identity from CLAUDE_ISLAND_SIGN_ID / scripts/local.env not in the keychain; signing ad-hoc" >&2
  sign() { codesign --force --timestamp=none --sign - "$@"; }
  echo "signing: ad-hoc"
fi
sign "$FW/Versions/B/Autoupdate"
sign "$FW/Versions/B/Updater.app"
sign "$FW"
sign --entitlements Resources/ClaudeIsland.entitlements "$APP"
codesign --verify --strict --deep "$APP"
echo "Built: $APP"
