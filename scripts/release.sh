#!/bin/sh
# Builds a public release of Claude Island. Publishes NOTHING: it prints the git / gh commands to run.
#
#   scripts/release.sh 1.0.0
#
#  0. requires a Resources/WhatsNew.json entry for VERSION (the in-app "What's new" card); the release
#     notes and the appcast description are made from it
#  1. sets CFBundleShortVersionString = VERSION in Resources/Info.plist and bumps CFBundleVersion
#     (kept when re-running the same version)
#  2. builds the public variant: signed with the release certificate "Mark Veltre Apps" (stable
#     designated requirement, so macOS keeps permissions across updates), ClaudeIslandPublicBuild = YES
#  3. build/release/ClaudeIsland-VERSION.zip  (ditto -c -k --keepParent: what Sparkle downloads)
#     build/release/ClaudeIsland-VERSION.dmg  (drag to Applications: what people download)
#     build/release/RELEASE_NOTES-VERSION.md
#  4. EdDSA-signs the zip with Sparkle's sign_update and writes the item into appcast.xml
#  5. verifies the zip (unpacked copy): signature, Sparkle.framework, feed URL, public key, EdDSA
#
# Signing key: the login Keychain (account "claude-island", made by generate_keys), or a file with
# CLAUDE_ISLAND_SPARKLE_KEY_FILE=/path (the exported backup), which avoids a Keychain prompt.
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)
VERSION="${1:-}"
case "$VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "usage: scripts/release.sh MAJOR.MINOR.PATCH   (e.g. 1.0.0)" >&2; exit 2 ;;
esac
REPO="markveltre/claude-island"
TAG="v$VERSION"
OUT="$ROOT/build/release"
ZIP="$OUT/ClaudeIsland-$VERSION.zip"
DMG="$OUT/ClaudeIsland-$VERSION.dmg"
NOTES="$OUT/RELEASE_NOTES-$VERSION.md"
URL="https://github.com/$REPO/releases/download/$TAG/ClaudeIsland-$VERSION.zip"
NOTES_URL="https://github.com/$REPO/releases/tag/$TAG"
MIN_OS=14.0
PL=Resources/Info.plist
PB=/usr/libexec/PlistBuddy
DISCLAIMER="Unofficial. Not affiliated with or endorsed by Anthropic. Claude and the Claude mascot are Anthropic's."

# 0. what's new (before anything changes)
python3 scripts/whatsnew.py check "$VERSION" || exit 1

# 1. version
OLD_SHORT=$($PB -c "Print :CFBundleShortVersionString" $PL)
OLD_BUILD=$($PB -c "Print :CFBundleVersion" $PL)
if [ "$OLD_SHORT" = "$VERSION" ]; then BUILD=$OLD_BUILD; else BUILD=$((OLD_BUILD + 1)); fi
$PB -c "Set :CFBundleShortVersionString $VERSION" $PL
$PB -c "Set :CFBundleVersion $BUILD" $PL
echo "version $VERSION (build $BUILD)"

# 2. public build (scripts/signing.sh: always the release certificate, never a local identity)
CLAUDE_ISLAND_PUBLIC=1 CLEAN="${CLEAN:-1}" sh scripts/build-app.sh
APP="$ROOT/build/Claude Island.app"
SPARKLE_BIN=$(cd "$ROOT/.build/artifacts" && find "$(pwd)" -path '*Sparkle/bin' -type d | head -1)
[ -x "$SPARKLE_BIN/sign_update" ] || { echo "sign_update not found under .build/artifacts" >&2; exit 1; }

# 3. archives
rm -rf "$OUT"; mkdir -p "$OUT"
ditto -c -k --keepParent "$APP" "$ZIP"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/island-dmg.XXXXXX")
ditto "$APP" "$STAGE/Claude Island.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Claude Island" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"

cat > "$NOTES" <<EOF
# Claude Island $VERSION

Your Claude Code sessions, live in the MacBook notch.

$(python3 scripts/whatsnew.py markdown "$VERSION")

