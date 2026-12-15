#!/usr/bin/env python3
"""Merge / unmerge Claude Island's hook entries in a Claude Code settings.json.

  hooks_config.py check     <settings.json>
  hooks_config.py install   <settings.json> <hook-command> <manifest.json>
  hooks_config.py uninstall <settings.json> <manifest.json>

check: exit 1 with a one-line reason (no traceback) unless the file exists and is a JSON object
whose "hooks" (if any) maps event names to lists. install/uninstall run the same check, back the
file up to <settings>.claude-island-backup-<time>-<pid>, change it, and verify the result parses.

Our entries are recognised by MARKER in the command string, so we never touch anyone else's hooks.
The manifest records which containers ("hooks" key, per-event lists) we created, so uninstall can
remove exactly what install added and nothing more.

install also adds the answer hook (hooks/island-answer, copied next to island-hook): one
PermissionRequest entry with matcher "AskUserQuestion" and a 600 s timeout. Its command is the
status hook's command with island-hook replaced by island-answer.
"""
import json, os, shutil, sys, tempfile, time

MARKER = "/bin/island-hook\""  # our command is always the quoted path ".../bin/island-hook"
EVENTS = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
          "Notification", "PermissionRequest", "Stop", "SubagentStop", "SessionEnd"]
TOOL_EVENTS = {"PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"}
TIMEOUT_S = 2
ANSWER_MARKER = "/bin/island-answer\""
ANSWER_EVENT = "PermissionRequest"
ANSWER_MATCHER = "AskUserQuestion"
ANSWER_TIMEOUT_S = 600


def read_text(path):
    if not os.path.exists(path):
        return ""
    with open(path, encoding="utf-8") as f:
        return f.read()


def load(path):
    text = read_text(path)
    return json.loads(text) if text.strip() else {}


def style_of(text):
    """Indent and trailing newline of an existing file, so our writes keep its formatting."""
    indent = 2
    for line in text.splitlines()[1:]:
        stripped = line.lstrip(" ")
        if stripped and len(stripped) < len(line):
            indent = len(line) - len(stripped)
            break
    return indent, (text.endswith("\n") if text else True)


def write_text(path, text):
    d = os.path.dirname(os.path.abspath(path))
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".settings-", suffix=".tmp")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)
    if os.path.exists(path):
        os.chmod(tmp, os.stat(path).st_mode & 0o777)
    os.replace(tmp, path)


def save(path, data, like=None):
    indent, newline = style_of(read_text(path) if like is None else like)
    write_text(path, json.dumps(data, indent=indent, ensure_ascii=False) + ("\n" if newline else ""))


class Refused(Exception):
    pass


def check(path):
    """Usable settings file, or Refused with a human-readable reason. Returns the original text."""
    if not os.path.isfile(path):
        raise Refused(f"{path} does not exist. Start Claude Code once (it creates the file), then run this again. Nothing changed.")
    text = read_text(path)
    try:
        d = json.loads(text)
    except ValueError as e:
        raise Refused(f"{path} is not valid JSON ({e}); not touching it. Nothing changed.")
    hooks = d.get("hooks", {}) if isinstance(d, dict) else None
    if not isinstance(hooks, dict) or not all(isinstance(v, list) for v in hooks.values()):
        raise Refused(f'{path} is not a JSON object with a usable "hooks" table; not touching it. Nothing changed.')
    return text


def backup(path):
    base = f"{path}.claude-island-backup-{time.strftime('%Y%m%d-%H%M%S')}-{os.getpid()}"
    dest, n = base, 2
    while os.path.exists(dest):  # never overwrite an earlier backup
        dest, n = f"{base}-{n}", n + 1
    shutil.copy2(path, dest)
    print(f"backup: {dest}")
    return dest


def verify(path, dest):
    try:
        json.loads(read_text(path))
    except ValueError:
        raise Refused(f'result is not valid JSON - restore with: cp "{dest}" "{path}"')


def ours(hook):
    """Either of our hooks (status or answer)."""
    c = str(hook.get("command", "")) if isinstance(hook, dict) else ""
    return MARKER in c or ANSWER_MARKER in c


def group_has(group, marker):
    return any(isinstance(h, dict) and marker in str(h.get("command", "")) for h in group.get("hooks", []))


