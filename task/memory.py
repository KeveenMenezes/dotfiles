#!/usr/bin/env python3
"""Keeps TASK.md / EPIC.md small: the "## Log" section holds only the newest entries; older ones move, in order,
to LOG.md in the same folder (<id>.log.md beside a vault note <id>.md; never imported into a session). No dependencies.

  memory.py log FILE TEXT [--keep N]           appends "- <now> TEXT" to the Log section, then rotates
  memory.py rotate FILE... [--keep N] [--dry-run]   moves the oldest Log entries beyond N into LOG.md
  memory.py lint FILE... [--task-kb N] [--epic-kb N] [--quiet|--brief]   warns about files over the size limit
  memory.py next FILE < BLOCK                  puts BLOCK (the generated part of "## Next step", between the
                                               <!-- auto:start … --> / <!-- auto:end --> markers) under the agent's
                                               own lines, replacing the old one; an empty BLOCK removes it

An entry is a line starting with "- " plus the lines under it up to the next entry. Nothing is dropped: the
moved entries are appended to LOG.md (whose entries stay in file order) before the memory file is rewritten,
and both writes happen under flock(2) on FILE itself, which is rewritten in place (same inode).
"""
import fcntl
import os
import re
import sys
import time

KEEP = int(os.environ.get("TASK_LOG_KEEP", "8"))
POINTER = "Older entries: LOG.md (`task log` adds one and moves the oldest there)."
POINTER_RE = re.compile(r"^Older entries: \S+ \(`task log` adds one and moves the oldest there\)\.$")


def log_name(path):
    """-> the note's log file name: LOG.md beside a TASK.md / EPIC.md, <id>.log.md beside a vault note <id>.md."""
    b = os.path.basename(path)
    return "LOG.md" if b in ("TASK.md", "EPIC.md") else b[:-3] + ".log.md"


def pointer(path):
    """-> the note's pointer line: LOG.md, or a wikilink [[<id>.log]] in a vault (baton memory.LogRef)."""
    n = log_name(path)
    return POINTER if n == "LOG.md" else POINTER.replace("LOG.md", "[[%s]]" % n[:-3])


def is_epic(path):
    """-> True for an epic's note: EPIC.md, or <id>.md in a vault's epics/<id>/."""
    p = os.path.abspath(path)
    d = os.path.dirname(p)
    b = os.path.basename(p)
    return b == "EPIC.md" or (b == os.path.basename(d) + ".md" and os.path.basename(os.path.dirname(d)) == "epics")
HEAD = re.compile(r"^## ")
LOG_HEAD = re.compile(r"^## Log\s*$")


class Lock:
    def __init__(self, path):
        self.path = path

    def __enter__(self):
        self.fd = os.open(self.path, os.O_RDONLY)
        fcntl.flock(self.fd, fcntl.LOCK_EX)
        return self

    def __exit__(self, *a):
        fcntl.flock(self.fd, fcntl.LOCK_UN)
        os.close(self.fd)


DATED = re.compile(r"^- \d{4}-\d{2}-\d{2}[ :]")


def strays(lines):
    """-> (lines, entries): dated entries an older `>>TASK.md` appended under the repos block of a section that
    follows Log (TASK.md files whose Log is not last); they belong to the Log, in their order."""
    out, found, after = [], [], False
    for l in lines:
        if HEAD.match(l):
            after = False
        elif "<!-- repos:end -->" in l:
            after = True
        elif after and DATED.match(l):
            found.append([l])
            continue
        out.append(l)
    return out, found


