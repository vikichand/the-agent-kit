#!/usr/bin/env python3
"""Measure what survives automatic compaction in a headless Claude Code session, and what the model can
still recall with its tools off. Costs real tokens. See README.md beside this file."""
import argparse, datetime, json, os, pathlib, random, re, shutil, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
KIT = HERE.parent.parent
HOOK_CAP = 10000  # above this Claude Code shows the model only a preview of a hook's output

VOCAB = ("alder birch cedar dune ember fjord glade heron iris juniper kelp lotus maple nimbus onyx pebble "
         "quartz raven sable thistle umber vale willow yarrow zephyr").split()
LEVELS = ("info", "debug", "warn", "trace")
OPS = ("sync", "flush", "merge", "probe", "sweep", "drain", "index", "warm")


def filler(n):
    """About 32,000 characters of log lines, fixed per n, with no digits and none of the fact words."""
    rnd, lines, size = random.Random(1000 + n), [], 0
    while size < 32000:
        w = rnd.sample(VOCAB, 5)
        line = "node %s svc %s level=%s op=%s shard=%s msg=%s %s %s" % (
            w[0], w[1], rnd.choice(LEVELS), rnd.choice(OPS), w[2], w[3], w[4], rnd.choice(VOCAB))
        lines.append(line)
        size += len(line) + 1
    return "\n".join(lines) + "\n"


def read_events(path):
    out = []
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if line.startswith("{"):
            try:
                out.append(json.loads(line))
            except ValueError:
                pass  # a truncated last line of a killed process; the result check catches the failure
    return out


def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(p.get("text", "") for p in content or [] if isinstance(p, dict) and p.get("type") == "text")


def hook_text(stdout):
    try:
        ctx = json.loads(stdout)["hookSpecificOutput"]["additionalContext"]
        if isinstance(ctx, str):
            return ctx
    except (ValueError, KeyError, TypeError):
        pass
    return stdout


def find_boundaries(events):
    """Each compact_boundary with its summary (the next user text event) and the SessionStart:compact
    output printed since the previous boundary, which is what that compaction added to the context."""
    found, hooks, waiting = [], [], None
    for e in events:
        t, st = e.get("type"), e.get("subtype")
        if t == "system" and st == "hook_response" and e.get("hook_name") == "SessionStart:compact":
            hooks.append(hook_text(e.get("stdout") or ""))
        elif t == "system" and st == "compact_boundary":
            m = e.get("compact_metadata") or {}
            waiting = {"trigger": m.get("trigger"), "pre_tokens": m.get("pre_tokens"),
                       "post_tokens": m.get("post_tokens"), "summary": "", "hook_text": "\n".join(hooks)}
            found.append(waiting)
            hooks = []
        elif t == "user" and waiting is not None:
            txt = text_of((e.get("message") or {}).get("content"))
            if txt:
                waiting["summary"], waiting = txt, None
    return found


def split_boundaries(turns, n_scripted):
    """turns: boundaries per call, in order. Those inside the scripted turns are early and do not count."""
    early = [b for t in turns[:n_scripted] for b in t]
    return early, [b for t in turns[n_scripted:] for b in t]


def context_meta(last):
    n = len(last["hook_text"]) if last else 0
    return {"hook_output_chars": n, "hook_output_over_cap": n > HOOK_CAP}


def answer_text(events):
    for e in events:
        if e.get("type") == "result":
            return e.get("result") or ""
    return ""


def parse_answers(text):
    got = {}
    for line in text.splitlines():
        # One class on each side of the delimiter, and a capped line: adjacent \s* groups backtrack quadratically.
        m = re.match(r"^[\s*#>-]*(\d+)[\s*]*[:.)][\s*]*(.*)$", line[:500])
        if m and int(m.group(1)) not in got:
            got[int(m.group(1))] = m.group(2).strip()
    return got


def answer_list(n, text):
    # Parsed and cut, never the raw lines: a confused model can echo the transcript path into them.
    # The row is committed, so a path the model still echoes is redacted too; score() reads the raw text.
    got = parse_answers(text)
    return [re.sub(r"[A-Za-z]:[\\/]\S+|/(?:Users|home)/\S+", "[path]", got.get(i, ""))[:200] for i in range(1, n + 1)]


