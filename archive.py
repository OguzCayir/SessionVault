#!/usr/bin/env python3
"""Copy Claude Code history into an archive that is never pruned.

Nothing in the archive is deleted. If a source file grows, only the new part is
appended. If it was rewritten or shortened, the old copy is kept in _versions.
"""
import fcntl
import json
import os
import shutil
import sys
import time
from pathlib import Path

SRC = Path(os.environ.get("CLAUDE_SRC", Path.home() / ".claude"))
DST = Path(os.environ.get("CLAUDE_ARCHIVE", Path.home() / "ClaudeHistory"))
ITEMS = ["projects", "history.jsonl", "plans", "file-history", "paste-cache"]
CHUNK = 1 << 20


def is_prefix(old, new):
    """True if the bytes of old are the start of new."""
    with open(old, "rb") as a, open(new, "rb") as b:
        while True:
            x = a.read(CHUNK)
            if not x:
                return True
            if b.read(len(x)) != x:
                return False


def copy_new(src, dst):
    tmp = dst.with_name(dst.name + ".part")
    shutil.copy2(src, tmp)
    os.replace(tmp, dst)


def keep_version(dst):
    rel = dst.relative_to(DST)
    base = DST / "_versions" / rel.parent
    base.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    out, n = base / f"{rel.name}.{stamp}", 1
    while out.exists():
        out, n = base / f"{rel.name}.{stamp}-{n}", n + 1
    os.rename(dst, out)


def archive(src, dst):
    s = src.stat()
    if not dst.exists():
        dst.parent.mkdir(parents=True, exist_ok=True)
        copy_new(src, dst)
        return "new"
    d = dst.stat()
    if s.st_size == d.st_size and int(s.st_mtime) == int(d.st_mtime):
        return None
    if s.st_size >= d.st_size and is_prefix(dst, src):
        if s.st_size > d.st_size:
            with open(src, "rb") as a, open(dst, "ab") as b:
                a.seek(d.st_size)
                shutil.copyfileobj(a, b, CHUNK)
                b.flush()
                os.fsync(b.fileno())
        os.utime(dst, (s.st_atime, s.st_mtime))
        return "grown"
    keep_version(dst)
    copy_new(src, dst)
    return "rewritten"


def deleted():
    """Sessions deleted in the app. They must not be copied back."""
    try:
        return {d["id"] for d in json.loads((DST / "_app" / "deleted.json").read_text())}
    except (OSError, ValueError, KeyError, TypeError):
        return set()


def session_of(rel):
    """projects/<folder>/<id>.jsonl, projects/<folder>/<id>/... or file-history/<id>/..."""
    p = rel.parts
    if p[0] == "projects" and len(p) > 2:
        return p[2].removesuffix(".jsonl")
    return p[1] if p[0] == "file-history" and len(p) > 1 else None


def files():
    for item in ITEMS:
        p = SRC / item
        if p.is_file():
            yield p
        elif p.is_dir():
            for root, _, names in os.walk(p):
                for n in names:
                    f = Path(root) / n
                    if n != ".DS_Store" and f.is_file() and not f.is_symlink():
                        yield f


def main():
    DST.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock = open(DST / ".lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return 0
    counts, errors = {}, 0
    skip = deleted()
    for f in files():
        if session_of(f.relative_to(SRC)) in skip:
            continue
        try:
            r = archive(f, DST / f.relative_to(SRC))
            if r:
                counts[r] = counts.get(r, 0) + 1
        except FileNotFoundError:
            pass  # removed while we were running
        except OSError as e:
            errors += 1
            print(f"{f}: {e}", file=sys.stderr)
    if counts or errors:
        print(time.strftime("%F %T"), counts, f"errors={errors}", flush=True)
    if errors or not (SRC / "projects").is_dir():
        return 1
    (DST / ".last-ok").touch()  # the app shows this time
    if "CLAUDE_ARCHIVE" not in os.environ:
        import cloud
        try:
            cloud.run(if_due=True)
        except (RuntimeError, ValueError) as e:
            print(time.strftime("%F %T"), "cloud:", e, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