def split(lines):
    """-> (before, preamble, entries, trailer, after): the Log section cut into parts; None when there is none."""
    lines, moved_in = strays(lines)
    start = next((i for i, l in enumerate(lines) if LOG_HEAD.match(l)), None)
    if start is None:
        return None
    end = next((i for i in range(start + 1, len(lines)) if HEAD.match(lines[i])), len(lines))
    body = lines[start + 1:end]
    first = next((i for i, l in enumerate(body) if l.startswith("- ")), len(body))
    preamble = [l for l in body[:first] if l.strip() and not POINTER_RE.match(l.strip())]
    entries = []
    for l in body[first:]:
        if l.startswith("- ") or not entries:
            entries.append([l])
        else:
            entries[-1].append(l)
    if moved_in:  # by day (stable): they were appended at the end of the file whatever the Log held then
        entries = sorted(entries + moved_in, key=lambda e: e[0][2:12] if DATED.match(e[0]) else "")
    trailer = []
    if entries:
        last = entries[-1]
        while len(last) > 1 and not last[-1].strip():
            trailer.insert(0, last.pop())
    elif end < len(lines):
        trailer = ["\n"]
    if end < len(lines) and not trailer:
        trailer = ["\n"]
    return lines[:start + 1], preamble, entries, trailer, lines[end:]


def log_path(path):
    return os.path.join(os.path.dirname(os.path.abspath(path)), log_name(path))


def rebuild(before, preamble, entries, trailer, after, has_log, ptr=POINTER):
    pre = list(preamble) + ([ptr + "\n"] if has_log else [])
    out = before + pre + [l for e in entries for l in e]
    if out and not out[-1].endswith("\n"):
        out[-1] += "\n"
    return out + trailer + after


def rotate_locked(path, keep, dry):
    """-> (size before, size after, moved entries); writes LOG.md first, then FILE (unless dry)."""
    with open(path, encoding="utf-8") as f:
        text = f.read()
    lines = text.splitlines(keepends=True)
    parts = split(lines)
    lp = log_path(path)
    if parts is None:
        return len(text.encode()), len(text.encode()), 0
    before, preamble, entries, trailer, after = parts
    moved = entries[:-keep] if keep > 0 and len(entries) > keep else []
    kept = entries[len(moved):]
    has_log = os.path.exists(lp) or bool(moved)
    new = "".join(rebuild(before, preamble, kept, trailer, after, has_log, pointer(path)))
    if not dry and moved:
        fresh = not os.path.exists(lp) or os.path.getsize(lp) == 0
        chunk = "".join(l if l.endswith("\n") else l + "\n" for e in moved for l in e)
        with open(lp, "a", encoding="utf-8") as f:
            if fresh:
                f.write("# Log — %s\n\nOlder entries of %s's Log, oldest first. Not imported into sessions.\n\n"
                        % (os.path.basename(os.path.dirname(os.path.abspath(path))), os.path.basename(path)))
            f.write(chunk)
            f.flush()
            os.fsync(f.fileno())
    if not dry and new != text:
        write(path, new)
    return len(text.encode()), len(new.encode()), len(moved)


def write(path, text):
    with open(path, "r+", encoding="utf-8") as f:  # in place: the lock (and the inode) stay valid
        f.write(text)
        f.truncate()


def cmd_log(path, text, keep):
    stamp = time.strftime("%Y-%m-%d %H:%M")
    entry = ["- %s %s\n" % (stamp, l) if i == 0 else "  %s\n" % l for i, l in enumerate(text.strip().splitlines())]
    with Lock(path):
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines(keepends=True)
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        parts = split(lines)
        if parts is None:
            lines += (["\n"] if lines and lines[-1].strip() else []) + ["## Log\n"] + entry
        else:
            before, preamble, entries, trailer, after = parts
            entries.append(entry)
            lines = rebuild(before, preamble, entries, trailer, after, os.path.exists(log_path(path)), pointer(path))
        write(path, "".join(lines))
        rotate_locked(path, keep, False)


AUTO_START, AUTO_END = "<!-- auto:start", "<!-- auto:end"
NEXT_HEAD = re.compile(r"^## Next step\s*$")


