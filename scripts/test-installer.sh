#!/bin/sh
# Tests install-hooks.sh / uninstall-hooks.sh against scratch COPIES only (never ~/.claude).
# Cases from the round-1 audit: missing file, invalid JSON, empty file, top-level array, hooks as a
# non-list; plus a synthetic settings file with other hooks (idempotent install, exact uninstall)
# and, if present, a copy of the real settings.json (read-only source).
set -u
cd "$(dirname "$0")/.."
T=$(mktemp -d "${TMPDIR:-/tmp}/island-insttest.XXXXXX")
fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
inst()   { CLAUDE_SETTINGS="$1" CLAUDE_ISLAND_SUPPORT="$2" sh scripts/install-hooks.sh   >"$T/out" 2>"$T/err"; }
uninst() { CLAUDE_SETTINGS="$1" CLAUDE_ISLAND_SUPPORT="$2" sh scripts/uninstall-hooks.sh >"$T/out" 2>"$T/err"; }
canon()  { python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True))' "$1"; }

reject() {  # name, file-content-or-MISSING
  d="$T/$1"; mkdir -p "$d/sup"
  [ "$2" = MISSING ] || printf '%s' "$2" > "$d/settings.json"
  before=$( [ -f "$d/settings.json" ] && md5 -q "$d/settings.json" )
  if inst "$d/settings.json" "$d/sup"; then bad "$1: should fail"; else ok "$1: refused (exit $?)"; fi
  grep -q Traceback "$T/err" && bad "$1: traceback shown" || ok "$1: clear message: $(head -1 "$T/err" | cut -c1-90)"
  [ ! -e "$d/sup/bin/island-hook" ] && ok "$1: hook not copied" || bad "$1: hook copied"
  ls "$d" | grep -q backup && bad "$1: backup made" || ok "$1: no backup / no new file"
  if [ "$2" = MISSING ]; then [ ! -e "$d/settings.json" ] && ok "$1: settings not created" || bad "$1: settings created"
  else [ "$(md5 -q "$d/settings.json")" = "$before" ] && ok "$1: settings unchanged" || bad "$1: settings changed"; fi
}
echo "refusals"
reject missing MISSING
reject invalid '{"hooks": '
reject emptyfile ''
reject array '[1,2]'
reject hooksdict '{"hooks": {"Stop": {"type": "command"}}}'

echo "synthetic settings with other hooks"
d="$T/synthetic"; mkdir -p "$d/sup"
cat > "$d/settings.json" <<'J'
{"model": "x", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}],
 "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "lint.sh"}]}]}}
J
orig=$(canon "$d/settings.json")
inst "$d/settings.json" "$d/sup" && ok "install" || bad "install: $(cat "$T/err")"
one=$(canon "$d/settings.json")
nb=$(ls "$d" | grep -c claude-island-backup)
inst "$d/settings.json" "$d/sup" && [ "$(canon "$d/settings.json")" = "$one" ] && ok "second install changes nothing" || bad "not idempotent"
[ "$(ls "$d" | grep -c claude-island-backup)" = "$nb" ] && ok "second install: no new backup" || bad "second install wrote a backup"
n=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sum("island-hook" in h.get("command","") for v in d["hooks"].values() for e in v for h in e.get("hooks",[])))' "$d/settings.json")
[ "$n" = 10 ] && ok "10 island hooks (one per event)" || bad "island hooks: $n"
a=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print([(e.get("matcher"), h.get("timeout")) for e in d["hooks"]["PermissionRequest"] for h in e.get("hooks",[]) if "island-answer" in h.get("command","")])' "$d/settings.json")
[ "$a" = "[('AskUserQuestion', 600)]" ] && ok "answer hook: PermissionRequest, matcher AskUserQuestion, timeout 600" || bad "answer hook entry: $a"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); s=json.dumps(d); assert "say done" in s and "lint.sh" in s' "$d/settings.json" && ok "other hooks kept" || bad "other hooks lost"
[ -x "$d/sup/bin/island-hook" ] && [ -x "$d/sup/bin/island-answer" ] && ok "hooks copied + executable" || bad "hook missing"
uninst "$d/settings.json" "$d/sup" && [ "$(canon "$d/settings.json")" = "$orig" ] && ok "uninstall restores original" || bad "uninstall differs"
[ ! -e "$d/sup/bin/island-hook" ] && [ ! -e "$d/sup/bin/island-answer" ] && ok "hook copies removed" || bad "hook copy left"

