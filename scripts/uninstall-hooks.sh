#!/bin/sh
# Removes exactly the hook entries install-hooks.sh added (matched by the ClaudeIsland/bin/island-hook
# and bin/island-answer commands), plus any empty containers install created. Backs settings.json up first.
set -eu
cd "$(dirname "$0")/.."
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
SUPPORT="${CLAUDE_ISLAND_SUPPORT:-$HOME/Library/Application Support/ClaudeIsland}"

# Backs up, unmerges, verifies (does nothing if there is no settings file).
python3 scripts/hooks_config.py uninstall "$SETTINGS" "$SUPPORT/install-manifest.json"
rm -f "$SUPPORT/bin/island-hook" "$SUPPORT/bin/island-answer"
rmdir "$SUPPORT/bin" 2>/dev/null || true
echo "done."
