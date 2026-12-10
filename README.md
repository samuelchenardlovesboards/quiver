# Quiver

A small Mac menu bar app for using several Claude accounts on one Mac. Each account keeps its
own Claude Desktop window and stays signed in, and you switch between them with one click.

- Switch accounts from the menu bar or a floating bar. Your Code-tab sessions and window layout come along.
- See each account's weekly usage.
- Sync Code-tab sessions from one account to another, with Undo.
- Clean up old worktrees, caches and leftover processes. Things go to the Trash, never deleted outright.

No telemetry, no accounts, no server. Everything stays on your Mac.

## What you need

- A Mac on **macOS 15.6 (Sequoia) or later**
- **Xcode 26 or later** (free from the Mac App Store). Older Xcode versions won't build it.
- **Claude Desktop** installed in `/Applications`
- Optional: Google Chrome, if you want Quiver to bring the right Chrome profile forward when you switch

You don't need an Apple developer account.

## Install

1. Get the code:

   ```bash
   git clone https://github.com/samuelchenardlovesboards/quiver.git
   ```

2. Open `quiver/Quiver.xcodeproj` in Xcode.
3. At the top of the window, check that the scheme says **Quiver** and the destination says **My Mac**.
4. Press **⌘R** to build and run.

Quiver shows up in the **menu bar** (top right of the screen), not in the Dock. The first time, a
window opens to set up your accounts.

### Install it as a normal app (optional)

To keep Quiver without Xcode open, build a release copy and move it to Applications:

```bash
cd quiver
xcodebuild -scheme Quiver -configuration Release -derivedDataPath build/dd build
```

```bash
cp -R build/dd/Build/Products/Release/Quiver.app /Applications/
```

Then open it from Applications. To start it when you log in, turn on **Open at login** in Quiver's
Settings.

## First run

1. **Set up accounts.** Quiver finds the Claude account you're signed in to and makes it your main
   profile. Add more with **New Profile…**. Each new profile opens its own Claude window, where you
   sign in to that account once.
2. **Keychain prompt.** To show live usage, Quiver reads Claude's stored sign-in. macOS may ask
   whether Quiver can use **"Claude Safe Storage"**. Click **Always Allow**. If you say no, everything
   else still works. Usage then comes from Claude's own saved readings, which can be a few hours old.
3. **Automation prompt.** The first time you switch, macOS may ask to let Quiver control Claude.
   Click **OK**. Quiver uses this to quit Claude cleanly before opening the other account.

## Update

```bash
cd quiver
git pull
```

Then build again (⌘R in Xcode, or the release command above).

Because the app is signed "to run locally", macOS may ask the Keychain question again after you
rebuild. Click **Always Allow** again.

## Good to know

- **It's unofficial.** Quiver isn't made by Anthropic. It relies on parts of Claude Desktop that
  aren't documented (its data folders and its usage endpoint). A Claude update can break a feature.
  When that happens Quiver falls back where it can and says what's wrong.
- **Only Code-tab sessions move between accounts.** Ordinary chats live on Anthropic's servers, per
  account.
- **Quiver backs up before it changes things.** Sync and layout copies keep a backup, and Sync has Undo.
  Clean Up only moves things to the Trash.
- Quiver keeps its own files in `~/Library/Application Support/Quiver/`.

## Sign with your own Apple certificate (optional)

By default the app is signed to run on the Mac that built it. To sign it with your own Apple
certificate, create a `Local.xcconfig` file next to `Signing.xcconfig` (git ignores it):

```
DEVELOPMENT_TEAM = YOURTEAMID
CODE_SIGN_IDENTITY = Apple Development
```

## For developers

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen).
After changing `project.yml`, run `xcodegen`. Tests: `xcodebuild test -scheme Quiver`.
Design notes are in `SPEC.md`.
