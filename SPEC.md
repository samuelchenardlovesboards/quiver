# Quiver — spec

A native macOS app (Swift + SwiftUI, macOS 15+) for running several Claude accounts on one Mac and
switching between them without signing out. Built clean-room from a feature list. No license server,
no telemetry. Working name: **Quiver** (easy to change).

**Window structure follows the paid app's flows** (Sam, round 2; see `notes/ux-flows.md`): the sidebar is
the profile list with Floating bar, Clean Up and New Profile pinned at the bottom; each profile has one
page; Sessions and leftover processes are tabs inside Clean Up. Classic macOS look, not cartoonish.

**Round 3 changes (Sam, 2026-12-08):** no terminal features and no per-profile Claude Code folders.
Weekly limit instead of 5-hour. New: a Switch flow that keeps every account signed in, brings your
sessions along, and moves Chrome to the matching profile.

## Features

### 1. Profiles
- A profile = one Claude account = one Claude Desktop instance with its own data folder, so every
  account stays signed in. Fields: name, colour, Desktop data folder, linked Chrome profile.
- Launch: `open -n -a Claude --args --user-data-dir=<folder>`. New profiles get
  `~/Library/Application Support/Quiver/Profiles/<slug>/Desktop`. The main profile keeps the normal
  `~/Library/Application Support/Claude` (no flag).
- All profiles share the normal Claude Code folder `~/.claude`, so session transcripts are in one place.
- **Adopt what's there.** The current Claude data folder already holds sessions from more than one
  account (several account/org folders under `claude-code-sessions`). The signed-in account becomes the
  main profile. Each other account gets a new data folder (one sign-in), and Quiver offers to bring its
  past sessions into it (see Sessions). Nothing is moved; entries are copied.
- Stored in `~/Library/Application Support/Quiver/profiles.json`.
- **Each profile belongs to one account** (`expectedAccount`): the one from setup, or the first one its
  Claude signs in to. If that Claude is later signed in to another account (Dec 9: sam@'s profile was
  logged out and signed in as hello@), Quiver says "Wrong account signed in", shows no live usage for
  it, keeps sessions out of it, and explains how to fix it. It never shows another account's numbers.

### 2. Switching (new)
"Switch to Palisade" from the sidebar, menu bar or floating bar:
1. Quit the current profile's Claude (it stays signed in; quitting keeps its data). If a session is
   mid-reply, say so and wait for a yes.
2. **Bring sessions along**: copy the chosen session entries into the target profile (details below).
3. Open the target profile's Claude, then **check the running Claude's real `--user-data-dir`** (read
   from the process). Only when it is the profile's own folder does Quiver mark the switch as done;
   otherwise it says which folder opened. After a switch it asks for a sign-in if that Claude isn't
   signed in yet, or warns if it is signed in to the wrong account.
4. **Same tabs** (built 2026-12-09, Sam: "i want the tabs to be the same when i switch"): while
   both Claudes are closed, copy the window layout from the one being left into the one being
   opened: open session, split and side panes, terminal tabs, pins, groups, folded sections,
   sidebar, filters, unsent drafts, scroll spots, and `window-state.json`. These live in Claude's
   Local Storage (LevelDB, origin claude.ai). Quiver appends one batch to that database's log, the
   way LevelDB itself writes, after backing it up to `Backups/Layout/<profile>-leveldb`; if the
   result doesn't read back right it restores the backup. Only a fixed list of layout keys is
   copied, never sign-in, account hints, chats or caches. Account-keyed entries (sidebar sections,
   groups, project order) move to the target account's key. Skipped for a wrong-account profile,
   and when more than one Claude is open (no single "left" one). Checked with a real Chromium.
   Setting: "Keep tabs and layout the same" (on).
5. **Chrome**: bring the linked Chrome profile's window forward, and (experimental) make it the one
   Claude in Chrome uses.

Sam picked "one at a time", one click.

### 3. Usage
- Show each account's **weekly** and **5-hour** limits with their reset times, any per-model limit,
  and extra usage, live from Anthropic every 3 minutes (see "Usage source"). The 5-hour row shows only
  when Anthropic reports one.
- When the live check fails, show the last saved reading as "Last saved reading, X ago", greyed out
  once it is more than 3 hours old. The menu bar drops a stale number and shows its icon instead.
