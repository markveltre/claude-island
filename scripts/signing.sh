# Sourced by build-app.sh, release.sh and scripts/test-signing.sh. Picks the code signing identity:
#   public builds (CLAUDE_ISLAND_PUBLIC=1): always the release certificate "Mark Veltre Apps", a
#     self-signed code-signing certificate in the owner's login Keychain (name only, no email). Its
#     designated requirement (bundle id + certificate leaf hash) is the same for every release, so
#     macOS keeps Focus / Automation / Accessibility grants across updates from 1.0.4 on.
#   local builds:
#     1. $CLAUDE_ISLAND_SIGN_ID if set (a certificate SHA-1 or name; "-" = ad-hoc)
#     2. CLAUDE_ISLAND_SIGN_ID=... in scripts/local.env (gitignored; your own development identity)
#     3. "-" (ad-hoc), what a fresh clone builds
# A development identity's certificate name can contain personal data and must never ship.
CLAUDE_ISLAND_PUBLIC_SIGN_ID="Mark Veltre Apps"
# SHA-1 of the release certificate. Public, not a secret: it is in every released app's signature.
CLAUDE_ISLAND_PUBLIC_CERT_SHA1="5354f6ac071981f31cdc33903e6efc25194efc01"
CLAUDE_ISLAND_BUNDLE_ID="com.markveltre.ClaudeIsland"

claude_island_sign_id() {
  if [ "${CLAUDE_ISLAND_PUBLIC:-0}" = "1" ]; then echo "$CLAUDE_ISLAND_PUBLIC_SIGN_ID"; return 0; fi
  if [ -n "${CLAUDE_ISLAND_SIGN_ID:-}" ]; then echo "$CLAUDE_ISLAND_SIGN_ID"; return 0; fi
  _ci_env="${CLAUDE_ISLAND_LOCAL_ENV:-${ROOT:-.}/scripts/local.env}"
  if [ -f "$_ci_env" ]; then
    _ci_v=$(sed -n 's/^[[:space:]]*\(export[[:space:]]*\)\{0,1\}CLAUDE_ISLAND_SIGN_ID[[:space:]]*=[[:space:]]*//p' "$_ci_env" \
      | tail -n 1 | tr -d "\"'\r" | sed 's/[[:space:]]*$//')
    if [ -n "$_ci_v" ]; then echo "$_ci_v"; return 0; fi
  fi
  echo "-"
}

# The designated requirement every public release must have (the same across releases).
claude_island_public_requirement() {
  echo "designated => identifier \"$CLAUDE_ISLAND_BUNDLE_ID\" and certificate leaf = H\"$CLAUDE_ISLAND_PUBLIC_CERT_SHA1\""
}

# Checks a built public app's signature: signed by the release certificate only (one Authority, no
# Apple Development / personal identity, no team), with the expected designated requirement.
# Prints one "ok"/"FAIL" line per check; returns non-zero on any failure.
claude_island_check_public_signature() {
  _ci_app="$1"; _ci_fail=0
  _ci_info=$(codesign -dvv "$_ci_app" 2>&1)
  _ci_auth=$(printf '%s\n' "$_ci_info" | sed -n 's/^Authority=//p')
  if [ "$_ci_auth" = "$CLAUDE_ISLAND_PUBLIC_SIGN_ID" ]; then echo "  ok   Authority=$_ci_auth (only)"
  else echo "  FAIL Authority: '$(printf '%s' "$_ci_auth" | tr '\n' '|')', want '$CLAUDE_ISLAND_PUBLIC_SIGN_ID'"; _ci_fail=1; fi
  if printf '%s\n' "$_ci_info" | grep -q '^TeamIdentifier=not set$'; then echo "  ok   no team identifier"
  else echo "  FAIL team identifier set: $(printf '%s\n' "$_ci_info" | grep '^TeamIdentifier')"; _ci_fail=1; fi
  if printf '%s\n' "$_ci_info" | grep -qiE 'Apple Development|Developer ID|@'; then
    echo "  FAIL a personal / Apple identity in the signature"; _ci_fail=1
  else echo "  ok   no personal identity in the signature"; fi
  _ci_dr=$(codesign -d -r- "$_ci_app" 2>/dev/null | grep '^designated')
  if [ "$_ci_dr" = "$(claude_island_public_requirement)" ]; then echo "  ok   designated requirement = identifier + release certificate leaf"
  else echo "  FAIL designated requirement: '$_ci_dr'"; _ci_fail=1; fi
  if codesign --verify --strict -R="$(claude_island_public_requirement | sed 's/^designated => //')" "$_ci_app" 2>/dev/null; then
    echo "  ok   satisfies the release requirement"
  else echo "  FAIL does not satisfy the release requirement"; _ci_fail=1; fi
  return $_ci_fail
}