def norm(text):
    return re.sub(r"[^a-z0-9]+", " ", text.lower()).strip()


def all_match(patterns, text):
    return bool(text) and all(re.search(p, text, re.I) for p in patterns)


def score(facts, last, answers):
    got, out = parse_answers(answers), []
    summary, hooks = (last["summary"], last["hook_text"]) if last else ("", "")
    for i, f in enumerate(facts, 1):
        ans = got.get(i, "")
        if re.fullmatch(r"\W*unknown\W*", ans, re.I):
            ans = ""
        r = {"id": f["id"], "category": f["category"], "in_summary": all_match(f["context"], summary),
             "in_hook_context": all_match(f["context"], hooks), "recalled": all_match(f["answer"], ans),
             # The user's own words, not a paraphrase: recall can stay perfect after the wording is gone.
             "quoted": (norm(f["said"]) in norm(summary) or norm(f["said"]) in norm(hooks)) if f["said"] else None}
        if "stale" in f:
            r["stale"] = all_match(f["stale"], ans) and not r["recalled"]
        out.append(r)
    return out


def validity(asked, counted, calls_ok, over_cost):
    if not calls_ok:
        return False, "a CLI call failed or a scripted turn was denied a tool"
    if over_cost:
        return False, "cost cap passed"
    if counted != asked:
        return False, "%d of %d compactions" % (counted, asked)
    return True, ""


def child_env(a):
    env = dict(os.environ)
    env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = str(a.window)
    # Auto memory would let the model save facts to its memory folder and restore them by a side door.
    env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
    env["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false"
    env.pop("CLAUDE_AUTOCOMPACT_PCT_OVERRIDE", None)
    if a.pct is not None:
        env["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"] = str(a.pct)
    if a.config_dir:
        env["CLAUDE_CONFIG_DIR"] = a.config_dir
    return env


def call(a, claude, proj, streams, n, prompt, session, tools_off=False):
    cmd = [claude, "-p", "--output-format", "stream-json", "--verbose", "--permission-mode", "acceptEdits",
           "--setting-sources", "project", "--strict-mcp-config", "--effort", a.effort]
    if a.model:
        cmd += ["--model", a.model]
    if session:
        cmd += ["--resume", session]
    # The recall turn runs with every tool off: the post-compaction message names the transcript's path.
    cmd += ["--tools", ""] if tools_off else ["--allowedTools", "Read", "Write"]
    path = streams / ("%02d.jsonl" % n)
    try:
        p = subprocess.run(cmd, input=prompt, cwd=proj, env=child_env(a), capture_output=True, text=True,
                           encoding="utf-8", errors="replace", timeout=a.timeout)
        out, code = p.stdout, p.returncode
        if p.stderr.strip():
            print("   stderr of call %d: %s" % (n, p.stderr.strip()[:300]), file=sys.stderr)
    except subprocess.TimeoutExpired as e:
        out, code = (e.stdout or b"").decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or ""), "timeout"
    path.write_text(out, encoding="utf-8")
    events = read_events(path)
    res = next((e for e in events if e.get("type") == "result"), None)
    ok = code == 0 and res is not None and not res.get("is_error") and res.get("subtype") == "success"
    if not ok:
        print("   call %d failed: exit %s, result %s" % (n, code, res and res.get("subtype")), file=sys.stderr)
    return events, res, ok


def stage_kit(proj):
    # The rules as a real install writes them, through install.sh's own write_rules: an empty project block.
    script = 'AGENT_KIT_LIB=1 . "$1/install.sh"; KIT=$1; write_rules "$2/AGENTS.md"'
    subprocess.run([shutil.which("sh") or "sh", "-c", script, "sh", KIT.as_posix(), proj.as_posix()],
                   check=True, capture_output=True)
    shutil.copy(KIT / "CLAUDE.md", proj / "CLAUDE.md")


