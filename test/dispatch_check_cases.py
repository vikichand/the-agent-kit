#!/usr/bin/env python3
"""Tests for hooks/dispatch-check.py, the PreToolUse hook that refuses a subagent dispatch which would run on
the lead's model. Run: py -3 test/dispatch_check_cases.py (or python3).
Offline: every case runs with a fake home and project in a temp directory."""
import json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(os.path.dirname(HERE), "hooks", "dispatch-check.py")
TMP = tempfile.mkdtemp(prefix="dispatch-check-")
HOME = os.path.join(TMP, "home")
PROJ = os.path.join(TMP, "proj")
fail = 0


def check(name, ok, detail=""):
    global fail
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else "  " + str(detail)[:600]))
    fail |= not ok


def agent(where, name, frontmatter):
    d = os.path.join(where, ".claude", "agents")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, name + ".md"), "w", encoding="utf-8") as f:
        f.write("---\nname: %s\ndescription: test agent\n%s---\n\nYou do one thing.\n" % (name, frontmatter))


def hook(tool_input=None, tool="Agent", extra=None, raw=None):
    e = {k: v for k, v in os.environ.items()
         if not k.startswith(("CLAUDE_CODE_SUBAGENT_", "AGENT_KIT_NO_DISPATCH"))}
    e.update(HOME=HOME, USERPROFILE=HOME)
    e.update(extra or {})
    data = raw if raw is not None else json.dumps({"hook_event_name": "PreToolUse", "cwd": PROJ,
                                                     "tool_name": tool, "tool_input": tool_input or {}})
    r = subprocess.run([sys.executable, HOOK], input=data, capture_output=True, text=True, encoding="utf-8", env=e)
    return r.stdout, r.returncode


def denied(out):
    try:
        h = json.loads(out)["hookSpecificOutput"]
    except (ValueError, KeyError, TypeError):
        return False
    r = h.get("permissionDecisionReason", "")
    return (h.get("hookEventName") == "PreToolUse" and h.get("permissionDecision") == "deny"
            and r.startswith("the-agent-kit:") and "\n" not in r and "model" in r)


def silent(res):
    return res == ("", 0)


os.makedirs(HOME); os.makedirs(PROJ)
agent(PROJ, "pinned", "model: haiku\n")
agent(PROJ, "unpinned", "tools: Read\n")
agent(PROJ, "inheriting", "model: inherit\n")
agent(HOME, "homepinned", "model: 'sonnet'\n")
agent(HOME, "shadowed", "model: haiku\n")
agent(PROJ, "shadowed", "model: inherit\n")   # the project definition wins over the user's
agent(PROJ, "Explore", "model: haiku\n")
os.makedirs(os.path.join(PROJ, "sub"))

out, rc = hook({"prompt": "find x", "description": "find"})
check("no model and no subagent_type is denied with a one-line reason", denied(out) and rc == 0, out)
reason = json.loads(out)["hookSpecificOutput"]["permissionDecisionReason"] if denied(out) else ""
check("the reason names the fix (model and effort) and no model brand",
      "add model" in reason.lower() and "effort" in reason
      and not any(w in reason.lower() for w in ("sonnet", "opus", "haiku", "fable", "claude-")), reason)
check("general-purpose with no model is denied", denied(hook({"subagent_type": "general-purpose"})[0]))
check("claude with no model is denied", denied(hook({"subagent_type": "claude"})[0]))
check("an empty model string is denied", denied(hook({"subagent_type": "general-purpose", "model": " "})[0]))
check("Plan with no model is denied (it inherits the lead's model)", denied(hook({"subagent_type": "Plan"})[0]))
check("Task, the tool's older name, is checked too", denied(hook({"subagent_type": "general-purpose"}, "Task")[0]))
check("a model on the dispatch passes silently", silent(hook({"subagent_type": "general-purpose", "model": "haiku"})))
check("a fork passes silently", silent(hook({"subagent_type": "fork"})))
check("an unknown named type passes silently (built-in or plugin)", silent(hook({"subagent_type": "web-fetch"})))
check("a project definition with model passes", silent(hook({"subagent_type": "pinned"})))
check("a user definition with a quoted model passes", silent(hook({"subagent_type": "homepinned"})))
check("a project definition without model is denied", denied(hook({"subagent_type": "unpinned"})[0]))
check("a definition with model: inherit is denied", denied(hook({"subagent_type": "inheriting"})[0]))
check("the project definition shadows the user's one", denied(hook({"subagent_type": "shadowed"})[0]))
check("a project definition of a built-in name with a model passes", silent(hook({"subagent_type": "Explore"})))
check("a path-like subagent_type is never read as a file (it would resolve to the inherit definition)",
      silent(hook({"subagent_type": "../agents/inheriting"})))
check("another tool passes silently", silent(hook({"command": "ls"}, "Bash")))
check("malformed stdin passes silently", silent(hook(raw="not json")))
check("empty stdin passes silently", silent(hook(raw="")))
check("a non-object tool_input passes silently", silent(hook(raw='{"tool_name":"Agent","tool_input":"x"}')))
check("the opt-out passes everything", silent(hook({}, extra={"AGENT_KIT_NO_DISPATCH_CHECK": "1"})))
sub = {"CLAUDE_CODE_SUBAGENT_MODEL": "haiku"}
check("CLAUDE_CODE_SUBAGENT_MODEL covers a general-purpose dispatch", silent(hook({"subagent_type": "general-purpose"}, extra=sub)))
check("CLAUDE_CODE_SUBAGENT_MODEL covers a definition without model", silent(hook({"subagent_type": "unpinned"}, extra=sub)))
check("CLAUDE_CODE_SUBAGENT_MODEL does not cover model: inherit", denied(hook({"subagent_type": "inheriting"}, extra=sub)[0]))
check("CLAUDE_CODE_SUBAGENT_MODEL alone does not cover Plan", denied(hook({"subagent_type": "Plan"}, extra=sub)[0]))
force = dict(sub, CLAUDE_CODE_SUBAGENT_MODEL_FORCE="1")
check("CLAUDE_CODE_SUBAGENT_MODEL with _FORCE covers every dispatch",
      silent(hook({"subagent_type": "Plan"}, extra=force)) and silent(hook({"subagent_type": "inheriting"}, extra=force)))
check("effort is advice only: a model without effort passes",
      silent(hook({"subagent_type": "general-purpose", "model": "sonnet"})))

shutil.rmtree(TMP, ignore_errors=True)
sys.exit(1 if fail else 0)
