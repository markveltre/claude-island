#!/usr/bin/env python3
"""Reads Resources/WhatsNew.json (the notes the app's "What's new" card shows) for scripts/release.sh.

  whatsnew.py check VERSION      exit 1 unless VERSION has a valid entry (title, 3-6 bullets)
  whatsnew.py markdown VERSION   the entry as Markdown (release notes)
  whatsnew.py html VERSION       the entry as HTML (appcast <description>, shown in Sparkle's prompt)

The same rules as WhatsNew.problems in Sources/IslandCore/WhatsNew.swift.
"""
import html
import json
import os
import sys

PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Resources", "WhatsNew.json")


def entry(version):
    with open(PATH) as f:
        versions = json.load(f)["versions"]
    seen = [v["version"] for v in versions]
    if len(seen) != len(set(seen)):
        sys.exit("WhatsNew.json: duplicate versions")
    for v in versions:
        if v["version"] == version:
            if not v.get("title", "").strip():
                sys.exit(f"WhatsNew.json: {version} has no title")
            bullets = v.get("bullets", [])
            if not 3 <= len(bullets) <= 6:
                sys.exit(f"WhatsNew.json: {version} has {len(bullets)} bullets (want 3-6)")
            if any(not b.get("text") or not b.get("symbol") for b in bullets):
                sys.exit(f"WhatsNew.json: {version} has an empty bullet")
            return v
    sys.exit(f"WhatsNew.json has no entry for {version}: add one (title + 3-6 short plain bullets) before releasing")


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("check", "markdown", "html"):
        sys.exit(__doc__)
    cmd, version = sys.argv[1], sys.argv[2]
    e = entry(version)
    if cmd == "markdown":
        print(f"## What's new: {e['title']}\n")
        for b in e["bullets"]:
            print(f"- {b['text']}")
    elif cmd == "html":
        items = "".join(f"<li>{html.escape(b['text'])}</li>" for b in e["bullets"])
        print(f"<h2>{html.escape(e['title'])}</h2><ul>{items}</ul>")


if __name__ == "__main__":
    main()