echo "formatting preserved (no trailing newline, 4-space indent, non-ASCII)"
d="$T/format"; mkdir -p "$d/sup"
printf '{\n    "model": "caf\303\251",\n    "hooks": {\n        "Stop": []\n    }\n}' > "$d/settings.json"
b=$(md5 -q "$d/settings.json")
inst "$d/settings.json" "$d/sup" || bad "install: $(cat "$T/err")"
tail -c 1 "$d/settings.json" | od -c | grep -q '\\n' && bad "install added a trailing newline" || ok "install kept: no trailing newline"
sed -n 2p "$d/settings.json" | grep -q '^    "' && ok "install kept 4-space indent" || bad "indent changed"
uninst "$d/settings.json" "$d/sup" && [ "$(md5 -q "$d/settings.json")" = "$b" ] && ok "round trip byte-identical" || bad "round trip differs"
printf '{"a": 1}\n' > "$d/settings.json"
inst "$d/settings.json" "$d/sup"
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["user_added"]=True; open(p,"w").write(json.dumps(d))' "$d/settings.json"
uninst "$d/settings.json" "$d/sup"
[ "$(canon "$d/settings.json")" = '{"a": 1, "user_added": true}' ] && ok "edits made while installed survive uninstall" || bad "edits lost: $(cat "$d/settings.json")"

if [ -f "$HOME/.claude/settings.json" ]; then
  echo "copy of the real settings.json"
  d="$T/realcopy"; mkdir -p "$d/sup"; cp "$HOME/.claude/settings.json" "$d/settings.json"
  if grep -q 'bin/island-hook' "$d/settings.json"; then
    # Hooks are installed for real. An install from an older version may lack newer events
    # (e.g. PostToolUseFailure): re-installing adds only those; after that, installing again must
    # change nothing. Then strip them (copy only) so the round trip below starts without them.
    had=$(grep -o 'bin/island-hook' "$d/settings.json" | wc -l | tr -d ' ')
    inst "$d/settings.json" "$d/sup"; now=$(grep -o 'bin/island-hook' "$d/settings.json" | wc -l | tr -d ' ')
    [ "$now" = 10 ] && ok "upgrade: $had -> 10 island hooks ($(tr '\n' ' ' < "$T/out"))" || bad "upgrade left $now island hooks"
    [ "$(grep -o 'bin/island-answer' "$d/settings.json" | wc -l | tr -d ' ')" = 1 ] && ok "upgrade: answer hook added once" || bad "upgrade: answer hook count"
    b=$(md5 -q "$d/settings.json")
    inst "$d/settings.json" "$d/sup" && [ "$(md5 -q "$d/settings.json")" = "$b" ] \
      && ok "already installed: install is a byte-identical no-op" || bad "re-install changed the file"
    rm -f "$d/sup/install-manifest.json"
    uninst "$d/settings.json" "$d/sup"
    grep -q 'bin/island-hook\|bin/island-answer' "$d/settings.json" && bad "strip left island hooks" || ok "uninstall strips every island hook"
  fi
  b=$(md5 -q "$d/settings.json")
  inst "$d/settings.json" "$d/sup" && uninst "$d/settings.json" "$d/sup" && [ "$(md5 -q "$d/settings.json")" = "$b" ] \
    && ok "install + uninstall is byte-identical" || bad "real copy round trip differs"
fi
# The app's own installer (Swift port, used by the Connect button) must write the same bytes as
# hooks_config.py, and each must cleanly undo the other. Uses the built binary in CLI mode (no UI).
APPBIN=""
for b in "build/Claude Island.app/Contents/MacOS/ClaudeIsland" ".build/release/ClaudeIsland"; do
  [ -x "$b" ] && { APPBIN="$b"; break; }
