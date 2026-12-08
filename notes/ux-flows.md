# How the paid app's flows work (UX only)

Observed on 2026-12-08 in its built-in demo mode (sample profiles, nothing saved). Written in our
own words. We match the **flows and structure**; we do not copy its wording, name, icon, colours,
fonts or illustrations. Sam asked for a classic, less cartoonish look than the paid app's.

## Window structure
- One window. **The sidebar is the list of profiles**, not a list of sections.
  - Top: "Profiles · N" label, search, refresh.
  - Each row: coloured letter badge, name, account email, small chips for "Desktop" / "Code"
    (which parts the profile has), and the 5-hour usage % with a coloured status dot.
  - Bottom, pinned: a **Floating bar** on/off switch, a **Clean up** entry that shows the total
    space safe to clear, and a **New profile** button.
- Picking a profile shows its detail page on the right. Picking Clean up shows the cleanup page.

## Profile detail page (top to bottom)
1. Header: name (with Rename), account email and plan. Main buttons: **Open Claude** (Desktop) and
   **Claude Code** (terminal).
2. **Plan usage** card: 5-hour and weekly bars, each with reset time and %. A "live, just now"
   freshness label. A small 7-day chart of the weekly limit. A button opens a **usage details**
   sheet (weekly history, times the limit was hit, whether the plan fits).
3. Two cards side by side:
   - **Claude Desktop**: data folder path (click to reveal in Finder), signed-in state, a switch
     for "Desktop's Code tab uses this profile's Claude Code folder too", and **Open**.
   - **Claude Code**: config folder path (reveal), plan, a **Start in** folder picker,
     **Open in Terminal** and **Copy command**.
4. Footer: colour swatches, Hide from floating bar, Rename, Delete profile.

## New profile (sheet)
- Name field, colour swatches.
- Three switches, all on by default: Claude Desktop (own window and login), Claude Code (own login;
  skills and settings stay shared with the main folder), Shell alias (`claude-<name>`, zsh or fish).
- Cancel / Create profile (disabled until a name is typed).

## Clean up page
- Header: big "safe to clear" total, with two clickable breakdown lines (safe worktrees; caches,
  logs and file history) that jump to their section. **Check again** button. A one-line promise:
  everything goes to the Trash, anything in use is left alone.
- Three tabs:
  1. **Storage**
     - **Worktrees** (all profiles together): a box spelling out when a worktree counts as safe
       (no changed or new files, every commit exists elsewhere, nothing running in it). One bulk
       button "move N safe worktrees to Trash". Sort: oldest / newest / largest. Each row: repo,
       worktree name, a "safe" badge or a warning ("N changed files", "commits only here"), the
       profile badge and session title, size, age, reveal and trash buttons.
     - **One card per profile**: Cowork VM disk, Claude Code sessions total (with a menu to let
       Claude Code delete old ones itself, i.e. its cleanup setting), sessions older than 90 days,
       Desktop caches (marked safe). Each line has its own Move to Trash button.
  2. **Desktop sessions**: filter chips per profile with counts, search by title or project,
     "hide scheduled task runs" and "show archived" checkboxes, sort, "N shown", a Select menu,
     **Archive N** / **Delete N** buttons. Rows: checkbox, title, project, worktree badge with
     size, relative age and date.
  3. **Still running**: "N left running, X of memory", note that processes of open sessions are
     left alone, Look again, End all. Grouped by the session folder they came from (profile badge,
     path, "folder deleted" badge, End N). Each process: name, port badge, pid, uptime, memory,
     end button. A group for browsers opened by automation whose profile is unknown.
- It has a menu bar item too (an icon). Not inspected further; the screen locked.

## What we do differently (on purpose)
- Classic macOS look: system font, grouped forms like System Settings, standard controls.
- Cleanup asks before acting with an exact list (Sam's rule), not one-click per row; see decision
  in the mockup.
- Ending processes: never offer to end the user's own Google Chrome or any app that wasn't started
  by a Claude session; only orphans whose parent session is gone.
- Usage freshness: the paid app shows every profile as live. That needs the undocumented endpoint.
  With the documented status line, closed profiles show "last seen" instead.
