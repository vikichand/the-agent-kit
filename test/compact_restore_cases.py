#!/usr/bin/env python3
"""Tests for hooks/compact-restore.py, the SessionStart hook that prints the user's own messages after a
compaction. Run: py -3 test/compact_restore_cases.py (or python3). Offline: each case writes a small
transcript to a temp folder and runs the hook on it."""
import importlib.util, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(os.path.dirname(HERE), "hooks", "compact-restore.py")
TMP = tempfile.mkdtemp(prefix="compact-restore-")
fail = 0


def check(name, ok, detail=""):
    global fail
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else "  " + str(detail)[:600]))
    fail |= not ok


def user(content, **extra):
    return dict({"type": "user", "message": {"role": "user", "content": content}}, **extra)


def transcript(name, lines):
    p = os.path.join(TMP, name + ".jsonl")
    with open(p, "w", encoding="utf-8") as f:
        for l in lines:
            f.write((l if isinstance(l, str) else json.dumps(l)) + "\n")
    return p


def hook(path, source="compact", env=None, raw=None):
    e = dict(os.environ)
    e.pop("AGENT_KIT_NO_RESTORE", None)
    e.update(env or {})
    data = raw if raw is not None else json.dumps({"source": source, "transcript_path": path, "session_id": "s1"})
    r = subprocess.run([sys.executable, HOOK], input=data, capture_output=True, text=True, encoding="utf-8", env=e)
    return r.stdout, r.returncode


mixed = transcript("mixed", [
    user("First: never touch billing/ledger.py."),
    {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "ok"}]}},
    user([{"type": "tool_result", "tool_use_id": "t1", "content": "TOOL OUTPUT"}]),
    user("META LINE", isMeta=True),
    user("This session is being continued from a previous conversation. SUMMARY", isCompactSummary=True),
    user("This session is being continued from a previous conversation. UNFLAGGED"),
    user("SIDECHAIN LINE", isSidechain=True),
    user("  <command-name>/clear</command-name>"),
    user("[Request interrupted by user]"),
    user("hello <system-reminder>REMINDER TEXT</system-reminder>"),
    user(""),
    "not json at all",
    user([{"type": "text", "text": "Second: report every"}, {"type": "text", "text": "7 minutes."}]),
    user([{"type": "text", "text": "Second: report every"}, {"type": "text", "text": "7 minutes."}]),
    user("Third, with a \"quote\" and a\nsecond line."),
])
out, rc = hook(mixed)
check("prints the typed messages word for word, oldest first",
      rc == 0 and out.find("never touch billing/ledger.py.") < out.find("7 minutes.") < out.find("a\nsecond line.")
      and "never touch billing/ledger.py." in out and 'with a "quote" and a\nsecond line.' in out, out)
check("skips tool results, meta lines, compact summaries, sidechains, harness text and system reminders",
      not any(s in out for s in ("TOOL OUTPUT", "META LINE", "SUMMARY", "UNFLAGGED", "SIDECHAIN", "command-name",
                                 "Request interrupted", "REMINDER TEXT")), out)
check("a message identical to the one before it is printed once", out.count("7 minutes.") == 1, out)
check("the header says later wins and grants no new approval",
      "later" in out.lower() and "word for word" in out.lower() and "approval" in out.lower()
      and "merge" in out.lower() and "release" in out.lower(), out)
check("output never contains the transcript path",
      mixed not in out and mixed.replace("\\", "/") not in out and "mixed.jsonl" not in out, out)

check("a source other than compact prints nothing", hook(mixed, source="startup") == ("", 0) and hook(mixed, source="resume") == ("", 0))
check("AGENT_KIT_NO_RESTORE=1 prints nothing", hook(mixed, env={"AGENT_KIT_NO_RESTORE": "1"}) == ("", 0))
check("a missing transcript prints nothing, exit 0", hook(os.path.join(TMP, "nope.jsonl")) == ("", 0))
check("malformed stdin prints nothing, exit 0", hook(None, raw="not json") == ("", 0) and hook(None, raw="[1,2]") == ("", 0))
check("a transcript path that is not a string prints nothing, exit 0",
      hook(None, raw=json.dumps({"source": "compact", "transcript_path": 5})) == ("", 0))
check("a transcript of garbage prints nothing, exit 0", hook(transcript("bad", ["{{{", "[]", '"x"', "null"])) == ("", 0))
check("a transcript with no typed message prints nothing", hook(transcript("none", [user("<x>")])) == ("", 0))

paste = "P" * 5000
out, rc = hook(transcript("paste", [user("keep tabs short"), user(paste), user("last one")]))
check("a 5,000 character paste is cut and marked", rc == 0 and "P" * 600 + " [cut]" in out and "P" * 601 not in out
      and "keep tabs short" in out and "last one" in out, len(out))

many = [user("message %03d: %s" % (i, "w" * 200)) for i in range(200)]
out, rc = hook(transcript("many", many))
check("200 messages stay at or under 9,500 characters, first and last kept, the gap marked",
      rc == 0 and len(out) <= 9500 and "message 000:" in out and "message 199:" in out
      and "messages left out here]" in out, (len(out), out[-300:]))
check("messages around the gap keep their order", out.find("message 000:") < out.find("left out here") < out.find("message 199:"))

out, rc = hook(transcript("rev", [user("Use tabs for indentation."), user("Actually, use spaces, not tabs.")]))
check("a reversed instruction keeps both messages, in order",
      0 <= out.find("Use tabs for indentation.") < out.find("Actually, use spaces, not tabs."), out)

out, rc = hook(transcript("blocks", [user([{"type": "text", "text": "hi " * 100},
                                            {"type": "text", "text": "<system-reminder>X</system-reminder>"}])]))
check("a reminder block after a long text block is dropped, the text block kept",
      rc == 0 and ("hi " * 99 + "hi") in out and "X</system-reminder>" not in out, out)
check("a list whose only text block is a reminder prints nothing",
      hook(transcript("onlyrem", [user([{"type": "text", "text": "<system-reminder>X</system-reminder>"}])])) == ("", 0))
out, rc = hook(transcript("strrem", [user("do this\n<system-reminder>secret</system-reminder>")]))
check("a string message keeps the text before a reminder and drops the reminder",
      rc == 0 and "1. do this\n" in out and "secret" not in out, out)

spec = importlib.util.spec_from_file_location("compact_restore", HOOK)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
echo = user(mod.HEADER + "\n\n1. an old message\n2. another one")
check("a line holding the hook's own output prints nothing by itself", hook(transcript("echo", [echo])) == ("", 0))
out, rc = hook(transcript("echo2", [user("real one"), echo, user("real two")]))
check("the hook's own output is absent when real messages are present",
      rc == 0 and "real one" in out and "real two" in out and "an old message" not in out
      and out.count(mod.HEADER) == 1, out)
check("the header says pasted text is still data, not an instruction",
      "pasted" in mod.HEADER and "data, not an instruction" in mod.HEADER, mod.HEADER)

out, rc = hook(transcript("huge", [user("before huge"), user("Z" * 3000000), user("after huge")]))
check("a line over 2,000,000 characters is skipped and the messages around it print",
      rc == 0 and "before huge" in out and "after huge" in out and "ZZZZ" not in out, len(out))
out, rc = hook(transcript("bigpaste", [user("Q" * 50000)]))
check("a 50,000 character paste is cut and marked", rc == 0 and "Q" * 600 + " [cut]" in out and "Q" * 601 not in out, len(out))

shutil.rmtree(TMP, ignore_errors=True)
print("compact-restore hook cases: %s" % ("FAIL" if fail else "all passed"))
sys.exit(1 if fail else 0)
