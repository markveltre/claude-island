# Claude Island

**Your Claude Code sessions, live in the MacBook notch.**

Claude Island is a small macOS menu bar app that turns the area around the notch into a status
display for every Claude Code session on your Mac: what's working, what's done, and what needs you.
Hover to see the list, click a row to jump to that session.

> **Unofficial.** Not affiliated with or endorsed by Anthropic. Claude and the Claude mascot are Anthropic's.

<p align="center">
  <img src="docs/screenshots/island-list.png" width="420" alt="The open island listing three Claude Code sessions: one needs you, one is working, one is done">
  <img src="docs/screenshots/island-preview.png" width="420" alt="Resting on a row's speech-bubble icon shows Claude's last message for that session">
</p>

## Features

- **Live status in the notch.** One dot per session: orange working (a small pie fills as its task list moves), amber needs you, green finished, gray idle. Clawd, the pixel mascot, follows along.
- **Timers and time left.** Each row says how long Claude has been working on your request ("4m 10s")
  with a rough "~3 min left" once there is something to go on (its task list, or how long your
  requests in that folder usually take), how long it has been waiting for you ("waiting 3m"), or how
  long a finished request took ("took 4m 12s"). Request lengths are kept on your Mac as numbers only.
- **Needs-you alerts.** The island drops down when a session wants permission or asks a question, and when one finishes.
- **Answer from the island.** When Claude asks a multiple-choice question, its choices appear as buttons
  on the session's row. Click one (several, then **Send**, when it asks you to pick any) and Claude carries
  on as if you had answered in the chat. With the island clicked open, keys **1-4** pick too. You can still
  answer in the chat instead; whichever comes first wins.
- **Helper runs stay tidy.** When a session starts Claude runs of its own (for example `claude -p` from a
  script), they fold into one line under that session's row ("2 helper runs · 1 working") instead of
  showing up as separate sessions. They never alert.
- **Jump to a session.** Click a row to bring its Terminal / iTerm2 tab or Claude desktop window forward. Press **⌃⌥Space** anywhere to jump to the next session that needs you.
- **Previews.** Rest on a row's speech-bubble icon to read Claude's last message, or the question it is waiting on.
- **What matters first.** Sessions that need you sit at the top, then ones that just finished, then working, then idle.
- **Not done until it's done.** A chat stays "working" while helpers it started in the background are still running, and a reply that ends with a question for you counts as "needs you", not finished.
- **Progress and time estimates** from each session's task list and past runs.
- **Quiet when it should be.** Mute for an hour or until tomorrow; it holds alerts in Focus and while another app (a video, a presentation) is full screen. Alerts still
  pop up while you're in Claude, full screen included.
- **Tidy.** Clear finished chats from the island (the sessions keep running).
- **Wardrobe.** Seasonal outfits and unlockable hats for Clawd, worn by every Clawd on the island.
- **Moves.** Clawd dances, backflips, skateboards and more on the closed island. Pick the moves and how often, or have him do a trick right away.
- **Guided tour** on first launch (reopen it anytime with **Show Tutorial…**).
- **Updates that install themselves** at a quiet moment (Sparkle, EdDSA-signed), then a short
  "What's new" card drops from the notch.

<p align="center">
  <img src="docs/screenshots/tour-01-welcome.png" width="300" alt="Tour: Welcome to Claude Island">
  <img src="docs/screenshots/tour-04-reading.png" width="300" alt="Tour: Reading the island, the four dot colours and Clawd's moods">
  <img src="docs/screenshots/tour-03-connect.png" width="300" alt="Tour: Connect to Claude Code">
</p>

## Install

Requires macOS 14 or later, on Apple Silicon or Intel (best on a MacBook with a notch; on other screens it sits at the top center).