def next_block(lines, block):
    """lines of a memory file -> the same lines with the "## Next step" generated block replaced by block (a list of
    lines, maybe empty); the agent's own lines stay first. None when the file has no Next step section."""
    try:
        start = next(i for i, l in enumerate(lines) if NEXT_HEAD.match(l))
    except StopIteration:
        return None
    end = next((i for i in range(start + 1, len(lines)) if HEAD.match(lines[i])), len(lines))
    body, inside = [], False
    for l in lines[start + 1:end]:
        if l.startswith(AUTO_START):
            inside = True
        elif inside and l.startswith(AUTO_END):
            inside = False
        elif not inside:
            body.append(l)
    while body and not body[-1].strip():
        body.pop()
    new = body + (["\n"] if body and block else []) + block + ["\n", "\n"]
    return lines[:start + 1] + new + lines[end:]


def cmd_next(path, text):
    block = [l + "\n" for l in text.strip("\n").splitlines()] if text.strip() else []
    with Lock(path):
        with open(path, encoding="utf-8") as f:
            old = f.read()
        lines = old.splitlines(keepends=True)
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        new = next_block(lines, block)
        if new is not None and "".join(new) != old:
            write(path, "".join(new))


def sections(path):
    """-> [(bytes, heading)] of the file's "## " sections, biggest first."""
    out, cur, n = [], None, 0
    with open(path, encoding="utf-8") as f:
        for l in f:
            if HEAD.match(l):
                if cur:
                    out.append((n, cur))
                cur, n = l[3:].strip(), 0
            n += len(l.encode())
    if cur:
        out.append((n, cur))
    return sorted(out, reverse=True)


def cmd_lint(paths, task_kb, epic_kb, quiet, brief=False):
    over = 0
    for p in paths:
        size = os.path.getsize(p)
        limit = (epic_kb if is_epic(p) else task_kb) * 1024
        if size <= limit:
            if not quiet:
                print("ok   %5.1f KB  %s" % (size / 1024, p))
            continue
        over += 1
        top = ", ".join("%s %.1f KB" % (h, b / 1024) for b, h in sections(p)[:3])
        if brief:
            print("%s is %.1f KB (limit %d KB; biggest: %s)" % (os.path.basename(p), size / 1024, limit // 1024, top))
            continue
        print("over %5.1f KB (limit %d KB)  %s — biggest: %s" % (size / 1024, limit // 1024, p, top))
    return 1 if over else 0


def main(argv):
    if not argv:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    cmd, rest = argv[0], argv[1:]

    def opt(name, default):
        if name in rest:
            i = rest.index(name)
            v = rest[i + 1]
            del rest[i:i + 2]
            return v
        return default

    def flag(name):
        if name in rest:
            rest.remove(name)
            return True
        return False

    keep = int(opt("--keep", KEEP))
    if cmd == "log":
        if len(rest) != 2:
            print("usage: memory.py log FILE TEXT [--keep N]", file=sys.stderr)
            return 2
        cmd_log(rest[0], rest[1], keep)
        return 0
    if cmd == "rotate":
        dry = flag("--dry-run")
        for p in rest:
            with Lock(p):
                a, b, m = rotate_locked(p, keep, dry)
            print("%s\t%d\t%d\t%d" % (p, a, b, m))
        return 0
    if cmd == "next":
        if len(rest) != 1:
            print("usage: memory.py next FILE < BLOCK", file=sys.stderr)
            return 2
        cmd_next(rest[0], sys.stdin.read())
        return 0
    if cmd == "lint":
        task_kb = int(opt("--task-kb", os.environ.get("TASK_MD_MAX_KB", "12")))
        epic_kb = int(opt("--epic-kb", os.environ.get("EPIC_MD_MAX_KB", "10")))
        quiet, brief = flag("--quiet"), flag("--brief")
        return cmd_lint(rest, task_kb, epic_kb, quiet or brief, brief)
    print("memory.py: unknown command %s" % cmd, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