- Record live readings to `~/Library/Application Support/Quiver/usage-history.jsonl` (same shape as
  Claude's samples) when they change, and at least every 15 minutes. Chart both with Swift Charts.
- Source: see "Usage source".

### 4. Sessions
- Lists each profile's Claude Desktop sessions (Code tab) from
  `<desktop data>/claude-code-sessions/<account>/<org>/local_*.json`. Search, filter, sort.
- Archive (set the archived flag) and Move to Trash. Refused while that profile's Claude is open.
- **Handover**: copy a session's entry into another profile so it shows there and can be continued.
  The transcript itself is already shared in `~/.claude/projects` (checked: all 40 most recent
  sessions' transcripts are there). Account-bound fields are reset on copy (`remoteMcpServersConfig`,
  `bridgeSessionIds`, remote-control flags). The target profile's Claude must be closed while copying.
- **Sidebar matches (2026-12-09, Sam: "i want a seemless transition").** Besides new sessions and
  archive state, sync now carries renames (newest `titleSetAtMs` wins, with no new activity needed)
  and stars (a star changed in one profile wins; an open profile gets it when it closes, and a sync
  while it's open never undoes it). Pins, groups, sections and their order come with the layout copy
  (Switching, step 4). Both open at once: nothing is written to an open Claude; when one quits on
  its own Quiver syncs into it, and at a switch the layout comes from the Claude used last. Checked
  on clones of the real folders: 4,677 sessions with identical titles, archive and stars, and the
  same open session, sidebar, pins and sections. What can't match: Projects, Cowork spaces,
  artifacts and chats live on Anthropic's servers per account; a pinned Project from one account
  doesn't exist in the other.
- **Auto-archive (2026-12-09, Sam picked "Archive older than X days").** Sessions with no activity
  for N days (Settings, default 14, with an off switch) are archived in every profile through the
  normal archive sync, at each switch and once a day. Never: starred, pinned in the sidebar,
  scheduled, Claude's `autoArchiveExempt`, an open turn, shown in an open Claude window, or owning a
  running process (`CLAUDE_CODE_HOST_SESSION_ID`). A session Quiver archived once is never archived
  by Quiver again, so unarchiving sticks. The first run shows the count and examples and asks.
  On the real data the first run (14 days) would archive 16 of 656 unarchived sessions.
- **Sync, one way (2026-12-09, Sam: "Build it", all six mockup picks).** Automatic two-way sync is
  gone: each profile keeps its own list until you press **Sync…** (profile page, Sessions row) or
  right-click a profile → **Sync Sessions To**. Pick From and To; To ends up with exactly From's
  sessions. From's missing ones are added, newer activity copies over, titles, stars and archive
  follow From, and sessions only in To are **archived, not removed**. A review lists every change
  first. To's Claude open → "Quit and Sync", then it reopens. To's folder is zipped to
  `Backups/Sync/` first, and **Undo Sync** puts it back. Quiver's own archive, Trash and auto-archive
  for an open profile still land when that Claude closes (`applyPending`). Engine in
  `QuiverKit/SessionMirror.swift`, sheet in `Quiver/SyncSheet.swift`. Checked in test mode with
  `-QuiverTestSync "From>To" -QuiverTestSyncStep review|run|undo`: 21 added, 3 updated, 12 archived,
  and Undo restored the old 20 sessions exactly. Not clicked live: Quit and Sync with To open.
  The "Sidebar matches" note above describes the old automatic sync.
- **Chats can't move.** Ordinary claude.ai chats live on Anthropic's servers per account. Only Code-tab
  sessions (local transcripts) can carry over.

### 5. Chrome (new)
- Link each profile to one of your Chrome profiles (read from Chrome's `Local State`, names only).
  Show whether the Claude extension is installed in it.
- On switch: bring that Chrome profile's window forward (`open -a "Google Chrome" --args
  --profile-directory=…`). This is a normal window for you to use, not headless automation; still
  Sam's call (decision in mockup).
- **Claude in Chrome follows the account (built 2026-12-08).** Current Claude talks to the extension
  through Anthropic's bridge, keyed to the claude.ai account the extension is signed in to. Quiver
  reads each Chrome profile's extension storage (`Local Extension Settings/<id>`, LevelDB, read-only:
  `accountUuid`, `bridgeDisplayName`) to see which account each extension is on. It then:
  links the matching Chrome profile to each Quiver profile once (never overriding a choice, even
  "None"); labels every Chrome profile in the pickers with whose Claude it holds; shows on the
  profile page whether the linked extension matches, is on another account, or is signed out, with
  a "Use It" button for a matching profile; and on switch opens the linked Chrome profile and says
  in the switch panel whether its extension matches. It can't sign the extension in to another
  account (that stays with Sam), and it doesn't write Claude's own browser pairing.
  Claude Code in a terminal without the bridge still connects to every open profile's socket in
  `/tmp/claude-mcp-browser-bridge-<user>/`.

### 6. Cleanup
Storage (worktrees, old sessions, file history and logs, Desktop caches, old Claude Code builds),
Sessions, Still Running (leftover processes from closed sessions). Move to Trash only, exact list
before acting, skip anything in use. Never lists the user's own apps (e.g. Google Chrome) as leftovers.

### 7. Menu bar and floating bar
Quiver is menu-bar-only (Sam, 2026-12-08): no Dock icon (`LSUIElement`). The window opens by itself
only for first-run setup; otherwise from the menu (Open Quiver…, Clean Up…, Settings…), and it comes
to the front. Closing it keeps Quiver running; Quit Quiver is in the menu. Open at login is in Settings.
Menu bar item with each profile's weekly % and a click to switch. Optional floating bar (always on
top, all Spaces) with one chip per profile; a click switches.

### Removed (Sam, round 3)
Open in Terminal, Copy Command, Start-in folder, shell command per profile, per-profile
`CLAUDE_CONFIG_DIR`, terminal-app choice, status-line usage source.

## Sam's picks (round 3, read 2026-12-08)

**Decisions**
- Name: **Quiver**.
- Switching: **one Claude at a time**, **one click** (no sheet; a sheet only when a session is mid-reply).
- Sessions: was **all sessions in sync across every profile**. Changed 2026-12-09: **one-way Sync on demand** (see Sessions).
- Chrome: **bring the linked Chrome profile forward** on switch. Open question: Sam also marked
  "make it the browser Claude uses" as Need, which contradicts "forward only". Asked in round 4.
- Usage: was **Claude's own usage file only**. Changed 2026-12-09: Sam picked **"Switch to live"**
  after Quiver showed a day-old 57% while Claude showed 93%.
- Clean Up: **tick items, then one review sheet**; "old sessions" = **older than 30 days**.
- Menu bar: **active profile's weekly %**. Floating bar: **horizontal, names shown**.

**Features — Need (27):** one window per account; set up from existing accounts; new profile;
rename/colour/delete; switch; bring sessions along; mid-reply warning; link Chrome profile; bring Chrome
forward; Chrome bridge (pending the question above); weekly limit; weekly % in sidebar/menu/floating bar;
7-day chart; usage details; session list; archive; worktrees; old sessions; logs; caches; old Claude Code
versions; leftover processes; menu bar item; floating bar; open at login; updates; settings window.

**Skip (2):** copy sessions by hand (moot with full sync); keyboard shortcuts.

**Not decided (2):** alert near the limit; move sessions to the Trash. Asked in round 4.

**What full sync meant in practice** (replaced 2026-12-09 by one-way Sync)
- Every profile's Claude data folder lists every Code-tab session. Quiver copies new and changed entries
  (by `lastActivityAt`) into each closed profile, resetting account-bound fields.
- Archive and Trash done in Quiver apply everywhere. The open profile's Claude is never edited while
  running: its changes are queued and applied the next time it closes (at the next switch).
- Old-session cleanup (30 days) removes a session from every profile.
- Updates need a feed we host (Sparkle + our own appcast). Where to host it is decided at that stage.

## Data paths

| What | Path | Read/Write |
|---|---|---|
| Our profiles, history | `~/Library/Application Support/Quiver/` | R/W |
| Desktop data (main) | `~/Library/Application Support/Claude` | R; W for archive, handover, Trash (Claude closed) |
| Desktop data (others) | `~/Library/Application Support/Quiver/Profiles/<slug>/Desktop` | same |
| Session transcripts | `~/.claude/projects` | R |
| Desktop usage log | `<desktop data>/plan-usage-history.json` | R |
| Desktop sign-in (live usage) | `<desktop data>/config.json` `oauth:tokenCacheV2`, Keychain "Claude Safe Storage" | R, in memory only |
| Quiver usage history | `~/Library/Application Support/Quiver/usage-history.jsonl` | W |
| Chrome profile names | `~/Library/Application Support/Google/Chrome/Local State` | R |
| Browser bridge sockets | `/tmp/claude-mcp-browser-bridge-<user>/` | R (stage 2 prototype may need more) |
| Processes | `ps`, `lsof` | R; SIGTERM after confirm |

## Usage source

**Live, approved by Sam on 2026-12-09** ("Switch to live"). Quiver calls
`api.anthropic.com/api/oauth/usage` with each profile's own Claude Desktop sign-in, every 3 minutes
while it runs. The file stays as the fallback.

- **How the sign-in is read:** Claude keeps it encrypted in `config.json` (`oauth:tokenCacheV2`, then
  `oauth:tokenCache`), with a key from the Keychain item "Claude Safe Storage". Quiver decrypts it in
  memory for one request and drops it. It is never logged, printed, written or committed. Quiver keeps
  only the derived Keychain key in memory, so macOS doesn't ask on every poll. It never refreshes a
  token: an expired one means "open this profile's Claude once".
- **Keychain prompt:** macOS may ask Sam to let Quiver use "Claude Safe Storage". On this Mac it did
  not ask on 2026-12-09. If Sam says no, Quiver stops trying, shows a Keychain note on the profile page
  and in Settings, and asks again only when he clicks Try Again or Check Now.
- **Risk:** the endpoint and the encrypted config are undocumented. Either can change or break on an
  Anthropic or Claude Desktop update, and reading another app's stored sign-in may go against its terms.
  When it breaks, Quiver falls back to the saved reading and says why.

Checked 2026-12-08 (before the switch):

| Source | Documented? | Needs stored sign-in? | Fresh when? | Verdict |
|---|---|---|---|---|
| **Desktop's `plan-usage-history.json`** in each profile's data folder. Weekly % (`sd`) and extra usage (`xu`) per org. | No (internal file) | No | When that profile's Claude records it: irregular, median gap about 5 h on this Mac | **Fallback.** Read-only. May break on a Desktop update. |
| **`api.anthropic.com/api/oauth/usage`** with the profile's sign-in. | No (internal endpoint) | Yes | Always | **In use since 2026-12-09** (Sam said yes). May break or go against terms. |
| Claude Code status line `rate_limits` | Yes | No | Only during CLI sessions | Dropped: Sam doesn't want terminal features. |

## Risky parts
1. **Session handover** edits Claude Desktop's internal session files. Only while the target Claude is
   closed; write atomically; keep the original; reset account-bound fields. May break on Desktop updates.
2. **Chrome extension follow** has no supported control. Prototype before promising.
3. **Usage** comes from an undocumented endpoint using Claude's stored sign-in, with an undocumented
   file as the fallback.
4. **`--user-data-dir`** is an Electron flag, not a documented Claude feature (the paid app relies on it too).
5. **Cleanup** — Trash only, review list, skip anything in use.

## Not doing
No license checks, telemetry or analytics. No copying of the other app's code, text, name, icon or
look. No `CLAUDE_CODE_USE_BEDROCK`. No headless Chrome.

## Build order
1. Profiles + switching (no handover yet) + menu bar → 2. Chrome link (window forward, then the
bridge prototype) → 3. Usage → 4. Sessions + handover → 5. Cleanup → 6. Floating bar.
`xcodebuild` after each stage; run locally to check. Signed for local use.

## Mockup
https://claude.ai/artifact/8dvBH5PA4yMRubQpCz8iBr (round 4). Source in `mockup/index.html`, ticks in its
db collection `choices`.

Sync (one-way, From → To) mockup: all six picked (manual only, archive To-only sessions, titles/stars/archive follow, Quit and Sync, profile page + right-click, Undo). Built 2026-12-09; the page now shows the real sheet: https://claude.ai/artifact/TqvGW3tMMcBwAwdQzGaJ3L.
Source `mockup/sync/src.html`, built by `scripts/build_sync_mockup.py` (pulls the stylesheet from
`mockup/index.html`). Ticks in its db collection `choices`.

## Build status (2026-12-08)
Built and committed. Release app, signed with Apple Development: `~/Applications/Quiver.app`.
Build: `xcodegen && xcodebuild -scheme Quiver -configuration Release -derivedDataPath build/dd build`.
Tests: 68 in `QuiverKitTests` (sync, one-way sync and undo, merge, reply check, usage, live usage, Chrome args, layout, stars and renames, auto-archive; one runs only against a real Chromium folder), all in temp folders.

**Done:** profiles and onboarding, one-click switch with HUD, busy-reply and first-sync alerts,
session sync with backup and tombstones (now one-way Sync with Undo), usage chart and details, Chrome bring-forward, Clean Up
(worktrees, storage, sessions list with archive, leftover processes), menu bar menu with weekly %,
floating bar, settings, open at login, update check.

**Checked in test mode** (fake home + `scripts/FakeClaude.swift`, never the real Claude or Chrome):
onboarding, first sync, switch quit/relaunch with `--user-data-dir`, copied fields, worktree
checks, review sheet, sessions list, leftover End, floating bar, settings window.
Not clicked through: the menu bar menu itself and the busy-reply alert (covered by a unit test).

**Chrome bridge:** built (Sam: "Build it"), see Chrome above.
**Skipped (Sam, 2026-12-08):** alert near the weekly limit.
**Left out until Sam picks:** Move to Trash per session in the list. Old-session Clean Up still trashes sessions.
**Update feed:** the check reads the `updateFeedURL` default; empty until we pick a host.

Test mode: `open -n Quiver.app --args -QuiverTestHome <dir> -QuiverTestClaudeApp <FakeClaude.app>
-QuiverTestClaudeBundleID local.quiver.fakeclaude` (build the home with `scripts/make_test_home.py`).
