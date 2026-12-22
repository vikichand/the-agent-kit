#!/usr/bin/env python3
"""the-agent-kit shell set-up repair: remove repeated export lines from this session's set-up files.

A Claude Code SessionStart hook with no matcher, so it runs on startup, resume, clear, compact and fork.
Hooks may write `export` lines to the file named by CLAUDE_ENV_FILE; Claude Code keeps each hook's file as
~/.claude/session-env/<session id>/sessionstart-hook-<n>.sh and runs their contents before every shell
command. The docs tell hooks to append, and a hook that runs on every SessionStart appends the same lines
again each time. In a long session the text outgrows what the shell accepts (Git Bash on Windows cuts off
near 8,186 characters; Linux fails later with E2BIG) and every command fails, even `echo ok`. The agent
cannot repair that from inside the session; a hook process can.

For each sessionstart-hook-*.sh regular file in CLAUDE_ENV_FILE's folder, and only when that folder's
parent is named session-env, it removes a line that is an exact repeat of a later line in the same file,
keeping the last copy, when the line is a simple single-line export: it matches `export NAME=`, has an even
number of unescaped single and double quotes, expands nothing (no `$` or backtick), and no line between it
and its last copy reads $NAME. Every other line stays where it is, repeats included. A file with a heredoc
(`<<`), an unbalanced quote line or a backslash line continuation is left whole, since a line in it may be
part of a value. Files are not compared with each other.

A changed file is written atomically (a temp file in the same folder, then os.replace) with its line
endings kept, and skipped if its size or mtime moved while it was read (another hook may be appending).
Bounded: files over 2 MB are skipped, and at most 50 files are read.

Output is plain stdout, which Claude Code adds to the context: one line when something was removed, naming
at most three variables and never a value or a path; nothing otherwise. Any error leaves the file it hit
as it was, and the hook exits 0 on every path, so it can never block a session.

`--doctor` is for install.sh check: one WARN line when session folders under ~/.claude/session-env have grown
(over 4,000 bytes, or more than half their export lines repeated), at most 500 folders read.

Opt out: AGENT_KIT_NO_ENV_REPAIR=1.
"""
import bisect, glob, os, re, stat, sys, tempfile

EXPORT = re.compile(r"^\s*export\s+([A-Za-z_][A-Za-z0-9_]*)=")
READ = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)")
MAX_BYTES = 2 * 1024 * 1024
MAX_FILES = 50
MAX_DIRS = 500
WARN_BYTES = 4000


def quotes_even(text):
    plain = re.sub(r"\\.", "", text)   # an escaped quote does not open or close anything
    return plain.count("'") % 2 == 0 and plain.count('"') % 2 == 0


def content(line):
    return line.rstrip(b"\r\n").decode("utf-8", "replace")


def dedupe(data):
    """(new bytes, {name: lines removed}), or (data, {}) when the file is left whole."""
    if b"<<" in data:
        return data, {}
    lines = data.splitlines(keepends=True)
    texts = [content(l) for l in lines]
    if any(not quotes_even(t) or t.endswith("\\") for t in texts):
        return data, {}
    last = {t: i for i, t in enumerate(texts)}
    reads = {}   # name -> the lines that read $NAME, built once so a huge file stays linear
    for i, t in enumerate(texts):
        for name in set(READ.findall(t)):
            reads.setdefault(name, []).append(i)
    drop, removed = set(), {}
    for i, t in enumerate(texts):
        m = EXPORT.match(t)
        j = last[t]
        if not m or j == i or "$" in t or "`" in t:
            continue
        name = m.group(1)
        at = reads.get(name, ())
        k = bisect.bisect_right(at, i)
        if k < len(at) and at[k] < j:
            continue
        drop.add(i)
        removed[name] = removed.get(name, 0) + 1
    if not drop:
        return data, {}
    return b"".join(l for i, l in enumerate(lines) if i not in drop), removed


def hook_files(folder):
    out = []
    for p in sorted(glob.glob(os.path.join(glob.escape(folder), "sessionstart-hook-*.sh")))[:MAX_FILES]:
        try:
            st = os.lstat(p)
        except OSError:
            continue
        if stat.S_ISREG(st.st_mode) and st.st_size <= MAX_BYTES:   # never a symlink
            out.append((p, st))
    return out


def repair_file(path, st):
    with open(path, "rb") as f:
        data = f.read()
    new, removed = dedupe(data)
    if not removed:
        return {}
    fd, tmp = tempfile.mkstemp(prefix=".env-repair-", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(new)
        os.chmod(tmp, stat.S_IMODE(st.st_mode))
        now = os.lstat(path)
        if (now.st_size, now.st_mtime_ns) != (st.st_size, st.st_mtime_ns) or len(data) != st.st_size:
            return {}   # another hook wrote to it meanwhile: its turn, not ours
        os.replace(tmp, path)
        tmp = None
    finally:
        if tmp:
            os.remove(tmp)
    return removed


def session_folder():
    env = os.environ.get("CLAUDE_ENV_FILE") or ""
    if not env:
        return None   # Codex and Antigravity have no such file
    folder = os.path.realpath(os.path.dirname(os.path.abspath(env)))
    if os.path.basename(os.path.dirname(folder)) != "session-env" or not os.path.isdir(folder):
        return None
    return folder


def message(removed):
    total = sum(removed.values())
    names = sorted(removed, key=lambda n: -removed[n])
    if len(names) == 1:
        who = "%s was" % names[0]
    elif len(names) <= 3:
        who = "%s and %s were" % (", ".join(names[:-1]), names[-1])
    else:
        who = "%s and %d more were" % (", ".join(names[:3]), len(names) - 3)
    return ("the-agent-kit: removed %d repeated line%s from this session's shell set-up files (%s being added "
            "on every session start). A hook that appends to CLAUDE_ENV_FILE without a matcher is the cause."
            % (total, "" if total == 1 else "s", who))


def repair():
    folder = session_folder()
    if folder is None:
        return
    removed = {}
    for path, st in hook_files(folder):
        try:
            for name, n in repair_file(path, st).items():
                removed[name] = removed.get(name, 0) + n
        except Exception:   # one file's failure leaves that file as it was; the rest still get repaired
            continue
    if removed:
        print(message(removed))


def doctor():
    root = os.path.join(os.path.expanduser("~"), ".claude", "session-env")
    try:
        folders = sorted(e.path for e in os.scandir(root) if e.is_dir(follow_symlinks=False))[:MAX_DIRS]
    except OSError:
        return
    grown = 0
    for folder in folders:
        size = exports = repeats = 0
        for path, st in hook_files(folder):
            size += st.st_size
            try:
                with open(path, "rb") as f:
                    texts = [content(l) for l in f.read().splitlines()]
            except OSError:
                continue
            ex = [t for t in texts if EXPORT.match(t)]
            exports += len(ex)
            repeats += len(ex) - len(set(ex))
        if size > WARN_BYTES or repeats * 2 > exports:
            grown += 1
    if grown:
        print("  WARN: %d Claude Code session%s ha%s grown shell set-up files (a hook appends the same lines on every "
              "start); each repairs itself the next time it starts, resumes or compacts with hooks/env-repair.py "
              "installed" % (grown, "" if grown == 1 else "s", "s" if grown == 1 else "ve"))


if __name__ == "__main__":
    try:
        if "--doctor" in sys.argv:
            doctor()
        elif os.environ.get("AGENT_KIT_NO_ENV_REPAIR") != "1":
            repair()
    except Exception:   # never block a session: a failed repair is silent, not fatal
        pass
    sys.exit(0)
