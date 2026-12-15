#!/bin/sh
# Tests for the signing identity choice (scripts/signing.sh), the public-tree privacy rule (no
# certificate hash in tracked files except the release certificate's, which every release carries),
# and, when a public build exists (build/release/ClaudeIsland-*.zip from scripts/release.sh, or a
# public build/Claude Island.app), its signature: Authority "Mark Veltre Apps" and the expected
# designated requirement. Reads signatures only: no keychain access, no build.
set -u
cd "$(dirname "$0")/.."
ROOT=$(pwd)
. scripts/signing.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/island-signtest.XXXXXX")
fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
pick() { (unset CLAUDE_ISLAND_SIGN_ID CLAUDE_ISLAND_PUBLIC; eval "$1"; CLAUDE_ISLAND_LOCAL_ENV="$2" claude_island_sign_id); }
expect() { [ "$2" = "$3" ] && ok "$1" || bad "$1: got '$2', want '$3'"; }

echo "signing identity selection"
expect "no env, no local file -> ad-hoc" "$(pick : "$T/none.env")" "-"
printf 'CLAUDE_ISLAND_SIGN_ID=ABC123\n' > "$T/a.env"
expect "local file" "$(pick : "$T/a.env")" "ABC123"
printf '# comment\nexport CLAUDE_ISLAND_SIGN_ID="Apple Development"\r\n' > "$T/b.env"
expect "local file: export, quotes, CRLF, name with spaces" "$(pick : "$T/b.env")" "Apple Development"
printf 'CLAUDE_ISLAND_SIGN_ID=OLD\nCLAUDE_ISLAND_SIGN_ID=NEW\n' > "$T/c.env"
expect "local file: last line wins" "$(pick : "$T/c.env")" "NEW"
printf 'OTHER=1\n' > "$T/d.env"
expect "local file without the key -> ad-hoc" "$(pick : "$T/d.env")" "-"
expect "env beats local file" "$(pick 'CLAUDE_ISLAND_SIGN_ID=ENVID' "$T/a.env")" "ENVID"
expect "env '-' forces ad-hoc" "$(pick 'CLAUDE_ISLAND_SIGN_ID=-' "$T/a.env")" "-"
expect "public build: release certificate (no local file)" "$(pick 'CLAUDE_ISLAND_PUBLIC=1' "$T/none.env")" "Mark Veltre Apps"
expect "public build: release certificate, never the local identity" "$(pick 'CLAUDE_ISLAND_PUBLIC=1' "$T/a.env")" "Mark Veltre Apps"
expect "public build: release certificate, never the env identity" "$(pick 'CLAUDE_ISLAND_PUBLIC=1; CLAUDE_ISLAND_SIGN_ID=ENVID' "$T/a.env")" "Mark Veltre Apps"
expect "release requirement" "$(claude_island_public_requirement)" \
  'designated => identifier "com.markveltre.ClaudeIsland" and certificate leaf = H"5354f6ac071981f31cdc33903e6efc25194efc01"'
case "$CLAUDE_ISLAND_PUBLIC_SIGN_ID" in *@*|*"Apple Development"*|*"Developer ID"*) bad "release certificate name looks personal";; *) ok "release certificate name has no email / Apple identity";; esac

echo "privacy"
git check-ignore -q scripts/local.env && ok "scripts/local.env is gitignored" || bad "scripts/local.env is NOT ignored"
# Any case; Package.resolved holds git revisions; the release certificate's hash is allowed (public).
hits=$(git ls-files -z | xargs -0 grep -IoiE '\b[0-9a-f]{40}\b' 2>/dev/null | grep -v '^Package.resolved:' \
  | grep -viF ":$CLAUDE_ISLAND_PUBLIC_CERT_SHA1" | cut -d: -f1 | sort -u | tr '\n' ' ')
if [ -n "$hits" ]; then bad "a 40-hex (certificate SHA-1 like) string in tracked files: $hits"
else ok "no certificate hashes in tracked files (other than the public release certificate's)"; fi

echo "public build signature"
ZIP=$(ls -t build/release/ClaudeIsland-*.zip 2>/dev/null | head -1)
APP=
if [ -n "$ZIP" ]; then
  ditto -x -k "$ZIP" "$T/unzipped" && APP="$T/unzipped/Claude Island.app"; echo "  ($ZIP)"
elif [ "$(/usr/libexec/PlistBuddy -c 'Print :ClaudeIslandPublicBuild' 'build/Claude Island.app/Contents/Info.plist' 2>/dev/null)" = true ]; then
  APP="build/Claude Island.app"; echo "  (build/Claude Island.app)"
fi
if [ -n "$APP" ]; then
  out=$(claude_island_check_public_signature "$APP"); r=$?
  echo "$out"; [ $r = 0 ] || fail=1
else
  echo "  skip (no public build here; scripts/release.sh makes one)"
fi
rm -rf "$T"
[ $fail = 0 ] && echo PASS || echo FAILED
exit $fail
