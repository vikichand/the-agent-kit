#!/usr/bin/env python3
"""Tests for hooks/env-repair.py, the SessionStart hook that removes repeated export lines from the
session's shell set-up files (CLAUDE_ENV_FILE's folder). Run: py -3 test/env_repair_cases.py (or python3).
Offline: every case builds a fake home with a .claude/session-env folder in a temp directory."""
import os, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(os.path.dirname(HERE), "hooks", "env-repair.py")
TMP = tempfile.mkdtemp(prefix="env-repair-")
fail = 0


def check(name, ok, detail=""):
    global fail
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else "  " + str(detail)[:600]))
    fail |= not ok


def session(name, files, parent="session-env"):
    """A session folder holding files {name: bytes}; returns the folder."""
    d = os.path.join(TMP, name, ".claude", parent, "sess-1234")
    os.makedirs(d)
    for n, data in files.items():
        with open(os.path.join(d, n), "wb") as f:
            f.write(data)
    return d


def read(d, n):
    with open(os.path.join(d, n), "rb") as f:
        return f.read()


def hook(env_file, extra=None, args=()):
    e = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_ENV_FILE", "AGENT_KIT_NO_ENV_REPAIR")}
    if env_file is not None:
        e["CLAUDE_ENV_FILE"] = env_file
    e.update(extra or {})
    r = subprocess.run([sys.executable, HOOK] + list(args), input='{"source":"compact"}', capture_output=True,
                       text=True, encoding="utf-8", env=e)
    return r.stdout, r.returncode


def sourced(path):
    """The exported variables after `sh` sources the file, or None when no sh is available."""
    sh = shutil.which("sh")
    if not sh:
        return None
    r = subprocess.run([sh, "-c", '. "$1" && env', "x", path.replace("\\", "/")], capture_output=True, text=True)
    return sorted(l for l in r.stdout.splitlines() if l.startswith(("AK_", "CODEX_")))


# ---- repeats are removed, last copy kept --------------------------------------------------------
grown = (b"export CODEX_COMPANION_SESSION_ID='abc'\n"
         b"export AK_ONE=1\n"
         b"# a comment\n"
         b"export AK_TWO=\"two words\"\n") * 10 + b"export AK_ONE=2\nexport AK_ONE=1\n"
d = session("grown", {"sessionstart-hook-1.sh": grown, "sessionstart-hook-2.sh": b"export AK_ONE=1\n"})
before = sourced(os.path.join(d, "sessionstart-hook-1.sh"))
out, rc = hook(os.path.join(d, "sessionstart-hook-2.sh"))
after_bytes = read(d, "sessionstart-hook-1.sh")
check("repeats within a file are removed, the last copy kept and the survivors' order preserved",
      rc == 0 and after_bytes == b"# a comment\n" * 9 + b"export CODEX_COMPANION_SESSION_ID='abc'\n# a comment\n"
      b"export AK_TWO=\"two words\"\nexport AK_ONE=2\nexport AK_ONE=1\n", after_bytes)
check("the exported values are the same when sh sources the file before and after",
      before != [] and before == sourced(os.path.join(d, "sessionstart-hook-1.sh")), (before, sourced(os.path.join(d, "sessionstart-hook-1.sh"))))
check("a line repeated across files, not within one, is left (no dedupe across files)",
      read(d, "sessionstart-hook-2.sh") == b"export AK_ONE=1\n")
check("one line says how many were removed and names at most three variables",
      out.count("\n") == 1 and "removed 28 repeated lines" in out and "CODEX_COMPANION_SESSION_ID" in out
      and "CLAUDE_ENV_FILE" in out, out)
check("the message holds no path and no value",
      "sess-1234" not in out and TMP not in out and "session-env" not in out and "abc" not in out
      and "two words" not in out, out)
check("a second run finds nothing and prints nothing", hook(os.path.join(d, "sessionstart-hook-2.sh")) == ("", 0))

# ---- untouched files ----------------------------------------------------------------------------
clean = b"export AK_A=1\nexport AK_B=2\n"
d = session("clean", {"sessionstart-hook-0.sh": clean})
p = os.path.join(d, "sessionstart-hook-0.sh")
old = time.time() - 3600
os.utime(p, (old, old))
m0 = os.stat(p).st_mtime_ns
out, rc = hook(p)
check("a file with no repeats is not rewritten (mtime unchanged), nothing printed",
      (out, rc) == ("", 0) and os.stat(p).st_mtime_ns == m0 and read(d, "sessionstart-hook-0.sh") == clean, out)

other = b"if [ -n \"$X\" ]; then\n  echo hi\nfi\n" * 2 + b"\n\n# same\n# same\nsource ./env.sh\nsource ./env.sh\n"
multi = b"export AK_M=\"line one\nexport AK_N=1\nline two\"\nexport AK_N=1\n"
heredoc = b"export AK_H=1\nexport AK_H=1\ncat <<EOF > x\nexport AK_H=1\nEOF\n"
d = session("other", {"sessionstart-hook-0.sh": b"export AK_O=1\n" + other + b"export AK_O=1\n",
                      "sessionstart-hook-1.sh": heredoc, "sessionstart-hook-2.sh": multi})
hook(os.path.join(d, "sessionstart-hook-0.sh"))
check("non-export lines are left where they are, repeats included",
      read(d, "sessionstart-hook-0.sh") == other + b"export AK_O=1\n", read(d, "sessionstart-hook-0.sh"))
