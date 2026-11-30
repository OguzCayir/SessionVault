#!/usr/bin/env python3
"""Encrypted copy of the archive in a synced folder or on an external drive.

Uses restic. Snapshots are only ever added, there is no forget or prune here.
The recovery key is in the login keychain and is never written to the folder.

  cloud.py setup FOLDER   start using FOLDER (key must be in the keychain)
  cloud.py run [--if-due] back up now, or only if the last one is old
"""
import fcntl
import json
import os
import subprocess
import sys
import time
from pathlib import Path

ARCHIVE = Path(os.environ.get("CLAUDE_ARCHIVE", Path.home() / "ClaudeHistory"))
APP = ARCHIVE / "_app"
CONFIG, STATUS = APP / "cloud.json", APP / "cloud-status.json"
RESTIC = next((p for p in ("/opt/homebrew/bin/restic", "/usr/local/bin/restic") if os.path.exists(p)), None)
EVERY, CHECK = 6 * 3600, 7 * 86400
NAME = "SessionVault Backup"
KEYCMD = "/usr/bin/security find-generic-password -s SessionVault-backup -w"

README = """This folder is an encrypted backup of ~/ClaudeHistory made with restic.
Don't change or delete the files in here.

To get everything back on any Mac (you need the recovery key):
  brew install restic
  restic -r "<this folder>" restore latest --target ~/Restored
"""


def restic(repo, *args):
    if not RESTIC:
        raise RuntimeError("restic is not installed (brew install restic)")
    env = dict(os.environ, RESTIC_PASSWORD_COMMAND=os.environ.get("VAULT_KEYCMD", KEYCMD))
    p = subprocess.run([RESTIC, "-r", str(repo), *args], env=env, capture_output=True,
                       text=True, stdin=subprocess.DEVNULL, timeout=3 * 3600)
    if p.returncode:
        lines = p.stderr.strip().splitlines()
        raise RuntimeError(lines[-1] if lines else f"restic exit {p.returncode}")
    return p.stdout


def read(path):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return {}


def write(path, data):
    APP.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=1))
    os.replace(tmp, path)


def setup(folder):
    folder = Path(folder).expanduser().resolve()
    if not folder.is_dir():
        raise RuntimeError(f"{folder} is not a folder")
    if folder == ARCHIVE.resolve() or ARCHIVE.resolve() in folder.parents:
        raise RuntimeError("the backup can't go inside the archive itself")
    repo = folder / NAME
    if (repo / "config").exists():
        restic(repo, "cat", "config")  # fails if the key is wrong
    else:
        restic(repo, "init")
        (repo / "README.txt").write_text(README)
    write(CONFIG, {"folder": str(folder)})


def run(if_due):
    cfg = read(CONFIG)
    if not cfg:
        return
    st = read(STATUS)
    now = time.time()
    if if_due and now - st.get("last_ok", 0) < EVERY:
        return
    lock = open(APP / ".cloud-lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return
    repo = Path(cfg["folder"]) / NAME
    try:
        # don't create it again here, it may just be an unmounted drive
        if not (repo / "config").exists():
            raise RuntimeError(f"backup folder not found: {repo}")
        # any backup stopped half way leaves a lock, only stale ones are removed
        restic(repo, "unlock")
        restic(repo, "backup", "--exclude", str(ARCHIVE / ".lock"), "--exclude", str(APP / "*.tmp"),
               "--exclude", str(STATUS), "--exclude", str(APP / ".cloud-lock"), str(ARCHIVE))
        if now - st.get("last_check", 0) > CHECK:
            restic(repo, "check")
            st["last_check"] = now
        st.update(last_ok=now, error="")
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as e:
        st["error"] = str(e)
        write(STATUS, st)
        raise RuntimeError(str(e))
    write(STATUS, st)


if __name__ == "__main__":
    try:
        if sys.argv[1:2] == ["setup"] and len(sys.argv) == 3:
            setup(sys.argv[2])
            run(False)
        elif sys.argv[1:2] == ["run"]:
            run("--if-due" in sys.argv)
        else:
            sys.exit(__doc__)
    except (RuntimeError, OSError, ValueError) as e:
        print(time.strftime("%F %T"), "cloud:", e, file=sys.stderr)
        sys.exit(1)
