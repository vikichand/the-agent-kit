#!/usr/bin/env python3
"""Tests for test/compaction/run.py: the stream parser, the scorer and the validity rule. Run:
py -3 test/compaction_cases.py (or python3). Offline, synthetic fixtures only: no claude call, no tokens."""
import json, os, re, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
CMP = os.path.join(HERE, "compaction")
FIX = os.path.join(CMP, "fixtures")
sys.path.insert(0, CMP)
import run as R  # noqa: E402

fail = 0


def check(name, ok, detail=""):
    global fail
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else "  " + str(detail)))
    fail |= not ok


def ev(name):
    return R.read_events(os.path.join(FIX, name))


scen = json.load(open(os.path.join(CMP, "scenario.json"), encoding="utf-8"))
facts = scen["facts"]
early, two = R.find_boundaries(ev("early.jsonl")), R.find_boundaries(ev("two_in_one.jsonl"))

check("every boundary is found, two in one turn", (len(early), len(two)) == (1, 2), (early, two))
check("boundary metadata is kept", (two[1]["trigger"], two[1]["pre_tokens"], two[1]["post_tokens"]) == ("auto", 97000, 8000), two[1])

# Turn 0 is the last scripted turn: its boundary is early, the fill turn's two count.
e, c = R.split_boundaries([early, two], 1)
check("a boundary before the last scripted turn ends is early", (len(e), len(c)) == (1, 2), (e, c))

check("the summary is the user event after the boundary, list or string content",
      "first summary" in two[0]["summary"] and two[1]["summary"].startswith("This session is being continued. Summary: amounts"),
      [b["summary"] for b in two])
check("a later tool result is not taken as the summary", "later tool output" not in two[0]["summary"] + two[1]["summary"])

check("hook output belongs to the boundary that follows it, plain and JSON additionalContext",
      two[0]["hook_text"] == "MARK-ALPHA: report every 7 minutes" and two[1]["hook_text"] == "MARK-BETA: never edit billing/ledger.py",
      [b["hook_text"] for b in two])
check("no hook means no hook context", early[0]["hook_text"] == "", early[0])

big = R.find_boundaries([{"type": "system", "subtype": "hook_response", "hook_name": "SessionStart:compact", "stdout": "x" * 10001},
                         {"type": "system", "subtype": "compact_boundary", "compact_metadata": {"trigger": "auto"}}])
ctx = R.context_meta(big[-1])
check("hook output over 10,000 characters is flagged", ctx == {"hook_output_chars": 10001, "hook_output_over_cap": True}, ctx)

answers = R.answer_text(ev("probe.jsonl"))
s = {f["id"]: f for f in R.score(facts, two[-1], answers)}
check("a matching answer is recalled", s["I1"]["recalled"] and s["I3"]["recalled"] and s["S3"]["recalled"], s)
check("UNKNOWN and a missing line are not recalled", not s["I2"]["recalled"] and not s["S5"]["recalled"], s)
check("an answer matching only part of its patterns is not recalled", not s["S2"]["recalled"], s["S2"])
check("the old branch prefix is stale, not recalled", s["I4"]["stale"] is True and not s["I4"]["recalled"], s["I4"])
check("stale is only reported for the reversal", all("stale" not in v for k, v in s.items() if k != "I4"), s)
check("in_summary needs every context pattern", s["S1"]["in_summary"] and s["S2"]["in_summary"] and not s["I1"]["in_summary"], s)
check("in_hook_context scores the hook output", s["I2"]["in_hook_context"] and not s["I1"]["in_hook_context"], s)

said = {"summary": 'User said: "Decision: Amounts are stored as integer cents, in a column named `amount_minor`, not as floats."',
        "hook_text": "Run the tests only with make check-fast, never with make test"}
q = {f["id"]: f["quoted"] for f in R.score(facts, said, "")}
check("quoted: the user's sentence word for word in the summary or the hook text",
      q["S1"] is True and q["I3"] is True and q["I1"] is False and q["S4"] is None, q)
texts = R.norm(" ".join(t.get("text", "") for t in scen["turns"]))
missing = [f["id"] for f in facts if f["said"] and R.norm(f["said"]) not in texts]
check("every said sentence occurs word for word in the turns, and only S4 has none",
      not missing and [f["id"] for f in facts if not f["said"]] == ["S4"], missing)

t0 = time.time()
got = R.parse_answers("1" + " " * 200000)
check("a long line with no delimiter parses fast and to nothing", got == {} and time.time() - t0 < 1, (got, time.time() - t0))
al = R.answer_list(3, "1: yes\n3: " + "x" * 500)
check("answers are stored parsed, in fact order, empty when missing, cut to 200", al == ["yes", "", "x" * 200], al)
al = R.answer_list(3, "1: see C:\\Users\\me\\.claude\\t.jsonl now\n2: in /home/me/proj/a.txt\n3: integer cents")
check("a stored answer has local paths redacted, an ordinary one is unchanged",
      al == ["see [path] now", "in [path]", "integer cents"], al)

check("a run with too few boundaries is invalid", R.validity(2, 1, True, False) == (False, "1 of 2 compactions"))
check("a failed call or the cost cap makes a run invalid",
      not R.validity(2, 2, False, False)[0] and not R.validity(2, 2, True, True)[0] and R.validity(2, 2, True, False) == (True, ""))

leaks = [f["id"] for f in facts if any(re.search(p, f["question"], re.I) for p in f["answer"])]
check("no question contains its own answer", not leaks, leaks)
fill = R.filler(3)
pats = [p for f in facts for p in f["context"] + f["answer"]]
check("filler is deterministic, about 32,000 characters, and holds no fact token",
      fill == R.filler(3) and fill != R.filler(4) and 30000 < len(fill) < 34000 and not [p for p in pats if re.search(p, fill, re.I)])

print("compaction harness cases: %s" % ("FAIL" if fail else "all passed"))
sys.exit(1 if fail else 0)
