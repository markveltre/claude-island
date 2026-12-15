#!/bin/sh
# End-to-end check of answering from the island, headless (manual: makes one small `claude -p` call).
#   * scratch everything: support dir, settings file, working folder under $TMPDIR; the real
#     ~/.claude/settings.json hooks are not loaded (--setting-sources project, no project settings)
#   * a stand-in "app" (a tiny program named ClaudeIsland) makes hooks/island-answer think the island runs
#   * `ClaudeIsland --answer-once` answers with the app's own code (AnswerRequest / AnswerDraft) - no UI
#   * Claude runs as an SDK host that never answers its own question card, so only the island can
# Passes if Claude's final reply names the options the stand-in picked.
# Usage: scripts/answer-e2e.sh [option number, default 3]
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)
N="${1:-3}"
BIN="$ROOT/.build/debug/ClaudeIsland"
[ -x "$BIN" ] || swift build --product ClaudeIsland >/dev/null
T=$(mktemp -d "${TMPDIR:-/tmp}/island-answer-e2e.XXXXXX")
trap 'kill $APP 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/support/requests" "$T/work" "$T/fake"
printf '#include <unistd.h>\nint main(void){for(;;)pause();}\n' > "$T/fake/app.c"
cc -o "$T/fake/ClaudeIsland" "$T/fake/app.c"
"$T/fake/ClaudeIsland" & APP=$!
echo "$APP" > "$T/support/app.pid"
cat > "$T/settings.json" <<J
{"hooks": {"PermissionRequest": [{"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "\"$ROOT/hooks/island-answer\"", "timeout": 600}]}]}}
J
"$BIN" --answer-once "$T/support" "$N" 180 > "$T/answer.txt" 2>&1 &
ANS=$!
PROMPT="Call the AskUserQuestion tool exactly once, with two questions in that one call: (1) 'Which fruit do you prefer?' header 'Fruit', single choice, options Apple, Banana, Cherry; (2) 'Which toppings do you want?' header 'Toppings', multiSelect true, options Cream, Nuts, Honey. Then reply with exactly one line: 'Fruit: <answer>; Toppings: <answer>'."
cd "$T/work"
CLAUDE_ISLAND_SUPPORT="$T/support" python3 - "$T/settings.json" "$PROMPT" > "$T/run.txt" <<'PY'
import json, subprocess, sys, time
settings, prompt = sys.argv[1], sys.argv[2]
cmd = ["claude", "-p", "--setting-sources", "project", "--settings", settings, "--input-format", "stream-json",
       "--output-format", "stream-json", "--verbose", "--permission-prompt-tool", "stdio", "--tools", "AskUserQuestion",
       "--model", "haiku", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence"]
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
p.stdin.write(json.dumps({"type": "user", "message": {"role": "user", "content": prompt}}) + "\n"); p.stdin.flush()
t0 = time.time()
for line in p.stdout:
    try: m = json.loads(line)
    except ValueError: continue
    if m.get("type") == "control_request":
        print(f"{time.time()-t0:6.1f}s Claude Code showed its own question card (the host never answers it)")
    if m.get("type") == "control_cancel_request":
        print(f"{time.time()-t0:6.1f}s Claude Code withdrew its card: the island answered")
    if m.get("type") == "user":
        for c in m["message"].get("content", []):
            if isinstance(c, dict) and c.get("type") == "tool_result":
                print(f"{time.time()-t0:6.1f}s tool result: {str(c.get('content'))[:300]}")
    if m.get("type") == "result":
        print(f"{time.time()-t0:6.1f}s RESULT: {m.get('result')}")
        break
p.stdin.close(); p.wait(timeout=30)
PY
wait $ANS || true
cat "$T/answer.txt" "$T/run.txt"
case "$N" in 1) F=Apple; P=Cream ;; 2) F=Banana; P=Nuts ;; *) F=Cherry; P=Honey ;; esac
if grep -q "RESULT: .*$F.*$P" "$T/run.txt" && [ -z "$(ls "$T/support/requests")" ]; then echo PASS; else echo FAILED; exit 1; fi
