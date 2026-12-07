#!/usr/bin/env python3
"""the-agent-kit dispatch check: refuse a subagent dispatch that would silently run on the lead's model.

A Claude Code PreToolUse hook with matcher `Agent|Task` (the tool was named Task before v2.1.63). The
orchestration skill says to name the model and effort on every dispatch, and a written rule did not hold:
most dispatches in a real history named no model. A subagent that names none follows Claude Code's model
order (the dispatch's `model`, the definition's `model`, CLAUDE_CODE_SUBAGENT_MODEL, then the lead's model),
so it usually lands on the lead's model, the most expensive choice in the session.

It denies, with one line saying what to add, when the dispatch has no `model` and the model order would
reach the lead's model: no subagent_type, `general-purpose` or `claude` (none of their own), `Explore` or
`Plan` (the docs say they follow the parent; CLAUDE_CODE_SUBAGENT_MODEL alone does not move them), or a
definition found in <cwd>/.claude/agents/<name>.md, else ~/.claude/agents/<name>.md, whose frontmatter has
no `model` or `model: inherit`. It allows a fork (it always shares the lead's model and prompt cache; a
model there is ignored), any other name with no definition found (built-in and plugin agents carry their
own model; it fails open), and everything when CLAUDE_CODE_SUBAGENT_MODEL is set with
CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1.

Effort is advice in the reason, never enforced: the dispatch's `effort` parameter needs Claude Code v2.1.292
or later and the hook cannot see the version, so requiring it would block every subagent on an older one.

Known ceiling: definitions are looked up by file name in those two folders only; one in a nested folder,
named differently from its file, from --agents, managed settings or a plugin is not found and passes.

Any error or unreadable input prints nothing and exits 0, so it never blocks a dispatch by accident.
Opt out: AGENT_KIT_NO_DISPATCH_CHECK=1.
"""
import json, os, re, sys

TOOLS = ("Agent", "Task")
NO_OWN_MODEL = ("", "general-purpose", "claude")
FOLLOWS_PARENT = ("explore", "plan")
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:-]*$")
REASON = ("the-agent-kit: this subagent names no model, so it would run on the lead's model. Add model "
          "(and effort) to the dispatch: a small fast model for lookups, the mid tier for a specified build, "
          "the top tier only to judge.")


def definition_model(cwd, name):
    """The definition's model value ('' when it has none), or None when no definition file is found."""
    if not NAME.match(name) or ".." in name:
        return None
    for base in ([cwd] if cwd else []) + [os.path.expanduser("~")]:
        path = os.path.join(base, ".claude", "agents", name + ".md")
        if not os.path.isfile(path):
            continue
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read(65536).splitlines()
        if not lines or lines[0].strip() != "---":
            return ""
        for line in lines[1:]:
            if line.strip() == "---":
                break
            m = re.match(r"^model\s*:\s*(.*?)\s*(?:#.*)?$", line)
            if m:
                return m.group(1).strip("'\"").strip()
        return ""
    return None


def main():
    if os.environ.get("AGENT_KIT_NO_DISPATCH_CHECK") == "1":
        return
    data = json.load(sys.stdin)
    ti = data.get("tool_input")
    if data.get("tool_name") not in TOOLS or not isinstance(ti, dict):
        return
    model = ti.get("model")
    if isinstance(model, str) and model.strip():
        return
    kind = ti.get("subagent_type")
    kind = kind.strip() if isinstance(kind, str) else ""
    env_model = os.environ.get("CLAUDE_CODE_SUBAGENT_MODEL", "").strip()
    if kind == "fork" or (env_model and os.environ.get("CLAUDE_CODE_SUBAGENT_MODEL_FORCE") == "1"):
        return
    cwd = data.get("cwd") if isinstance(data.get("cwd"), str) else ""
    found = definition_model(cwd, kind) if kind else None
    if found is not None:
        if found == "inherit" or (not found and not env_model):
            deny()
        return
    if kind.lower() in FOLLOWS_PARENT or (kind in NO_OWN_MODEL and not env_model):
        deny()


def deny():
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": REASON}}))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass   # fail open: a broken check must never stop a dispatch
    sys.exit(0)