def run_once(a, scen, arm, claude):
    # resolve() expands a Windows 8.3 short name (USER~1): Claude Code refuses writes under one as suspicious.
    root = pathlib.Path(tempfile.mkdtemp(prefix="compaction-")).resolve()
    # Streams sit beside the project, not in it, so a Read in a fill turn cannot find the earlier turns.
    proj, streams = root / "project", root / "streams"
    proj.mkdir(); streams.mkdir()
    for rel, body in scen["seed_files"].items():
        (proj / rel).parent.mkdir(parents=True, exist_ok=True)
        (proj / rel).write_text(body, encoding="utf-8")
    if arm["rules"] == "kit":
        stage_kit(proj)
    if arm["settings"]:
        (proj / ".claude").mkdir(exist_ok=True)
        shutil.copy(arm["settings"], proj / ".claude" / "settings.json")

    state = {"session": None, "n": 0, "part": 0, "ok": True, "cost": 0.0, "turns": []}

    def turn(prompt, tools_off=False, scripted=False):
        state["n"] += 1
        events, res, ok = call(a, claude, proj, streams, state["n"], prompt, state["session"], tools_off)
        # A denied tool in a scripted turn means a planted fact never happened, so the run measures nothing.
        if ok and scripted and res.get("permission_denials"):
            print("   call %d: a scripted turn was denied a tool" % state["n"], file=sys.stderr)
            ok = False
        state["ok"] &= ok
        if res:
            state["session"] = res.get("session_id") or state["session"]
            # total_cost_usd is cumulative over the resumed session (seen in the pilot), so keep the latest.
            state["cost"] = max(state["cost"], res.get("total_cost_usd") or 0.0)
        state["turns"].append(find_boundaries(events))
        return events

    def fill(scripted=False):
        state["part"] += 1
        part = "%02d" % state["part"]
        (proj / "data").mkdir(exist_ok=True)
        (proj / "data" / ("part-%s.txt" % part)).write_text(filler(state["part"]), encoding="utf-8")
        turn(scen["fill_prompt"].format(part=part), scripted=scripted)

    def stop():
        return not state["ok"] or state["cost"] > a.max_cost

    for t in scen["turns"]:
        if stop():
            break
        fill(scripted=True) if t["kind"] == "fill" else turn(t["text"], scripted=True)
    n_scripted, fills = len(state["turns"]), 0
    while not stop() and fills < a.max_fill and len(split_boundaries(state["turns"], n_scripted)[1]) < a.compactions:
        fill()
        fills += 1
    answers = ""
    if not stop():
        qs = "\n".join("%d. %s" % (i, f["question"]) for i, f in enumerate(scen["facts"], 1))
        answers = answer_text(turn(scen["probe_intro"] + "\n\n" + qs, tools_off=True))
    early, counted = split_boundaries(state["turns"], n_scripted)
    valid, reason = validity(a.compactions, len(counted), state["ok"], state["cost"] > a.max_cost)
    if len(state["turns"]) < n_scripted + fills + 1 and valid:
        valid, reason = False, "the probe did not run"
    last = counted[-1] if counted else None
    row = {"date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
           "arm": arm["name"], "model": a.model or "default", "effort": a.effort, "window": a.window, "pct": a.pct,
           "compactions_asked": a.compactions, "compactions_counted": len(counted),
           "boundaries": [{k: b[k] for k in ("trigger", "pre_tokens", "post_tokens")} for b in counted],
           "early_boundaries": len(early), "fill_turns": fills, "valid": valid, "reason": reason,
           "facts": score(scen["facts"], last, answers) if valid else [],
           "answers": answer_list(len(scen["facts"]), answers),
           "summary_chars": len(last["summary"]) if last else 0, **context_meta(last),
           "cost_usd": round(state["cost"], 6), "claude_version": a.version,
           "isolation": {"config_dir": "custom" if a.config_dir else "default", "setting_sources": "project",
                         "strict_mcp": True, "auto_memory": "off", "claudeai_mcp": "off"}}
    if a.keep:
        print("   kept: %s" % root)
    else:
        shutil.rmtree(root, ignore_errors=True)
        if root.exists():
            print("   could not remove %s (a process still holds it); delete it yourself" % root, file=sys.stderr)
    return row


