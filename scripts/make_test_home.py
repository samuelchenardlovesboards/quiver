#!/usr/bin/env python3
"""Builds a fake home folder for trying Quiver without touching real Claude data.

Usage: make_test_home.py <folder>
Then: open Quiver.app --args -QuiverTestHome <folder> -QuiverTestClaudeApp <FakeClaude.app>
      -QuiverTestClaudeBundleID local.quiver.fakeclaude
All names, numbers and paths in here are made up.
"""
import json, os, random, shutil, subprocess, sys, time, uuid

root = os.path.abspath(sys.argv[1])
if os.path.exists(root):
    shutil.rmtree(root)
AS = f"{root}/Library/Application Support"
CLAUDE = f"{AS}/Claude"
now = int(time.time() * 1000)
DAY = 86_400_000
random.seed(7)

ACCT_MAIN, ORG_MAIN = "aaaa1111-0000-4000-8000-000000000001", "0a0a0a0a-0000-4000-8000-000000000001"
ACCT_WORK, ORG_WORK = "bbbb2222-0000-4000-8000-000000000002", "0b0b0b0b-0000-4000-8000-000000000002"

def write(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f)

def git(*args, cwd):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True)

# Main Claude folder: signed in to the main account.
write(f"{CLAUDE}/config.json", {"lastKnownAccountUuid": ACCT_MAIN, "oauth:tokenCache": "fake"})

projects = ["acme-site", "billing-api", "mobile-app", "docs", "quiver"]
titles = ["Fix sign-in redirect", "Landing page copy", "Billing webhook retries", "Release notes", "Mac app settings",
          "Speed up search", "Dark mode polish", "Onboarding emails", "CSV export", "Flaky test hunt", "Pricing page",
          "Weekly report", "Image upload limits", "Error banner copy", "API rate limits"]

def session(folder, i, days_ago, title, project, archived=False, scheduled=False, open_turn=False):
    sid = f"local_{uuid.UUID(int=random.getrandbits(128))}"
    cli = str(uuid.UUID(int=random.getrandbits(128)))
    last = now - int(days_ago * DAY)
    cwd = f"{root}/Code/{project}"
    d = {"recordKind": "ccd", "sessionId": sid, "cliSessionId": cli, "cwd": cwd, "originCwd": cwd,
         "createdAt": last - 3_600_000, "lastActivityAt": last, "isArchived": archived, "permissionMode": "default",
         "title": title, "model": "claude-opus-5-5", "remoteMcpServersConfig": [{"name": "account-connector"}],
         "bridgeSessionIds": ["bridge-x"], "enabledMcpTools": {"x": True}, "chromeTabGroupId": 3}
    if scheduled:
        d["scheduledTaskId"] = "daily-report"
    if open_turn:
        d["turnOpenAt"] = now - 5000
    write(f"{folder}/{sid}.json", d)
    proj = f"{root}/.claude/projects/-{project}"
    os.makedirs(proj, exist_ok=True)
    tpath = f"{proj}/{cli}.jsonl"
    with open(tpath, "w") as f:
        f.write('{"type":"user"}\n' * random.randint(50, 4000))
    t = last / 1000
    os.utime(tpath, (t, t))
    return sid

main_folder = f"{CLAUDE}/claude-code-sessions/{ACCT_MAIN}/{ORG_MAIN}"
work_folder = f"{CLAUDE}/claude-code-sessions/{ACCT_WORK}/{ORG_WORK}"
for i in range(28):
    session(main_folder, i, random.uniform(0, 70), random.choice(titles), random.choice(projects),
            archived=(i % 9 == 0), scheduled=(i % 7 == 0))
session(main_folder, 99, 0.001, "Quiver Mac app", "quiver", open_turn=True)
for i in range(12):
    session(work_folder, i, random.uniform(0, 50), random.choice(titles), random.choice(projects))

# Usage: two weeks of readings with a reset in between.
samples = []
t = now - 14 * DAY
pct = 20.0
while t < now:
    pct += random.uniform(2, 9)
    if pct > 100:
        pct = 100
    if t > now - 6 * DAY and samples and samples[-1]["t"] < now - 6 * DAY:
        pct = 3
    samples.append({"t": t, "org": ORG_MAIN, "u": {"sd": round(pct), "xu": 0}})
    t += random.randint(3, 7) * 3_600_000
write(f"{CLAUDE}/plan-usage-history.json", {"version": 2, "samples": samples})

