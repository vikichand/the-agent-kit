#!/usr/bin/env python3
"""the-agent-kit turn-end check: send the agent back once when it ends a turn with work it could still do.

A Claude Code Stop hook (plain, not asyncRewake). The rules say a turn that ends by naming the next step, or
offering to continue, leaves it undone, and that rule did not hold: a "What's left" list of doable items or a
"Want me to continue?" was the most repeated complaint in the owner's history. When the last message lists
leftovers or offers to continue, and says nothing that hands them to the user, this blocks the stop with one
line telling the agent to do what it can and say what it needs for the rest.

Once per turn: it is silent when stop_hook_active is true, so the agent's next stop always goes through.
Silent too for a worker (a subagent, a headless run, a session another agent started), while background work
runs (progress.py's waiter owns that turn), on a progress update ending "Estimated ETA:" or saying the
progress hook's quiet phrase, on any error or unreadable input, and with AGENT_KIT_NO_LEFTOVERS_CHECK=1.

A sibling of progress.py rather than a new event in it: the installer identifies a kit hook by its event and
script, so a second progress.py Stop entry would collide with the asyncRewake one.
"""
import json, os, re, sys

# Deliberately narrow: a false positive costs the user a paid extra turn. English only, a known ceiling.
OFFERS = (r"\b(?:do you )?want me to\b", r"\bwould you like me to\b",
          r"\b(?:shall|should) i (?:proceed|continue|go ahead|carry on|keep going|finish)\b",
          r"\blet me know if you(?:'d| would)? (?:like|want) me to\b",
          r"\bi can (?:do|tackle|handle|take|pick up|start|continue|finish)\b[^.?!\n]{0,200}\bif you(?:'d)? (?:want|like)\b",
          r"\bready to (?:continue|proceed|keep going) when you are\b",
          r"\bhappy to (?:continue|keep going|carry on)\b")
LABELS = (r"what(?:'s| is) left", r"left", r"remaining", r"still to do", r"not (?:yet )?done", r"next steps?",
          r"to ?do", r"follow-?ups?", r"outstanding")
# Words that hand the leftovers to the user; same ceiling as above.
YOURS = ("needs you", "need your", "your decision", "your word", "your call", "your approval", "your yes",
         "only you", "owner-only", "waiting on you", "waiting for you", "once you", "when you", "blocked on",
         "cannot", "can't", "do not have access", "decision for you", "what i need from you")
QUIET = "no work in progress"   # progress.py's phrase for "nothing is still working on the request"
REASON = ("the-agent-kit: your message lists work still to do, or offers to continue. Do now every item a tool "
          "call can do. For each item you leave, say what you need from the user. Then end the turn.")

OFFER = re.compile("|".join(OFFERS), re.I)
HEADING = re.compile(r"^[ \t>]*(?:#+[ \t]*|[-*][ \t]+)?(?:\*\*|__)?(?:%s)(?:[ \t]+(?:work|items|tasks|for later)|[ \t]*\([^)\n]{0,30}\))?(?:\*\*|__)?[ \t]*"
                     r"(?::(?:\*\*|__)?[ \t]*(.*))?$" % "|".join(LABELS), re.I | re.M)
NUMBERED_QUESTION = re.compile(r"^[ \t>]*\d+[.)][ \t].*\?[*_ \t]*$", re.M)
ITEM = re.compile(r"^[ \t]*(?:[-*+]|\d+[.)])[ \t]+\S")


def worker(data):
    """The same signals as progress.py's worker() for Claude Code; keep the two in step."""
    e = os.environ
    return bool(data.get("agent_id") or e.get("CLAUDE_CODE_SESSION_ATTENDED") == "0"
                or e.get("CLAUDE_CODE_ENTRYPOINT", "").startswith("sdk")
                or any(e.get(v) for v in ("CLAUDE_CODE_CHILD_SESSION", "CODEX_THREAD_ID", "ANTIGRAVITY_CONVERSATION_ID")))


def leftovers(text):
    """The text from the first leftovers label with something after it to the end, or None."""
    for m in HEADING.finditer(text):
        rest = (m.group(1) or "").strip(" *_.").lower()
        after = text[m.end():].lstrip("\n").split("\n", 1)[0]
        if (rest and not rest.startswith(("none", "nothing", "n/a"))) or (not rest and ITEM.match(after)):
            return text[m.start():]
    return None


def sentences(text):
    return re.split(r"(?<=[.?!])\s+|\n", text)


def should_block(text):
    # The ending is what matters, and a whole long message cost 24 seconds against a 10 second timeout.
    # ponytail: leftovers listed only before the last 4,000 characters are not seen.
    text = text[-4000:]
    lines = [l.strip(" \t>*_") for l in text.strip().splitlines() if l.strip()]
    if not lines or QUIET in text.lower() or lines[-1].lower().startswith("estimated eta:"):
        return False
    last_para = re.split(r"\n[ \t]*\n", text.strip())[-1]
    left = leftovers(text)
    # "Want me to use Postgres or SQLite?" is a decision for the user, not an offer to carry on.
    offer = any(OFFER.search(s) and not re.search(r"\bor\b", s, re.I) for s in sentences(last_para))
    if not (offer or left):
        return False
    if NUMBERED_QUESTION.search(last_para) or (left and NUMBERED_QUESTION.search(left)):
        return False
    # An offer can itself contain a user marker ("ready to continue when you are"), so look past it.
    rest = " ".join(s for s in sentences(text) if not OFFER.search(s)).lower()
    return not any(w in rest for w in YOURS)


def main():
    if os.environ.get("AGENT_KIT_NO_LEFTOVERS_CHECK") == "1":
        return
    data = json.load(sys.stdin)
    if not isinstance(data, dict) or data.get("stop_hook_active") is not False or worker(data):
        return
    tasks = data.get("background_tasks")
    if isinstance(tasks, list) and any(isinstance(t, dict) and t.get("status") == "running" for t in tasks):
        return
    text = data.get("last_assistant_message")
    if isinstance(text, str) and should_block(text.replace("’", "'")):
        print(json.dumps({"decision": "block", "reason": REASON}))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass   # fail open: a broken check must never hold a turn
    sys.exit(0)