check("a file containing a heredoc is left byte for byte", read(d, "sessionstart-hook-1.sh") == heredoc)
check("a file with a multi-line quoted value is left byte for byte", read(d, "sessionstart-hook-2.sh") == multi)

refs = b"export AK_R=1\nexport AK_S=\"$AK_R\"\nexport AK_R=1\nexport AK_P=\"$PATH:/x\"\nexport AK_P=\"$PATH:/x\"\n"
d = session("refs", {"sessionstart-hook-0.sh": refs})
hook(os.path.join(d, "sessionstart-hook-0.sh"))
check("a repeat that a line between the copies reads, and a line that expands a variable, are kept",
      read(d, "sessionstart-hook-0.sh") == refs, read(d, "sessionstart-hook-0.sh"))

big = b"export AK_BIG=1\nexport AK_OTHER=\"$HOME\"\n" * 40000   # 1.6 MB, under the 2 MB limit
d = session("big", {"sessionstart-hook-0.sh": big})
t0 = time.time()
hook(os.path.join(d, "sessionstart-hook-0.sh"))
check("80,000 lines are repaired in linear time, well inside the hook's time limit",
      time.time() - t0 < 5 and read(d, "sessionstart-hook-0.sh").count(b"export AK_BIG=1\n") == 1,
      "%.1fs" % (time.time() - t0))

crlf = b"export AK_C=1\r\nexport AK_D=2\r\nexport AK_C=1\r\nexport AK_D=2"
d = session("crlf", {"sessionstart-hook-0.sh": crlf})
hook(os.path.join(d, "sessionstart-hook-0.sh"))
check("CRLF line endings and a missing final newline are preserved",
      read(d, "sessionstart-hook-0.sh") == b"export AK_C=1\r\nexport AK_D=2", read(d, "sessionstart-hook-0.sh"))

# ---- refusals -----------------------------------------------------------------------------------
dup = b"export AK_X=1\nexport AK_X=1\n"
check("CLAUDE_ENV_FILE unset: no output, exit 0", hook(None) == ("", 0))
check("CLAUDE_ENV_FILE empty: no output, exit 0", hook("") == ("", 0))
d = session("elsewhere", {"sessionstart-hook-0.sh": dup}, parent="not-session-env")
out, rc = hook(os.path.join(d, "sessionstart-hook-0.sh"))
check("a folder whose parent is not session-env is not touched",
      (out, rc) == ("", 0) and read(d, "sessionstart-hook-0.sh") == dup, out)
d = session("names", {"other.sh": dup, "sessionstart-hook-0.txt": dup, "sessionstart-hook-1.sh": dup})
hook(os.path.join(d, "sessionstart-hook-1.sh"))
check("only files named sessionstart-hook-*.sh are touched",
      read(d, "other.sh") == dup and read(d, "sessionstart-hook-0.txt") == dup
      and read(d, "sessionstart-hook-1.sh") == b"export AK_X=1\n")
d = session("optout", {"sessionstart-hook-0.sh": dup})
out, rc = hook(os.path.join(d, "sessionstart-hook-0.sh"), {"AGENT_KIT_NO_ENV_REPAIR": "1"})
check("AGENT_KIT_NO_ENV_REPAIR=1 changes nothing and prints nothing",
      (out, rc) == ("", 0) and read(d, "sessionstart-hook-0.sh") == dup, out)

target = os.path.join(TMP, "target.sh")
with open(target, "wb") as f:
    f.write(dup)
d = session("link", {})
try:
    os.symlink(target, os.path.join(d, "sessionstart-hook-0.sh"))
    linked = True
except (OSError, NotImplementedError):
    linked = False   # Windows without symlink rights: nothing to test here
if linked:
    hook(os.path.join(d, "sessionstart-hook-0.sh"))
    with open(target, "rb") as f:
        check("a symlink named like a hook file is not followed", f.read() == dup)
else:
    print("SKIP: symlink case (this machine cannot create symlinks)")

# ---- install.sh check's finding (--doctor) ------------------------------------------------------
def doctor(home):
    e = {k: v for k, v in os.environ.items() if k != "CLAUDE_ENV_FILE"}
    e.update(HOME=home, USERPROFILE=home)
    return hook(None, e, ["--doctor"])


h = os.path.join(TMP, "dochealthy")
session("dochealthy", {"sessionstart-hook-0.sh": b"export AK_A=1\nexport AK_B=2\n"})
check("check: a healthy session-env prints nothing", doctor(h) == ("", 0), doctor(h))
h = os.path.join(TMP, "docbad")
session("docbad", {"sessionstart-hook-0.sh": b"export AK_A=1\n" * 4 + b"export AK_B=2\n"})
os.makedirs(os.path.join(h, ".claude", "session-env", "sess-big"))
with open(os.path.join(h, ".claude", "session-env", "sess-big", "sessionstart-hook-0.sh"), "wb") as f:
    f.write(b"".join(b"export AK_V%d=1\n" % i for i in range(400)))
out, rc = doctor(h)
check("check: oversized or mostly repeated folders give one WARN line with the count of sessions",
      rc == 0 and out.count("\n") == 1 and out.lstrip().startswith("WARN:") and "2 " in out
      and "sess-" not in out and "AK_" not in out, out)
check("check: no session-env folder prints nothing", doctor(os.path.join(TMP, "nowhere")) == ("", 0))

shutil.rmtree(TMP, ignore_errors=True)
sys.exit(1 if fail else 0)