**Install:** download \`ClaudeIsland-$VERSION.dmg\`, drag Claude Island to Applications, then right-click it and choose **Open** the first time (the app is not notarized; on macOS 15 or later use System Settings > Privacy & Security > Open Anyway). Or run \`xattr -dr com.apple.quarantine "/Applications/Claude Island.app"\`.

After that, updates install by themselves: Claude Island downloads them in the background and installs one when you're away from the keyboard and no chat is busy (or when you quit it), then shows what's new. Prefer to be asked first? Turn off **Install Updates Automatically** in its menu. Updates are signed with an EdDSA key (Sparkle).

Requires macOS $MIN_OS or later.

> $DISCLAIMER
EOF

# 4. EdDSA signature + appcast
if [ -n "${CLAUDE_ISLAND_SPARKLE_KEY_FILE:-}" ]; then
  KEYOPT=--ed-key-file; KEYVAL="$CLAUDE_ISLAND_SPARKLE_KEY_FILE"
else
  KEYOPT=--account; KEYVAL=claude-island
fi
SIG_LINE=$("$SPARKLE_BIN/sign_update" "$KEYOPT" "$KEYVAL" "$ZIP")
SIG=$(printf '%s' "$SIG_LINE" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
LEN=$(stat -f %z "$ZIP")
[ -n "$SIG" ] || { echo "sign_update gave no signature: $SIG_LINE" >&2; exit 1; }
PUBDATE=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")
DESC=$(python3 scripts/whatsnew.py html "$VERSION")
python3 - "$ROOT/appcast.xml" "$VERSION" "$BUILD" "$PUBDATE" "$URL" "$LEN" "$SIG" "$MIN_OS" "$NOTES_URL" "$DESC" <<'PY'
import os, re, sys
path, version, build, pubdate, url, length, sig, minos, notes, desc = sys.argv[1:]
assert "]]>" not in desc
item = f"""    <item>
      <title>Version {version}</title>
      <pubDate>{pubdate}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{minos}</sparkle:minimumSystemVersion>
      <description><![CDATA[{desc}]]></description>
      <sparkle:fullReleaseNotesLink>{notes}</sparkle:fullReleaseNotesLink>
      <enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{sig}"/>
    </item>"""
old = open(path).read() if os.path.exists(path) else ""
items = [i for i in re.findall(r"    <item>.*?</item>", old, re.S)
         if f"<sparkle:shortVersionString>{version}</sparkle:shortVersionString>" not in i]
feed = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Claude Island</title>
    <link>https://github.com/markveltre/claude-island</link>
    <description>Updates for Claude Island (unofficial; not affiliated with Anthropic).</description>
    <language>en</language>
{chr(10).join([item] + items)}
  </channel>
</rss>
"""
open(path, "w").write(feed)
PY
echo "appcast.xml: $VERSION (build $BUILD), $LEN bytes"

# 5. verify what people will download
fail=0
chk() { if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; fail=1; fi; }
# One arch at a time: Xcode 27.3's lipo rejects "-verify_arch arm64 x86_64" even on a universal file.
universal() { lipo "$1" -verify_arch arm64 && lipo "$1" -verify_arch x86_64; }
V=$(mktemp -d "${TMPDIR:-/tmp}/island-verify.XXXXXX")
ditto -x -k "$ZIP" "$V"
VA="$V/Claude Island.app"
I="$VA/Contents/Info.plist"
echo "verify (unzipped copy)"
chk "codesign --verify --deep --strict" 'codesign --verify --deep --strict "$VA" 2>/dev/null'
. "$ROOT/scripts/signing.sh"
chk "signed with the release certificate (Authority, no team, designated requirement)" 'claude_island_check_public_signature "$VA" >"$V/sig.txt"; r=$?; sed "s/^/    /" "$V/sig.txt"; [ $r = 0 ]'
chk "Sparkle helpers signed with the release certificate" 'ok=1; for x in "$VA/Contents/Frameworks/Sparkle.framework" "$VA/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate" "$VA/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app"; do [ "$(codesign -dvv "$x" 2>&1 | sed -n "s/^Authority=//p")" = "$CLAUDE_ISLAND_PUBLIC_SIGN_ID" ] || ok=0; done; [ $ok = 1 ]'
chk "Sparkle.framework present" '[ -f "$VA/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" ]'
chk "Sparkle.framework signed" 'codesign --verify --strict "$VA/Contents/Frameworks/Sparkle.framework" 2>/dev/null'
chk "universal binary (arm64 + x86_64)" 'universal "$VA/Contents/MacOS/ClaudeIsland"'
chk "Sparkle.framework universal" 'universal "$VA/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"'
chk "binary finds Sparkle via rpath" 'otool -l "$VA/Contents/MacOS/ClaudeIsland" | grep -q "@executable_path/../Frameworks"'
chk "SUFeedURL" '[ "$($PB -c "Print :SUFeedURL" "$I")" = "https://raw.githubusercontent.com/$REPO/main/appcast.xml" ]'
chk "SUPublicEDKey" '[ -n "$($PB -c "Print :SUPublicEDKey" "$I" 2>/dev/null)" ]'
chk "public build flag (updates on)" '[ "$($PB -c "Print :ClaudeIslandPublicBuild" "$I" 2>/dev/null)" = true ]'
chk "version $VERSION ($BUILD)" '[ "$($PB -c "Print :CFBundleShortVersionString" "$I")" = "$VERSION" ] && [ "$($PB -c "Print :CFBundleVersion" "$I")" = "$BUILD" ]'
chk "WhatsNew.json bundled with a $VERSION entry" 'python3 -c "import json,sys; sys.exit(0 if any(v[\"version\"]==sys.argv[2] for v in json.load(open(sys.argv[1]))[\"versions\"]) else 1)" "$VA/Contents/Resources/WhatsNew.json" "$VERSION"'
chk "silent updates preset (SUAutomaticallyUpdate)" '[ "$($PB -c "Print :SUAutomaticallyUpdate" "$I" 2>/dev/null)" = true ]'
chk "bundled hooks + installer" '[ -x "$VA/Contents/Resources/island-hook" ] && [ -x "$VA/Contents/Resources/island-answer" ]'
chk "no home-folder paths in the bundle (binaries too)" '! grep -rlaF "$HOME/" "$VA" >/dev/null 2>&1'
chk "sign_update --verify" '"$SPARKLE_BIN/sign_update" "$KEYOPT" "$KEYVAL" --verify "$ZIP" "$SIG" >/dev/null 2>&1'
# What Sparkle does on the user's Mac: check the signature with the public key inside the app.
cat > "$V/edcheck.swift" <<'SW'
import CryptoKit
import Foundation
let a = CommandLine.arguments
guard let pk = Data(base64Encoded: a[1]), let sig = Data(base64Encoded: a[2]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pk),
      let data = FileManager.default.contents(atPath: a[3]) else { exit(1) }
exit(key.isValidSignature(sig, for: data) ? 0 : 1)
SW
chk "EdDSA signature matches the app's SUPublicEDKey" 'swift "$V/edcheck.swift" "$($PB -c "Print :SUPublicEDKey" "$I")" "$SIG" "$ZIP" 2>/dev/null'
chk "dmg checksum" 'hdiutil verify -quiet "$DMG"'
rm -rf "$V"
[ $fail = 0 ] || { echo "verification FAILED" >&2; exit 1; }

echo
ls -l "$OUT"
cat <<EOF

Nothing has been published. To release $TAG, after review:

  git add Resources/Info.plist appcast.xml && git commit -m "Release $VERSION"
  git tag $TAG
  git push origin HEAD:main --tags
  gh release create $TAG "$ZIP" "$DMG" --repo $REPO --title "Claude Island $VERSION" --notes-file "$NOTES"

The appcast must be on main (raw.githubusercontent.com) AFTER the release assets exist, or
running copies would see an update whose download 404s: push the appcast commit last if needed.
EOF