1. Download **ClaudeIsland-x.y.z.dmg** from [Releases](https://github.com/markveltre/claude-island/releases).
2. Open it and drag **Claude Island** to **Applications**.
3. The first time, **right-click** the app and choose **Open**, then **Open** again. The app is signed
   with the developer's own certificate, not notarized by Apple, so macOS asks once. On macOS 15 or later, if there is no Open
   button: try to open it once, then go to **System Settings > Privacy & Security** and click
   **Open Anyway**. Alternatively, in Terminal:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Claude Island.app"
   ```

To start it at login: System Settings > General > Login Items > add Claude Island.

## Connect to Claude Code

On first launch a short tour explains the app and offers **Connect**. Connecting adds 10 small
status hooks to `~/.claude/settings.json`, plus one answer hook (for Claude's multiple-choice
questions, see Privacy):

- the file is **backed up first** (`settings.json.claude-island-backup-<time>`),
- only Claude Island's own entries are added; your other settings and hooks are left as they are,
- it is safe to run again, and **Disconnect** in the menu removes exactly what it added.

New Claude Code sessions pick the hooks up; running ones may need a restart.

**Without connecting** the island still works: it reads Claude Code's own session files and logs
instead. You get fewer details (no permission alerts, slower updates).

The menu bar icon has **Connect to Claude Code…** / **Disconnect from Claude Code** at any time.

## Privacy

Everything stays on your Mac.

- **The hooks** run a tiny shell script (`~/Library/Application Support/ClaudeIsland/bin/island-hook`)
  on each Claude Code event. It copies the event Claude Code hands it (session id, folder, tool name
  and input, your prompt) into a file in `~/Library/Application Support/ClaudeIsland/spool/`, only
  while Claude Island is running. The app reads each file once and deletes it. The hook never uses
  the network and never slows Claude down (it always exits immediately, even if the app is stuck).
- **The answer hook** (`bin/island-answer`) runs only when Claude asks a multiple-choice question, and
  only while Claude Island is running. It leaves the question in
  `~/Library/Application Support/ClaudeIsland/requests/` and waits (up to 10 minutes) for the button you
  click, then hands that answer to Claude Code. It never holds up the chat: Claude Code shows its own
  question at the same time, and if you answer there the hook just stops.
- **The app** also reads Claude Code's local files (`~/.claude/sessions`, `~/.claude/projects`) to show
  titles, previews and progress. It keeps only small files of its own in
  `~/Library/Application Support/ClaudeIsland` (time estimates and request lengths per folder, stored as a hash, wardrobe counts, a short log without
  prompt text).
- **Network:** the only connection is the update check, once a day, to GitHub
  (`raw.githubusercontent.com/markveltre/claude-island/main/appcast.xml`) and the download from
  GitHub Releases when an update is downloaded. No analytics, no accounts.

## Updates

You don't have to do anything. Claude Island checks for a new version once a day, downloads it in
the background, and installs it when nobody would notice: the island is closed, no chat has been
working or waiting on you for 2 minutes, and you haven't touched the keyboard or mouse for a minute
(it looks again every minute). It always installs when you quit. It then reopens by itself and a
small **What's new** card drops from the notch: Clawd waves, a few plain bullets say what changed.
It stays until you click **Got it** or click anywhere outside it; if you never do, it shows again
next time. Open it again any time with **What's New…** in the menu.

- Prefer to be asked first? Turn off **Install Updates Automatically** in the menu (it is on by
  default; if you had turned off automatic checks in an earlier version, it starts off). Claude Island then shows Sparkle's usual "A new version is available" window instead.
- **Check for Updates…** checks right away, with Sparkle's normal window.
- Updates are signed with an EdDSA key and verified before they install.
- Permissions after an update: from 1.0.4 on, every release is signed with the same certificate
  ("Mark Veltre Apps"), so macOS knows it is the same app and keeps what you allowed: Focus,
  Automation for jumping to Terminal / iTerm2 tabs, and Accessibility if you granted it. The one
  update from 1.0.3 or earlier (signed ad-hoc) to 1.0.4 is a new app to macOS, so it may ask once
  more for Focus and Automation. Nothing else needs a permission.

## Uninstall

1. Menu bar icon > **Disconnect from Claude Code** (removes the hooks; backs up settings first).
2. Quit Claude Island and move it from Applications to the Trash.
3. Optional: delete `~/Library/Application Support/ClaudeIsland` and any
   `~/.claude/settings.json.claude-island-backup-*` files you don't need.

## Build from source

Needs Xcode 16 (or the Swift 6 toolchain) on macOS 14+.

```sh
git clone https://github.com/markveltre/claude-island.git
cd claude-island
swift test                 # unit tests
scripts/build-app.sh       # builds "build/Claude Island.app" (ad-hoc signed)
open "build/Claude Island.app"
```

- Local builds never auto-update (only release builds made by `scripts/release.sh` do).
- To sign local builds with your own certificate (so macOS keeps permissions such as Focus across
  rebuilds), put `CLAUDE_ISLAND_SIGN_ID=<certificate SHA-1 or name>` in `scripts/local.env`
  (gitignored) or the environment.
- Hooks from a checkout: `scripts/install-hooks.sh` / `scripts/uninstall-hooks.sh` (same result as the
  in-app Connect / Disconnect). Tests: `sh scripts/test-installer.sh`, `python3 scripts/test-hook.py`,
  `sh scripts/test-signing.sh`.
- `scripts/fake-events.sh` shows three demo sessions in a separate scratch instance.

## License

[MIT](LICENSE) © Mark Veltre

Claude Island is an independent, unofficial project. It is not affiliated with, endorsed by, or
sponsored by Anthropic. "Claude", "Claude Code" and the Claude mascot are Anthropic's.
