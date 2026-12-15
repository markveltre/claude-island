#!/bin/sh
# Wires Claude Island into Claude Code hooks. Safe to run again (idempotent).
#  1. copies hooks/island-hook and hooks/island-answer to ~/Library/Application Support/ClaudeIsland/bin/
#  2. backs up settings.json to settings.json.claude-island-backup-<timestamp>
#  3. adds one hook entry per event (matcher "*" on tool events, timeout 2s), plus the answer hook
#     (PermissionRequest, matcher AskUserQuestion, timeout 600s), never touching others
# Overrides for testing: CLAUDE_SETTINGS=/path/settings.json  CLAUDE_ISLAND_SUPPORT=/path/dir
# Undo: scripts/uninstall-hooks.sh (or copy the backup back).
set -eu
cd "$(dirname "$0")/.."
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
SUPPORT="${CLAUDE_ISLAND_SUPPORT:-$HOME/Library/Application Support/ClaudeIsland}"
HOOK="$SUPPORT/bin/island-hook"

command -v python3 >/dev/null 2>&1 || { echo "install-hooks: python3 not found; nothing changed" >&2; exit 1; }
# Refuse before touching anything (missing / invalid settings: no hook copied, no backup).
python3 scripts/hooks_config.py check "$SETTINGS"

mkdir -p "$SUPPORT/bin"
cp hooks/island-hook "$HOOK"
cp hooks/island-answer "$SUPPORT/bin/island-answer"
chmod 755 "$HOOK" "$SUPPORT/bin/island-answer"

# Backs up, merges, verifies. Quoted path because it contains a space ("Application Support").
python3 scripts/hooks_config.py install "$SETTINGS" "\"$HOOK\"" "$SUPPORT/install-manifest.json"
echo "done. New Claude sessions pick the hooks up; running ones may need a restart."
