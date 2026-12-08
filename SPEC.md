# Quiver — spec

A native macOS app (Swift + SwiftUI, macOS 14+) for running several Claude accounts side by side.
Built clean-room from a feature list. No license server, no telemetry, no network calls except the
usage reading described below (and only if Sam approves it).

Working name: **Quiver** (one quiver, many arrows). Easy to change.

## Features

**Window structure follows the paid app's flows** (Sam, round 2; see `notes/ux-flows.md`): the sidebar is the
profile list with Floating bar, Clean Up and New Profile pinned at the bottom; each profile has one page
(header, plan usage, Claude Desktop, Claude Code, footer); Sessions and leftover processes are tabs inside
Clean Up (Storage / Sessions / Still Running). Classic macOS look, not cartoonish.

### 1. Profiles
- A profile = one Claude account. Fields: name, colour, Claude Desktop data folder, optional Claude
  Code config folder, optional shell function name.
- **Open Claude Desktop for a profile.** Launch a separate instance of `/Applications/Claude.app`
  with its own data folder: `open -n -a Claude --args --user-data-dir=<folder>`. New profiles get
  `~/Library/Application Support/Quiver/Profiles/<slug>/Desktop`. The default profile uses the
  normal `~/Library/Application Support/Claude` and is launched without the flag.
  - Risk: Claude Desktop may not honour `--user-data-dir` forever (it is an Electron flag, not a
    documented Claude feature). Stage 1 verifies it works on Claude Desktop today.
  - Bring an already-open instance to the front instead of starting a second one (match by the
    `--user-data-dir` argument of running processes; Apple Events only to activate it).
- **Claude Code config per profile.** Optional `CLAUDE_CONFIG_DIR` (e.g. `~/.claude-work`).
  Default profile = `~/.claude` (no variable set).
- **Open a terminal for a profile** in the user's login shell (`$SHELL -l`), with
  `CLAUDE_CONFIG_DIR` exported, in Terminal.app (or iTerm/Ghostty if chosen in Settings).
- **Shell function per profile (optional).** Write a small block to `~/.zshrc` (between
  `# >>> quiver >>>` markers) such as `claude-work() { CLAUDE_CONFIG_DIR=~/.claude-work claude "$@"; }`.
  Show the exact text and ask before writing. Remove cleanly.
- **Find and adopt existing folders in place.** Scan `~` for `.claude*` folders that look like
  Claude Code config (have `projects/`, `settings.json` or `.credentials`-style files) and
  `~/Library/Application Support/Claude*` folders that look like Claude Desktop data (`Local State`,
  `config.json`). Offer them as profiles. Nothing is moved or copied.
- Stored in `~/Library/Application Support/Quiver/profiles.json`.

### 2. Usage
- Per profile: 5-hour and weekly plan usage (percent) and reset times.
- Record a reading every few minutes (default 5) to
  `~/Library/Application Support/Quiver/usage-history.jsonl` (one JSON line per reading).
- Chart with Swift Charts: last 24 h / 7 days / 30 days, one line per profile, reset times marked.
- Menu bar shows the active profile's 5-hour percent.
- **How we read it: see "Usage source" below. This is the riskiest part.**

### 3. Sessions
- List sessions per profile:
  - Claude Desktop Code-tab sessions: `<desktop data>/claude-code-sessions/<account>/<org>/local_*.json`
    (fields seen: `title`, `cwd`, `createdAt`, `lastActivityAt`, `isArchived`, `model`).
  - Claude Code CLI sessions: `<config dir>/projects/<encoded cwd>/<session id>.jsonl`.
- Search, sort by last activity, show size and folder.
- **Archive** (Desktop sessions: set the archived flag) and **Delete** (move the file(s) to Trash).
- **Refused while that profile's Claude Desktop is open** (button disabled, with a reason). CLI
  sessions refused while a `claude` process for that config folder is running with that session.

### 4. Cleanup (built last, most careful)
Shows reclaimable space per profile, grouped:
- Old worktrees under `<config>/worktrees` and project `.claude/worktrees` folders (no open process
  has them as cwd; git says no uncommitted changes, else flagged and unticked).
- File history (`<config>/file-history`), debug logs (`<config>/debug`), shell snapshots,
  paste cache.
- Claude Desktop caches (`Cache`, `Code Cache`, `GPUCache`) — only when that profile's Desktop is
  closed.
- Old Claude Code builds (keep the running one and the newest two).
- Sessions older than 90 days (setting).
- Leftover processes from closed sessions (e.g. orphaned `claude`, MCP servers whose parent died).
  Show PID, command, memory; quit with SIGTERM only after confirmation.