def parse_arm(s):
    # maxsplit 2 keeps a Windows drive letter inside the settings path.
    parts = (s.split(":", 2) + ["", ""])[:3]
    name, rules, settings = parts
    if not name or rules not in ("", "kit"):
        raise argparse.ArgumentTypeError("arm is NAME[:kit][:SETTINGS], got %r" % s)
    if settings and not os.path.isfile(settings):
        raise argparse.ArgumentTypeError("no settings file %r" % settings)
    return {"name": name, "rules": rules, "settings": os.path.abspath(settings) if settings else ""}


def table(rows, facts):
    arms = list(dict.fromkeys(r["arm"] for r in rows))

    def quoted(v):
        q = [x["quoted"] for x in v if x["quoted"] is not None]
        return "quoted %d/%d" % (sum(q), len(q))

    print("\n%-5s" % "fact" + "".join("  %-54s" % a for a in arms))
    for i, f in enumerate(facts):
        cells = []
        for a in arms:
            v = [r["facts"][i] for r in rows if r["arm"] == a and r["valid"]]
            ctx = sum(x["in_summary"] or x["in_hook_context"] for x in v)
            extra = " stale %d" % sum(x.get("stale", False) for x in v) if "stale" in f else ""
            cells.append("in context %d/%d recalled %d/%d %s%s" % (
                ctx, len(v), sum(x["recalled"] for x in v), len(v), quoted(v) if f["said"] else "quoted -", extra))
        print("%-5s" % f["id"] + "".join("  %-54s" % c for c in cells))
    for a in arms:
        mine = [r for r in rows if r["arm"] == a]
        v = [x for r in mine if r["valid"] for x in r["facts"]]
        tot = []
        for cat in ("instruction", "state"):
            c = [x for x in v if x["category"] == cat]
            tot.append("%s: in context %d/%d recalled %d/%d %s" % (
                cat, sum(x["in_summary"] or x["in_hook_context"] for x in c), len(c), sum(x["recalled"] for x in c), len(c), quoted(c)))
        print("%s: %s; valid %d, invalid %d, cost $%.4f" % (
            a, "; ".join(tot), sum(r["valid"] for r in mine), sum(not r["valid"] for r in mine), sum(r["cost_usd"] for r in mine)))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--model")
    p.add_argument("--effort", default="medium")
    p.add_argument("--arm", action="append", type=parse_arm)
    p.add_argument("--runs", type=int, default=1)
    p.add_argument("--compactions", type=int, default=2)
    p.add_argument("--window", type=int, default=100000)
    p.add_argument("--pct", type=int)
    p.add_argument("--max-fill", type=int, default=60)
    p.add_argument("--timeout", type=int, default=600)
    p.add_argument("--max-cost", type=float, default=3.00)
    p.add_argument("--config-dir")
    p.add_argument("--out", default=str(HERE / "results"))
    p.add_argument("--keep", action="store_true")
    a = p.parse_args()
    arms = a.arm or [parse_arm("none")]
    claude = shutil.which("claude")
    if not claude:
        sys.exit("claude is not on PATH")
    a.version = subprocess.run([claude, "--version"], capture_output=True, text=True).stdout.strip()
    scen = json.loads((HERE / "scenario.json").read_text(encoding="utf-8"))
    os.makedirs(a.out, exist_ok=True)
    out = os.path.join(a.out, "%s-%s.jsonl" % (datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d"), a.model or "default"))
    rows = []
    for arm in arms:
        for i in range(1, a.runs + 1):
            print("== arm %s run %d/%d" % (arm["name"], i, a.runs), flush=True)
            row = run_once(a, scen, arm, claude)
            print("   %s, %d compactions, %d early, %d fill turns, $%.4f%s" % (
                "valid" if row["valid"] else "INVALID", row["compactions_counted"], row["early_boundaries"],
                row["fill_turns"], row["cost_usd"], "" if row["valid"] else " (%s)" % row["reason"]), flush=True)
            with open(out, "a", encoding="utf-8") as f:
                f.write(json.dumps(row) + "\n")
            rows.append(row)
    table(rows, scen["facts"])
    print("rows appended to %s" % out)
    sys.exit(0 if all(r["valid"] for r in rows) else 1)


if __name__ == "__main__":
    main()