done
if [ -z "$APPBIN" ]; then
  bad "app binary not built (run scripts/build-app.sh): Swift installer not checked"
else
  echo "in-app installer (Swift) vs hooks_config.py"
  sinst()   { "$APPBIN" --hooks install "$1" "$2" hooks/island-hook >"$T/out" 2>"$T/err"; }
  suninst() { "$APPBIN" --hooks uninstall "$1" "$2" >"$T/out" 2>"$T/err"; }
  cross() {  # name, path of a settings file to start from
    d="$T/x-$1"; mkdir -p "$d/py/sup" "$d/sw/sup" "$d/mix/sup"
    cp "$2" "$d/py/settings.json"; cp "$2" "$d/sw/settings.json"; cp "$2" "$d/mix/settings.json"
    b=$(md5 -q "$2")
    # same support path string in both, so the hook command is identical
    inst "$d/py/settings.json" "$d/sup" && cp "$d/py/settings.json" "$d/py.out"
    uninst "$d/py/settings.json" "$d/sup"
    sinst "$d/sw/settings.json" "$d/sup" || bad "$1: swift install: $(cat "$T/err")"
    cmp -s "$d/py.out" "$d/sw/settings.json" && ok "$1: same bytes as the python installer" || bad "$1: swift output differs from python"
    nb=$(ls "$d/sw" | grep -c claude-island-backup)
    sinst "$d/sw/settings.json" "$d/sup" && cmp -s "$d/py.out" "$d/sw/settings.json" && ok "$1: swift re-install is a no-op" || bad "$1: swift not idempotent"
    [ "$(ls "$d/sw" | grep -c claude-island-backup)" = "$nb" ] && ok "$1: swift re-install writes no backup" || bad "$1: swift re-install wrote a backup"
    [ "$("$APPBIN" --hooks status "$d/sw/settings.json" "$d/sup")" = connected ] && ok "$1: status connected" || bad "$1: status not connected"
    uninst "$d/sw/settings.json" "$d/sup"   # python undoes swift
    [ "$(md5 -q "$d/sw/settings.json")" = "$b" ] && ok "$1: python uninstall restores swift install" || bad "$1: python could not undo swift"
    inst "$d/mix/settings.json" "$d/sup"; suninst "$d/mix/settings.json" "$d/sup"   # swift undoes python
    [ "$(md5 -q "$d/mix/settings.json")" = "$b" ] && ok "$1: swift uninstall restores python install" || bad "$1: swift could not undo python"
    [ "$("$APPBIN" --hooks status "$d/mix/settings.json" "$d/sup")" = notConnected ] && ok "$1: status not connected after" || bad "$1: status after uninstall"
  }
  printf '{"model": "x", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}],\n "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "lint.sh"}]}]}}\n' > "$T/s1.json"
  cross synthetic "$T/s1.json"
  printf '{\n    "model": "caf\303\251",\n    "hooks": {\n        "Stop": []\n    }\n}' > "$T/s2.json"
  cross format "$T/s2.json"
  printf '{}' > "$T/s3.json"
  cross empty-object "$T/s3.json"
  if [ -f "$HOME/.claude/settings.json" ]; then
    cp "$HOME/.claude/settings.json" "$T/s4.json"
    if grep -q 'bin/island-hook' "$T/s4.json"; then   # strip the real install from the copy first
      mkdir -p "$T/strip"; rm -f "$T/strip/install-manifest.json"; uninst "$T/s4.json" "$T/strip"
    fi
    cross real-copy "$T/s4.json"
  fi
  for c in missing invalid emptyfile array hooksdict; do
    d="$T/$c"; mkdir -p "$d/sw"
    if sinst "$d/settings.json" "$d/sw"; then bad "$c: swift should refuse"; else ok "$c: swift refused: $(head -1 "$T/err" | cut -c1-70)"; fi
    [ ! -e "$d/sw/bin/island-hook" ] && ok "$c: swift copied no hook" || bad "$c: swift copied the hook"
  done
fi

rm -rf "$T"
[ $fail = 0 ] && echo PASS || echo FAILED
exit $fail