Rules:
- Never touch anything an open session or running process uses (`lsof` + process cwd check).
- Move to Trash (`FileManager.trashItem`), never hard-delete.
- A review sheet lists every path and size before anything moves. Nothing is pre-ticked that is
  flagged.
- Never touches iOS Simulator data or anything outside Claude folders.

### 5. Menu bar and floating bar
- Menu bar item: list of profiles with colour dot and 5-hour %, click to open/focus that profile's
  Desktop; submenu for terminal and Claude Code.
- Optional floating bar (a small `NSPanel`, always on top, all Spaces) with one chip per profile.
  Draggable, remembers position, hide with a shortcut.

## Data paths read

| What | Path | Read/Write |
|---|---|---|
| Our profiles | `~/Library/Application Support/Quiver/profiles.json` | R/W |
| Our usage history | `~/Library/Application Support/Quiver/usage-history.jsonl` | R/W |
| Desktop data (default) | `~/Library/Application Support/Claude` | R (sessions), W (archive flag, Trash) |
| Desktop data (extra profiles) | `~/Library/Application Support/Quiver/Profiles/<slug>/Desktop` or adopted folder | same |
| Claude Code config | `~/.claude`, `~/.claude-*` | R, Trash in cleanup |
| Shell rc | `~/.zshrc` / `~/.bashrc` | W only between markers, after asking |
| Processes | `ps`, `lsof`, `proc_pidinfo` | R |

## Usage source (investigation)

Checked against the Claude Code docs on 2026-12-08 (Claude Code 2.1.332).

| Source | Documented? | Needs stored login? | Fresh when? | Verdict |
|---|---|---|---|---|
| **A. Status line `rate_limits`** — Claude Code passes `rate_limits.five_hour` / `seven_day` (`used_percentage`, `resets_at` epoch s) to the status line command on stdin ([docs](https://code.claude.com/docs/en/statusline.md)). Pro/Max only, after the first reply in a session; either window may be missing. | **Yes** | No | Only while a Claude Code session runs in that config folder | **Default.** |
| **B. Claude Desktop's own `plan-usage-history.json`** in its data folder. Keys are short and internal (`t`, `org`, `u.sd`, `u.xu`). | No (internal file) | No | When that Desktop instance is open | Optional, read-only, behind a setting. May break on any Desktop update. |
| **C. `api.anthropic.com/api/oauth/usage`** with the profile's OAuth token from the Keychain / `.credentials.json`. | **No** (undocumented internal endpoint) | **Yes** | Always | **Not built unless Sam says yes.** Reading another app's Keychain login and calling an internal endpoint may break or go against terms. |

How A works in Quiver:
- For each profile with a Claude Code folder, Quiver adds a `statusLine` to that folder's
  `settings.json` pointing at a tiny bundled script (`quiver-statusline`). The script writes the
  `rate_limits` JSON to `~/Library/Application Support/Quiver/live/<profile>.json` and prints a
  short status line.
- If the profile already has a status line, the script runs the old command too and passes its
  output through, so nothing the user sees changes. Original setting is saved and restored on
  removal. Shown as a diff and asked before writing.
- Quiver samples these files every 5 minutes into the history. When the newest reading is older
  than the reset time, the card shows "last seen" instead of a live number.
- Claude Desktop's Code tab may not run status lines; if it doesn't, B fills the gap for Desktop-only
  accounts when Sam turns it on.

Decision needed from Sam: A only, A + B, or A + B + C (see mockup).

## Risky parts
1. **Usage reading** (see above). Undocumented sources can break or be against terms.
2. **`--user-data-dir` for Claude Desktop** — Electron flag, may change. Verify in stage 1.
3. **Two Desktop instances at once** — single-instance lock is per data folder in Electron, so it
   should work; verify.
4. **Session archive** edits Claude Desktop's own files — only while it is closed, write atomically,
   keep a backup in Trash.
5. **Cleanup** — data loss. Trash only, review sheet, skip anything in use.
6. **Writing to `~/.zshrc`** — marked block only, ask first.

## Not doing
- No license checks, telemetry, analytics or auto-update server. (Sparkle could be added later
  pointing at our own feed.)
- No copying of the other app's code, text, name, icon or look.
- No `CLAUDE_CODE_USE_BEDROCK`.

## Build order
1. Profiles (+ menu bar) → 2. Usage → 3. Sessions → 4. Cleanup → 5. Floating bar.
`xcodebuild` after each stage; run locally to check. Signed for local use (ad-hoc or Sam's
development certificate).

## Mockup
https://claude.ai/artifact/8dvBH5PA4yMRubQpCz8iBr (round 2) (source in `mockup/index.html`, ticks in its db collection `choices`).