# A repo with two Claude worktrees: one safe, one with changes.
repo = f"{root}/Code/acme-site"
os.makedirs(repo, exist_ok=True)
git("init", "-q", "-b", "main", cwd=repo)
git("config", "user.email", "test@example.com", cwd=repo)
git("config", "user.name", "Test", cwd=repo)
open(f"{repo}/README.md", "w").write("acme\n")
git("add", ".", cwd=repo)
git("commit", "-qm", "init", cwd=repo)
wts = {}
for name, dirty in [("calm-turing-1a2b3c", False), ("busy-hopper-4d5e6f", True)]:
    path = f"{repo}/.claude/worktrees/{name}"
    git("worktree", "add", "-q", "-b", f"claude/{name}", path, cwd=repo)
    if dirty:
        open(f"{path}/notes.txt", "w").write("work in progress\n")
    wts[name] = {"name": name, "path": path, "leasedBy": None, "baseRepo": repo, "branch": f"claude/{name}",
                 "createdAt": now - random.randint(3, 40) * DAY}
write(f"{CLAUDE}/git-worktrees.json", {"schemaVersion": 1, "worktrees": wts})

# Caches, old logs, old Claude Code versions.
for c in ["Cache", "Code Cache", "GPUCache"]:
    os.makedirs(f"{CLAUDE}/{c}", exist_ok=True)
    open(f"{CLAUDE}/{c}/blob", "wb").write(os.urandom(300_000))
old = time.time() - 60 * 86400
for d in ["file-history/old-1", "file-history/old-2", "debug"]:
    os.makedirs(f"{root}/.claude/{d}", exist_ok=True)
for f in ["debug/old.txt", "file-history/old-1/a", "file-history/old-2/b"]:
    open(f"{root}/.claude/{f}", "wb").write(os.urandom(50_000))
for p in [f"{root}/.claude/debug/old.txt", f"{root}/.claude/file-history/old-1", f"{root}/.claude/file-history/old-2"]:
    os.utime(p, (old, old))
for v in ["2.1.100", "2.1.200", "2.1.300"]:
    os.makedirs(f"{root}/.local/share/claude/versions/{v}", exist_ok=True)
    open(f"{root}/.local/share/claude/versions/{v}/claude", "wb").write(os.urandom(100_000))

# Chrome profiles (names only).
write(f"{AS}/Google/Chrome/Local State", {"profile": {"info_cache": {
    "Default": {"name": "Personal", "user_name": "me@example.com"},
    "Profile 2": {"name": "Work", "user_name": "work@example.com"}}}})

# Claude in Chrome's storage (a one-record LevelDB log), as Chrome writes it: which claude.ai
# account the extension is signed in to, and the name Claude shows for the browser.
EXT = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
def varint(v):
    out = b""
    while v >= 0x80:
        out += bytes([(v & 0x7f) | 0x80]); v >>= 7
    return out + bytes([v])
def ext_storage(profile_dir, values):
    os.makedirs(f"{AS}/Google/Chrome/{profile_dir}/Extensions/{EXT}", exist_ok=True)
    folder = f"{AS}/Google/Chrome/{profile_dir}/Local Extension Settings/{EXT}"
    os.makedirs(folder, exist_ok=True)
    rec = (1).to_bytes(8, "little") + len(values).to_bytes(4, "little")
    for k, v in values.items():
        kb, vb = k.encode(), json.dumps(v).encode()
        rec += b"\x01" + varint(len(kb)) + kb + varint(len(vb)) + vb
    with open(f"{folder}/000001.log", "wb") as f:
        f.write(b"\0\0\0\0" + len(rec).to_bytes(2, "little") + b"\x01" + rec)
ext_storage("Default", {"accountUuid": ACCT_MAIN, "bridgeDefaultDisplayName": "Chrome on Mac"})
ext_storage("Profile 2", {"accountUuid": ACCT_WORK, "bridgeDisplayName": "Work Chrome"})

# A do-nothing stand-in for Chrome inside the fake home, so Quiver's Chrome section shows and
# "bring forward" opens this stub instead of the real Chrome.
def stub_app(path, bundle_id):
    os.makedirs(f"{path}/Contents/MacOS", exist_ok=True)
    with open(f"{path}/Contents/MacOS/stub", "w") as f:
        f.write("#!/bin/sh\nexit 0\n")
    os.chmod(f"{path}/Contents/MacOS/stub", 0o755)
    with open(f"{path}/Contents/Info.plist", "w") as f:
        f.write(f"""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>stub</string>
<key>CFBundleIdentifier</key><string>{bundle_id}</string><key>CFBundlePackageType</key><string>APPL</string>
<key>LSBackgroundOnly</key><true/></dict></plist>
""")
stub_app(f"{root}/Applications/Google Chrome.app", "local.quiver.fakechrome")

print(root)
