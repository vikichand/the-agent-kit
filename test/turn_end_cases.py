#!/usr/bin/env python3
"""Tests for hooks/turn-end.py, the Stop hook that sends the agent back once when its last message lists work
still to do, or offers to continue, without saying the user is needed. Run: py -3 test/turn_end_cases.py
Offline: each case runs the hook with JSON on stdin and a clean environment."""
import json, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(os.path.dirname(HERE), "hooks", "turn-end.py")
MARKERS = ("CLAUDE_CODE_CHILD_SESSION", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ATTENDED",
           "CODEX_THREAD_ID", "ANTIGRAVITY_CONVERSATION_ID", "AGENT_KIT_NO_LEFTOVERS_CHECK")
fail = 0
count = 0


def check(name, ok, detail=""):
    global fail, count
    count += 1
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else "  " + str(detail)[:600]))
    fail += not ok


def hook(msg=None, extra=None, env=None, raw=None):
    e = {k: v for k, v in os.environ.items() if k not in MARKERS}
    e.update(CLAUDE_CODE_ENTRYPOINT="cli")
    e.update(env or {})
    data = dict({"session_id": "s1", "hook_event_name": "Stop", "stop_hook_active": False,
                 "last_assistant_message": msg, "background_tasks": []}, **(extra or {}))
    r = subprocess.run([sys.executable, HOOK], input=raw if raw is not None else json.dumps(data),
                       capture_output=True, text=True, encoding="utf-8", env=e)
    return r.stdout, r.returncode


def fired(res):
    out, rc = res
    try:
        d = json.loads(out)
    except ValueError:
        return False
    r = d.get("reason", "")
    return (rc == 0 and sorted(d) == ["decision", "reason"] and d["decision"] == "block"
            and r.startswith("the-agent-kit:") and "\n" not in r)


def silent(res):
    return res == ("", 0)


LEFT = ("Done: the parser now handles empty input, and its tests pass (14 of 14).\n\n"
        "## What's left\n- Update the README section on parsing\n- Add the CHANGELOG entry\n")
OFFER = "The login fix is in and the unit tests pass. Want me to continue with the signup flow?"
NEXT = "Refactor finished; lint is clean.\n\nNext steps:\n1. Run the integration suite\n2. Delete the old helper\n"
FIRES = {"a What's left list": LEFT, "Want me to continue?": OFFER, "a Next steps list": NEXT,
         "a bold Remaining label": "All green.\n\n**Remaining:** wire the hook into install.sh and update the docs.",
         "an offer to do the rest if the user wants": "Phase one is merged. I can do phase two next if you want.",
         "Ready to continue when you are": "The schema is drafted.\n\nReady to continue when you are.",
         "Let me know if you'd like me to": "Tests pass. Let me know if you'd like me to tidy the imports too."}

for name, msg in FIRES.items():
    check("fires on " + name, fired(hook(msg)), hook(msg))
    check("silent when stop_hook_active is true: " + name, silent(hook(msg, {"stop_hook_active": True})),
          hook(msg, {"stop_hook_active": True}))

QUIET = {
    "every leftover marked as the user's": "Built and tested.\n\nLeft, all needing your word: push the branch; "
                                           "release v1.4.0.",
    "What I need from you with numbered questions": "The migration is written and tested on a copy.\n\n"
        "## What I need from you\n1. Run it on production tonight?\n2. Keep the old column for a week?",
    "a leftovers list ending with numbered questions": "Done with the API.\n\nRemaining:\n"
        "1. Should the export include archived rows?\n2. Which date format do your customers expect?",
    "a genuine decision question": "Both stores fit. Which database should this use, Postgres or SQLite?",
    "a plain completion report": "Fixed the off-by-one in the pager; the new test failed before and passes "
                                 "now, and the suite is green (212 of 212).",
    "a progress update ending with the ETA line": "Done: parser. Running now: the suite. Left: docs.\n"
                                                  "Estimated ETA: 20 mins | 3:10pm",
    "the progress hook's quiet phrase": "Only the dev server is left running. No work in progress.",
    "a blocker the agent cannot pass": "What's left:\n- Deploy to staging, which I cannot do without the "
                                       "deploy key.",
    "Remaining: nothing": "All done.\n\nRemaining: nothing.",
    "a sentence that merely starts with Left": "Left the config untouched, as asked. Everything passes.",
    "a Remaining risk line in a completion report": "Shipped.\n\nRemaining risk: low; the fallback is logged.",
    "a choice phrased with want me to": "Both fit. Do you want me to use Postgres or SQLite?",
    "an empty message": "",
}
for name, msg in QUIET.items():
    check("silent on " + name, silent(hook(msg)), hook(msg))

check("silent for a subagent, a headless run and a session another agent started",
      all(silent(r) for r in (hook(LEFT, {"agent_id": "a1"}), hook(LEFT, env={"CLAUDE_CODE_ENTRYPOINT": "sdk-cli"}),
                              hook(LEFT, env={"CLAUDE_CODE_SESSION_ATTENDED": "0"}),
                              hook(LEFT, env={"CODEX_THREAD_ID": "t1"}))))
check("silent while background work is running (the progress hook owns that turn)",
      silent(hook(OFFER, {"background_tasks": [{"id": "b1", "type": "shell", "status": "running"}]})))
check("a finished background task does not silence it",
      fired(hook(OFFER, {"background_tasks": [{"id": "b1", "type": "shell", "status": "completed"}]})))
check("silent with AGENT_KIT_NO_LEFTOVERS_CHECK=1", silent(hook(OFFER, env={"AGENT_KIT_NO_LEFTOVERS_CHECK": "1"})))
check("silent and exit 0 on malformed input",
      all(silent(hook(raw=r)) for r in ("not json", "", "[1, 2]", json.dumps({"last_assistant_message": 7}))))
FILLER = "The tokenizer change touched the parser and its tests, and the suite is green. " * 300
check("fires on a long message whose final paragraph is Want me to continue?",
      fired(hook("Done.\n\n" + FILLER + "\n\nWant me to continue?")))
check("silent on a long message with a leftovers list only in its first lines and a clean completion last "
      "(the intended ceiling: only the last 4,000 characters are read)",
      silent(hook(LEFT + "\n" + FILLER + "\n\nAll of it is done and tested.")))
t0 = time.time()
res = hook("i can do " * 11000)
check("a 100 KB message of repeated 'i can do ' returns in under 2 seconds", silent(res) and time.time() - t0 < 2,
      "%s in %.1fs" % (res, time.time() - t0))

out, rc = hook(OFFER)
check("the output is the documented Stop block shape with one single-line reason",
      fired((out, rc)) and len(out.strip().splitlines()) == 1, out)

print("%d cases, %d failed" % (count, fail))
sys.exit(1 if fail else 0)