def answer_command(command):
    """The answer hook's command: the status hook's path with island-hook -> island-answer."""
    assert command.endswith(MARKER), command
    return command[: -len(MARKER)] + ANSWER_MARKER


def install(settings_path, command, manifest_path):
    original = check(settings_path)
    s = json.loads(original)
    had_manifest = os.path.exists(manifest_path)
    manifest = load(manifest_path) if had_manifest else {"created_hooks_key": False, "created_events": []}
    # Exact bytes from before the first install: uninstall writes them back verbatim when the
    # unmerged settings equal them, so an untouched file round-trips byte-identically.
    manifest.setdefault("original_text", original)
    if "hooks" not in s:
        s["hooks"] = {}
        manifest["created_hooks_key"] = True
    hooks = s["hooks"]
    added = []
    for ev in EVENTS:
        groups = hooks.get(ev)
        if groups is None:
            groups = hooks[ev] = []
            if ev not in manifest["created_events"]:
                manifest["created_events"].append(ev)
        if any(group_has(g, MARKER) for g in groups):
            continue  # already installed: idempotent
        group = {"hooks": [{"type": "command", "command": command, "timeout": TIMEOUT_S}]}
        if ev in TOOL_EVENTS:
            group = {"matcher": "*", **group}
        groups.append(group)
        added.append(ev)
    permission = hooks[ANSWER_EVENT]  # exists: the loop above made it
    if not any(group_has(g, ANSWER_MARKER) for g in permission):
        permission.append({"matcher": ANSWER_MATCHER, "hooks": [
            {"type": "command", "command": answer_command(command), "timeout": ANSWER_TIMEOUT_S}]})
        added.append(f"answers ({ANSWER_EVENT} {ANSWER_MATCHER})")
    if not added:  # already installed: leave settings.json (and its backups) alone
        if not had_manifest:
            save(manifest_path, manifest, like="")
        print("added hooks for: nothing (already installed)")
        return
    dest = backup(settings_path)
    save(settings_path, s)
    verify(settings_path, dest)
    save(manifest_path, manifest, like="")
    print("added hooks for: " + (", ".join(added) if added else "nothing (already installed)"))


def uninstall(settings_path, manifest_path):
    if not os.path.isfile(settings_path):
        print("no settings file: nothing to remove")
        return
    check(settings_path)
    dest = backup(settings_path)
    s = load(settings_path)
    manifest = load(manifest_path) if os.path.exists(manifest_path) else None
    hooks = s.get("hooks")
    removed = []
    if isinstance(hooks, dict):
        for ev in list(hooks.keys()):
            groups = hooks[ev]
            if not isinstance(groups, list):
                continue
            new_groups = []
            for g in groups:
                hs = g.get("hooks", [])
                kept = [h for h in hs if not ours(h)]
                if len(kept) != len(hs):
                    removed.append(ev)
                    if not kept:
                        continue  # the group was only ours
                    g = {**g, "hooks": kept}
                new_groups.append(g)
            hooks[ev] = new_groups
            created = manifest is None or ev in manifest.get("created_events", [])
            if not new_groups and created and ev in removed:
                del hooks[ev]
        if not hooks and (manifest is None or manifest.get("created_hooks_key")):
            del s["hooks"]
    original = (manifest or {}).get("original_text")
    try:
        same = original is not None and original.strip() and json.loads(original) == s
    except ValueError:
        same = False
    if same:
        write_text(settings_path, original)   # byte-identical restore
    else:
        save(settings_path, s)                # someone edited it meanwhile: keep their changes
    verify(settings_path, dest)
    if os.path.exists(manifest_path):
        os.remove(manifest_path)
    print("removed hooks for: " + (", ".join(sorted(set(removed))) if removed else "nothing (not installed)"))


if __name__ == "__main__":
    try:
        if len(sys.argv) == 3 and sys.argv[1] == "check":
            check(sys.argv[2])
        elif len(sys.argv) == 5 and sys.argv[1] == "install":
            install(sys.argv[2], sys.argv[3], sys.argv[4])
        elif len(sys.argv) == 4 and sys.argv[1] == "uninstall":
            uninstall(sys.argv[2], sys.argv[3])
        else:
            sys.exit(__doc__)
    except Refused as e:
        print(f"{os.path.basename(sys.argv[0])}: {e}", file=sys.stderr)
        sys.exit(1)
