#!/usr/bin/env python3
"""
Command guard for Claude Code AND Codex - a best-effort PROMPT-TIME nudge, NOT a boundary.

Two events: as a PreToolUse hook it classifies a Bash command (ask / deny / allow); as a
UserPromptSubmit hook (`--event userprompt`) it reads the user's own message and records which
git-writes it authorizes for that turn (see the turn-scoped grant note above classify()).

It parses shell text, which can never fully replicate git + GNU option parsing, so it is best-effort
for EVERYTHING it does - including the two hook-disable vectors below. `bash -c`, `eval`, `$(...)`,
aliases, MCP tools, and (critically) config written as a FILE rather than a CLI token all slip past.
So do a flag set by sourcing a file (`. env.sh`) rather than on the command line, and a tool that fakes a
terminal (`script`, `expect`, `winpty`) to answer an installer's question.
The REAL boundary is elsewhere and is not optional:
  - git-layer hooks (pre-push, pre-commit, commit-msg) + server-side branch protection;
  - an OS sandbox / container (the only thing that actually contains `rm -rf`, `bash -c`, etc.);
  - denying the agent write access to `.git/config` / `GIT_CONFIG_*` (a text scan can't read a file
    it never sees - `printf '[core]\nhooksPath=..' >> .git/config` disables the hooks with no
    `core.hooksPath` token anywhere in the command).
Treat every "ask"/"deny" below as reducing the odds of a careless mistake, nothing more.

It does its best to flag: `--no-verify` / `core.hooksPath` set via the CLI (anywhere in the command);
direct `.git/config` / `GIT_CONFIG_GLOBAL` writes; force/delete push; and destructive commands
(`rm -rf`, `git reset --hard`, `git clean`, `curl|sh`). Needs python3.
"""
import sys, json, re, shlex, argparse, os, posixpath, itertools

WRAPPERS = {"timeout", "time", "nice", "nohup", "stdbuf", "xargs", "sudo", "doas",
            "env", "command", "builtin", "bash", "sh", "zsh", "exec"}
# Options of a wrapper that consume the NEXT token. Without them `timeout -s KILL 60 git push --force`
# read KILL as the command and the push went unseen.
WRAPPER_VALUE = {
    "timeout": {"-s", "--signal", "-k", "--kill-after"},
    "nice": {"-n", "--adjustment"},
    "env": {"-u", "--unset", "-C", "--chdir"},
    "stdbuf": {"-i", "-o", "-e", "--input", "--output", "--error"},
    "sudo": {"-u", "-g", "-C", "-D", "-h", "-p", "-r", "-t", "-U", "-R", "--user", "--group", "--chdir"},
    "doas": {"-u", "-C"},
    "xargs": {"-I", "-n", "-L", "-P", "-s", "-d", "-E", "-a", "--max-args", "--max-procs", "--delimiter"},
    "time": {"-f", "-o", "--format", "--output"},
    "exec": {"-a"},
}
# Grants from the user's own message (Claude ask-mode only). See capture_intent() / load_grants(). A push, a
# new pull request and a merge reach other people, so each runs without a prompt only when the user asked
# for it. Without that request Claude Code asks: its approval card is one key, and the user never has to
# type the command (owner decision 2026-11-28; before, it was refused and handed back). A session nobody
# is watching cannot answer a card, so one that another agent started is still refused: the refusal lets
# it finish and leave the work committed.
_HOLD     = (" was not requested in the user's message this turn, so it is held. Keep the work committed "
             "locally, finish the task, and end your report with what is ready (branch and commits); the "
             "user will ask for it after reviewing.")
_ASK      = (" was not asked for in your last message. Approve to run it now. To skip this card next time, "
             "say the word first: push, raise the PRs, merge or release (each includes the steps before it).")
HOLD = False   # set in main(): nobody can answer a card in this session, so refuse instead of asking
PUSH_OK   = "git push: authorized by your request this turn."
PUSH_HOLD = "git push" + _HOLD
PUSH_DENY = ("git push runs on Codex only in the turn the user's own message asks for it, with the kit's prompt "
             "hook trusted in /hooks. Keep the work committed locally, finish the task, and end your report "
             "with what is ready; the user will ask for it or run it.")
GRANT_OK  = "%s: authorized by your request this turn."
PR_HOLD   = "%s" + _HOLD
PR_DENY   = ("opening or merging a pull request runs on Codex only in the turn the user's own message asks for "
             "it, like a push. Finish the task and report what is ready.")
HOOKSPATH_DENY = "core.hooksPath is being set - that points git's hooks elsewhere and disables the guards. Blocked."
NOVERIFY_DENY  = "`--no-verify` skips the git guard hooks (secret scan, attribution, push guard). Blocked."
FORCE_DENY     = "force/delete push is blocked - it rewrites or removes remote history. Use the pre-push override only if truly intended."
GITCFG_DENY    = "writing git config directly (.git/config or GIT_CONFIG_GLOBAL/SYSTEM) can disable the guard hooks. Blocked."
OVERRIDE_ASK   = ("this sets a guard override (AGENT_KIT_RELEASE / AGENT_KIT_ALLOW_FORCE / AGENT_KIT_APPLY): it lets a "
                  "push through the pre-push hook, or lets the installer write your Claude Code and Codex settings "
                  "without asking you in a terminal. A chat request never covers it - approve only if you meant it.")
MARKER_ASK     = ("this removes the variable that tells the pre-push hook an agent is pushing (or clears the whole "
                  "environment), so the hook would treat the push as yours. Approve only if you meant it.")

GIT_GLOBAL_VALUE = ("-c", "-C", "--git-dir", "--work-tree", "--namespace", "--super-prefix",
                    "--config-env", "--attr-source")   # git globals that consume the NEXT token as a value
PUSH_VALUE_FLAGS = ("-o", "--push-option", "--repo", "--receive-pack", "--exec", "--recurse-submodules")
COMMIT_VALUE_FLAGS = ("-m", "--message", "-F", "--file", "-C", "-c", "--reuse-message", "--reedit-message",
                      "--author", "--date", "-t", "--template", "--fixup", "--squash", "--trailer")
PROSE_FLAGS = ("-m", "--message", "-F", "--file", "--trailer", "--author", "--date", "-t", "--template")

_NOVERIFY = re.compile(r"^--no-veri(fy?)?$", re.I)   # --no-veri / --no-verif / --no-verify only (not --no-verbose, not --no-verify.txt)


def base(tok):
    t = tok.strip("(){}")
    t = re.split(r"[\\/]", t)[-1]
    return re.sub(r"\.(exe|cmd|bat)$", "", t, flags=re.I)


def verb_tokens(tokens):
    i = 0
    while i < len(tokens):
        raw = tokens[i]
        w = base(raw).lower()
        if w in WRAPPERS:
            i += 1
            while i < len(tokens) and (tokens[i].startswith("-") or re.match(r"^\d+[a-z]?$", tokens[i])):
                t = tokens[i]
                split = (tokens[i + 1] if t in ("-S", "--split-string") and i + 1 < len(tokens) else
                         t[2:] if t.startswith("-S") and len(t) > 2 else
                         t.split("=", 1)[1] if t.startswith("--split-string=") else None)
                if w == "env" and split is not None:
                    rest = tokens[i + (1 if t in ("-S", "--split-string") else 0) + 1:]
                    try:                                   # env -S 'git push --force': the value IS the command
                        return verb_tokens(shlex.split(split) + rest)
                    except ValueError:
                        return split.split() + rest
                i += 2 if tokens[i] in WRAPPER_VALUE.get(w, ()) else 1
            continue
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", raw):
            i += 1
            continue
        break
    return tokens[i:]


def drop_values(tokens, value_flags):
    """Every token except the values of value-taking flags - separate (`-m x`) AND glued (`-mx`, `--message=x`)."""
    longs = tuple(f for f in value_flags if f.startswith("--"))
    shorts = tuple(f for f in value_flags if len(f) == 2 and f.startswith("-"))
    out = []
    skip = False
    for a in tokens:
        if skip:
            skip = False
            continue
        if a in value_flags:
            skip = True
            out.append(a)
            continue
        if any(a.startswith(l + "=") for l in longs):      # --message=... : drop the whole glued token
            continue
        if len(a) > 2 and any(a.startswith(s) for s in shorts):  # -mTEXT : drop the whole glued token
            continue
        out.append(a)
    return out


def flags_only(args, value_flags):
    return [a for a in drop_values(args, value_flags) if a.startswith("-")]


def short_has(flags, letter):
    lo = letter.lower()
    return any(re.match(r"^-[A-Za-z]+$", a) and lo in a[1:].lower() for a in flags)


# Build output is regenerable, and `rm -rf node_modules` is routine housekeeping. Prompting for it
# every time trains you to click through the prompt without reading it - which is how the prompts
# that DO matter stop working. So this list buys back the false positives, and nothing else.
REGENERABLE = {
    "node_modules", "dist", "build", "out", "coverage", "target",
    ".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".cache",
    "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache",
    ".venv", "venv",
}


def regenerable_path(p):
    """True only for a relative path whose last segment is regenerable build output.

    Fails closed on everything ambiguous: a glob (it can match far more than it reads as), an
    absolute or drive-qualified or ~ path (that is not this project's build dir), and any `..`
    (which escapes the project entirely). `rm -rf ../../node_modules` is not housekeeping.
    """
    if any(ch in p for ch in "*?["):
        return False
    q = p.replace("\\", "/").rstrip("/")
    if not q or q.startswith("/") or q.startswith("~") or re.match(r"^[A-Za-z]:", q):
        return False
    segs = [s for s in q.split("/") if s and s != "."]
    if not segs or ".." in segs:
        return False
    return segs[-1] in REGENERABLE


# A recursive delete runs without a prompt when every target is inside the project (the session's
# working directory) or the temp folder. main() sets CWD, and turns RELATIVE_OK off when the command
# also changes directory to anywhere it cannot place inside them.
CWD = ""
CMD = ""
_KEEP = {".git", ".claude", ".codex", ".agents", ".gemini", ".ssh", ".gnupg", ".aws"}
SHELL_KEYWORDS = ("if", "then", "else", "elif", "do", "while", "until", "!", "time")
VARS = None
RELATIVE_OK = True
_ROOTS = []


def _norm(p):
    """An absolute path in one comparable form: forward slashes, Git Bash's /c/ as c:/, `..` resolved."""
    q = p.replace("\\", "/")
    if os.name == "nt":
        q = re.sub(r"^/([A-Za-z])(?=/|$)", r"\1:", q).lower()
    return posixpath.normpath(q)


def safe_roots():
    if not _ROOTS:
        import tempfile  # here, not at the top: it costs 12 ms and only a recursive delete needs it
        home = _norm(os.path.expanduser("~"))
        # No cwd from the host: only the temp folder. The hook's own working folder could be anywhere.
        # The temp folder in both spellings: Windows may give its 8.3 short name (C:/Users/VIKASH~1/...).
        tmp = tempfile.gettempdir()
        for r in map(_norm, ([CWD] if CWD else []) + [tmp, os.path.realpath(tmp), "/tmp"]):
            # A session opened in home, a drive root or above home would make everything "the project".
            if r != home and not home.startswith(r + "/") and posixpath.dirname(r) != r \
                    and not re.fullmatch(r"[a-z]:/?", r, re.I):
                _ROOTS.append(r)
    return _ROOTS


def shell_vars():
    """Variables the command sets to one literal or to a plain `mktemp`, and the temp folder's own names.
    A name set twice to different values, or to anything else, stays unknown."""
    if VARS is None:
        import tempfile
        tmp = tempfile.gettempdir().replace("\\", "/")
        found = {"TEMP": tmp, "TMP": tmp, "TMPDIR": tmp}
        for m in re.finditer(r"(?:^|[\s;&|(])(?:export\s+)?([A-Za-z_]\w*)=(?:\"?\$\(\s*mktemp\b([^)]*)\)\"?"
                             r"|\"([^\"$`]*)\"|'([^']*)'|([^\s;&|$`'\"()]*))(?=$|[\s;&|)])", CMD):
            if m.group(2) is not None:   # mktemp -p DIR / --tmpdir=DIR can create anywhere
                val = None if re.search(r"(^|\s)(-p|--tmpdir)", m.group(2)) else tmp + "/mktemp"
            else:
                val = next(g for g in m.group(3, 4, 5) if g is not None)
                # Globs and braces expand, and a value with a space splits wherever $x is used unquoted.
                if re.search(r"[*?\[{},\\]", val) or (re.search(r"\s", val) and any(
                        CMD[:u.start()].count('"') % 2 == 0 for u in re.finditer(r"\$\{?%s\b" % m.group(1), CMD))):
                    val = None
            found[m.group(1)] = val if found.get(m.group(1), val) == val else None
        for name in found:   # set again some other way: `read x`, `for x in`, `unset x`, `x+=`, ...
            if re.search(r"\b(?:read|unset|declare|typeset|local|let|readonly|for|select|getopts|mapfile)\b"
                         r"[^;&|\n]*\b%s\b|\b%s\+=" % (name, name), CMD):
                found[name] = None
        globals()["VARS"] = found
    return VARS


def contained(p):
    """True when deleting p cannot reach outside the project or the temp folder, and p is neither."""
    if "{}" in CMD:     # find -exec / xargs -I fill in `{}`: the real target is unknown
        return False
    if "$" in p:
        v = shell_vars()
        p = re.sub(r"\$\{(\w+)\}|\$(\w+)", lambda m: v.get(m.group(1) or m.group(2)) or "\0", p)
    q = p.replace("\\", "/")
    # An unknown variable, a leading ~, brace expansion or a PowerShell list (`x,D:\y`) can name anything.
    # A ~ inside a word is literal to the shell (an 8.3 short name such as VIKASH~1).
    if not q or q.startswith("~") or any(ch in q for ch in "\0$`{},"):
        return False
    # A colon past a drive letter is a provider or another drive (HKCU:\, FileSystem::D:\, Cert:\).
    if ":" in (q[2:] if re.match(r"^[A-Za-z]:", q) else q):
        return False
    segs = q.split("/")
    # `...` or `.. ` can read as `..` on Windows; the kit's own folders and secrets always ask.
    if any(re.fullmatch(r"[. ]+", s) and s not in (".", "..") or s.lower() in _KEEP or s.lower().startswith(".env")
           for s in segs):
        return False
    if any(ch in q for ch in "*?["):
        # A glob only in the last segment, after a literal first character: `e2e-*` is a family of
        # entries, while `*` is everything and `.*` can reach `..`.
        head, _, last = q.rpartition("/")
        if not re.fullmatch(r"[\w-][^/]*", last) or any(ch in head for ch in "*?["):
            return False
        q = head + "/x" if head else "x"
    if q.startswith("/") or re.match(r"^[A-Za-z]:", q):
        n = _norm(q)
        return any(n.startswith(r + "/") for r in safe_roots())
    segs = [s for s in q.split("/") if s and s != "."]
    return RELATIVE_OK and bool(segs) and ".." not in segs and bool(CWD) and _norm(CWD) in safe_roots()


# PowerShell's delete commands and aliases. `rm` is not here: as a POSIX command it keeps the -rf rule above.
PS_REMOVE = {"remove-item", "ri", "del", "erase", "rd", "rmdir"}
PS_REMOVE_VALUE = ("-path", "-literalpath", "-filter", "-include", "-exclude")
def is_no_verify(flags):                       # git-CONTEXT use (we already know it's a git commit/push)
    return any(a.lower().startswith("--no-v") for a in flags)


def sets_hookspath(tok):                        # a token that SETS core.hooksPath (not a filename that contains it)
    t = tok.lower().replace("'", "").replace('"', "")
    return "core.hookspath=" in t or "=core.hookspath" in t or t == "core.hookspath"


_SCOPE = r"(?:[ \t]+--(?:global|local|system|worktree|show-origin|no-includes))*"
_HP_READ = re.compile(r"[ \t]*git[ \t]+config" + _SCOPE + r"[ \t]+(?:--get|--get-all|get)" + _SCOPE + r"[ \t]+core\.hookspath[ \t\r\n]*", re.I)


def hookspath_read_only(cmd):                   # the whole command is one plain read: nothing chained can hide a write
    return bool(_HP_READ.fullmatch(cmd))


def is_force_push(args):
    flags = flags_only(args, PUSH_VALUE_FLAGS)
    if any(a.lower().startswith(("--for", "--de", "--mir", "--pru")) or a == "-d" for a in flags):
        return True
    if short_has(flags, "f") or short_has(flags, "d"):
        return True
    operands = [a for a in drop_values(args, PUSH_VALUE_FLAGS) if not a.startswith("-")]
    return any(a.startswith(":") or a.startswith("+") for a in operands)


# ---------------------------------------------------------------------------------------------
# Turn-scoped git-write authorization (Claude Code, ask-mode only).
#
# The user's own words are the ONLY source of a grant. A UserPromptSubmit hook (which the agent
# cannot write to) reads each message and records which of commit / push / pr / merge the user asked
# for, keyed to the session id. The PreToolUse guard then lets exactly those operations through with
# no prompt. Every new message of the user's OVERWRITES the record, so a grant lasts until they next
# write and no longer: the agent can never push or open a PR on its own initiative, only after you
# asked, or by your approving the card (which is it asking you). A turn the tool starts itself (a task
# notification, a subagent handing back) is not your message and leaves the record alone. A local
# commit needs no grant: it is undoable and never leaves the machine, so it runs without a prompt.
#
# Four words cover the chain, each with the steps before it: push; raise the PRs; merge; release.
# A bare "yes" or "go ahead" approves what the agent's last message proposed by name, and no more.
#
# Detection is deliberately CONSERVATIVE and fails toward the prompt: it grants only on a clear
# request and vetoes on a negation or noun usage in the same sentence ("the commit", "the push logs"). A
# missed phrasing costs one click on the card; it can never silently authorize something you did not plainly ask
# for. This is a convenience layer on a best-effort guard, NOT a security boundary: the temp file is
# only as trustworthy as the machine, and the real boundary stays the git-layer hooks + branch
# protection.
#
# Codex (--decision deny) has no prompt to fall back on, so its record is tighter: it is bound to the turn id
# that the prompt hook and every tool call of that turn share, a tool call carrying an agent_id (a worker,
# which shares the lead's session id) gets nothing, and the file sits in the home folder, which Codex's
# sandbox cannot write (it can write the temp folder; hooks run outside the sandbox) unless Codex is started
# in or above that folder or given it as a writable root. A bare "continue" moves the record to the new
# turn for up to two hours, as on Claude Code. A granted push is
# left to Codex's own approval, never approved from here. Seen live on codex-cli 0.172.0: a worker's start
# fires no prompt hook; a hook inherits the variables of the shell that started Codex and gets no
# CODEX_THREAD_ID of its own, so any agent marker in a hook's environment means an agent started the session.
# A user's own `codex exec "... push"` from a plain terminal does grant: that prompt is the user's.
#
# A session another agent started grants nothing: its prompt is that agent's brief, so without this a
# lead with no push grant could start `claude -p "... push the branch"` or `agy -p` and the worker would
# push. Claude Code marks a -p or SDK run with CLAUDE_CODE_SESSION_ATTENDED=0 and CLAUDE_CODE_ENTRYPOINT=sdk-*
# whatever the parent passed, so a headless run grants nothing whoever starts it (seen on 2.1.318 in the
# terminal; undocumented, and not checked in the IDE extensions, the desktop app or agent-team teammates).
# A session started from an agent's command inherits that agent's variables.
# ponytail: a lead that strips them first (an interpreter, a script file, a clean-environment launcher such
# as tmux, wt or ssh, or keystrokes sent to the user's own terminal), a fake terminal (script, winpty)
# starting an interactive session, or agy started from agy, still grants; the git-layer hooks stay behind it.
CLAUDE_OWN = ("CLAUDE_CODE_CHILD_SESSION", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT")   # set by Claude Code itself


def started_by_agent(own):
    """True when another agent started this session. `own` names the variables this tool sets itself."""
    e = os.environ
    if e.get("CLAUDE_CODE_SESSION_ATTENDED") == "0" or e.get("CLAUDE_CODE_ENTRYPOINT", "").startswith("sdk"):
        return True
    return any(e.get(v) for v in AGENT_MARKERS + CLAUDE_OWN if v not in own)

_NEG = r"(?:do\s*n['o]?t|don['o]?t|do not|never|no need(?:\s+to)?|no|nothing|without|hold\s*off(?:\s+on)?|not\s+yet|wait(?:\s+to)?|skip|avoid)"
_DET = r"(?:the|this|that|these|those|a|an|last|latest|previous|prior|earlier|first|second|next|initial|original|my|your|his|her|their|our|each|every|which|whose|another|same|broken|failing|bad|wrong|old|new)"


CODEX = False   # set in main() for Codex: its grants live elsewhere and are bound to a turn


def _grant_path(session):
    sid = re.sub(r"[^A-Za-z0-9_-]", "", session or "")[:64] or "nosession"
    if session and sid != session:   # cleaning or cutting changed it: two such ids must not share a file
        import hashlib
        sid = sid[:48] + "-" + hashlib.sha256(session.encode("utf-8", "replace")).hexdigest()[:12]
    if CODEX:
        return os.path.join(os.path.expanduser("~"), ".the-agent-kit", "grants", "agent-kit-grant-" + sid + ".json")
    import tempfile  # here, not at the top: it costs 12 ms on every guarded call and only grants need it
    return os.path.join(tempfile.gettempdir(), "agent-kit-grant-" + sid + ".json")


def load_grants(session, with_time=False):
    if not session:
        return (frozenset(), 0.0) if with_time else frozenset()
    try:
        with open(_grant_path(session), "r") as f:
            d = json.load(f)
        g = frozenset(d.get("authorized", []))
        return (g, float(d.get("issued", 0))) if with_time else g
    except Exception:
        return (frozenset(), 0.0) if with_time else frozenset()


def save_grants(session, grants, issued=None, turn=None):
    if not session:
        return
    try:
        import time
        if CODEX:
            os.makedirs(os.path.dirname(_grant_path(session)), exist_ok=True)
        with open(_grant_path(session), "w") as f:
            json.dump({"authorized": sorted(grants), "issued": issued or time.time(), "turn": turn}, f)
    except Exception:
        # A write that fails must not leave the previous turn's grant live: no record means no grant.
        try:
            os.remove(_grant_path(session))
        except Exception:
            pass
        return
    if CODEX:   # one small file per session: drop those a week old. A failure here costs nothing.
        d = os.path.dirname(_grant_path(session))
        for name in os.listdir(d):
            try:
                old = os.path.join(d, name)
                if name.startswith("agent-kit-grant-") and time.time() - os.path.getmtime(old) > 7 * 86400:
                    os.remove(old)
            except Exception:
                pass


# Where an order starts: "run gh pr create", "please run git push". Not "when I run git push it fails".
_IMP = (r"(?:^|[.!?]\s+|\bplease\b|\bpls\b|\bnow\b|\bthen\b|\balso\b|\band\b|\bfirst\b|\bjust\b|go\s+ahead\s+and|"
        r"(?:can|could|would|will)\s+you)\s*")


def _requests(text):
    """The message as sentences, without its questions. A question is not a request ("should I push?",
    "push is blocked, why?"), except "can you push it?". Each veto below reads one sentence, so a line of
    explanation after the request ("Push. I don't want to keep saying push") cannot cancel it."""
    out = []
    for q in re.split(r"(?<=[.!?])\s+|\n+", text):
        q = q.strip()
        if q and (not q.endswith("?") or re.match(r"(?:(?:ok(?:ay)?|so|and|then|also|please|pls)\W+)*"
                                                  r"(?:can|could|would|will)\s+you\b", q)):
            out.append(" " + q + " ")
    return out


def _vetoed(s, kw):
    """True when sentence `s` mentions `kw` (a regex) without asking for it now."""
    if re.search(r"\b(?:whether|if)\b[^.!?]*?\b" + kw, s):
        return True                                                                      # "check whether we need to push"
    if re.search(r"\b(?:he|she|they|someone|somebody|a\s+teammate|the\s+client)\s+(?:asked|told|wants?|wanted|said)\b", s):
        return True                                                                      # someone else's request
    # Each statement below holds only inside its own clause: "I'm going to bed so push it" asks. A list of
    # actions is one clause ("I'll commit, push and open the PR myself"), so a comma or `and` ends one only
    # when a new subject follows it ("merge it, I'll verify myself").
    brk = r"(?:;|\b(?:so|then|but)\b|(?:,|\band\b)\s*(?:i|i['’]ll|i['’]m|i['’]ve|we|we['’]ll|you|it|they|he|she)\b)"
    # The user's own act ("I'll push it myself"). A `you` before the keyword makes it a request again
    # ("I'll have you push it"), so the whole span is checked, not only the words this pattern skips:
    # the pull request keyword takes up to three words of its own.
    for m in re.finditer(r"\bi(?:\s+will|['’]ll|\s+am\s+going\s+to|['’]m\s+going\s+to|\s+shall|\s+can)\s+"
                         r"(?:(?!you\b)\w+\s+){0,3}?" + kw, s):
        if not re.search(r"\byou\b|" + brk, m.group(0)):
            return True
    # "on my own" ends its clause: "open a PR on my own fork" asks.
    if re.search(kw + r"(?:(?!" + brk + r")[^\n]){0,60}?"
                 r"\b(?:myself|ourselves|by\s+hand|manually|on\s+my\s+own(?=\s*(?:$|[^\w\s]|(?:so|and|then|but)\b)))\b", s):
        return True
    # A command or instruction the user reports ("the docs say to open a pull request", "it said to run
    # gh pr new and it failed") is data, like a paste. Not "that said, push it" or "make it say done, then
    # push": "this" and "that" are no subject, and the bare "say" counts only after a plural one. A "then"
    # stays inside the report ("the log says: then use gh pr new"). After "said to" what follows is a
    # reported list of actions, which nothing breaks ("it said to commit, push and merge").
    for m in re.finditer(r"(?P<r>\b(?:(?:it|the\s+(?:logs?|docs?|error|output|message|readme|guide|issue|ticket|comment)|log|docs)"
                         r"\s+(?:said|says|told|tells|suggested|suggests|recommended|recommends|mentioned|mentions)"
                         r"|(?:the\s+(?:logs|docs)|docs)\s+say)\b)"
                         r"[^\n]{0,200}?" + kw, s):
        if (re.match(r"\s+(?:(?:me|us|you)\s+)?to\b", s[m.end("r"):])
                or not re.search(r"[,;]|\b(?:so|and|but)\b", m.group(0))):
            return True
    if re.search(kw + r"[^\n,;]{0,80}?\b(?:(?:and|but)\s+it\s+(?:failed|fails|did\s+not\s+work|didn['’]t\s+work)"
                 r"|and\s+it\s+errored)\b", s):
        return True
    if re.search(r"\b(?:" + _NEG + r"|not|nobody|no\s+one)\s+(?:\w+\s+){0,3}?" + kw, s):       # "don't push", "hold off on pushing"
        return True
    if re.search(kw + r"\s+(?:is|are|was|isn'?t|aren'?t)\b", s):                         # "push is not wanted": a statement
        return True
    if re.search(kw + r"\s+(?:\w+\s+){0,3}?(?:later|yet|tomorrow|afterwards?|once|after|when)\b", s):
        return True                                                                      # "push it later"
    return bool(re.search(r"(?:later|eventually|afterwards?)\s+(?:\S+\s+){0,4}?" + kw, s))   # "later we'll push"


def _scan(text, kw, asks):
    """Whether the message asks for `kw`: some sentence asks, and no later one says not to. The later
    "don't push" wins because a miss costs one click on the approval card and a wrong grant costs a push."""
    hit = False
    for s in _requests(text):
        if re.search(r"\b" + _NEG + r"\s+(?:\w+\s+)?" + kw, s):
            hit = False
        elif not _vetoed(s, kw) and asks(s):
            hit = True
    return hit


def _asked(text, v):
    """True only when `text` reads as a request to run verb `v` (commit|push|merge), unvetoed."""
    vg = v + r"(?:e?s|ed|ing)?"

    def asks(s):
        reqs = [                                                                         # verb right after an action cue
            r"(?:can|could|would|will)\s+you\s+(?:please\s+|now\s+|then\s+|also\s+)?" + vg + r"\b",
            r"(?:^|[.!?]\s+|\bplease\b|\bpls\b|\bnow\b|\bthen\b|\balso\b|\band\b|\bfirst\b|\bjust\b|go\s+ahead\s+and)\s*" + v + r"\b",
            r"let'?s\s+" + vg + r"\b",
            _IMP + r"(?:run|do|execute|use)\s+git\s+" + v + r"\b",                            # the command, named in prose
        ]
        if any(re.search(p, s) for p in reqs):
            return True
        if re.search(r"\b(?:what|which|why|how\s+much|how\s+many|when|where)\b[^.!?]*?\b" + vg + r"\b", s):
            return False                                                                 # "what are we pushing up"
        vn = v + r"(?:e?s|ing)?"                                                         # no -ed: "I merged it" reports
        obj = re.search(r"\b" + vn + r"\s+(?:it|this|that|these|those|the|my|all|everything|now|up|origin|them|both|any)\b", s)
        ser = re.search(r"\b" + vn + r"\b\s*(?:,|;|\.|!|\?|/|\band\b|\bthen\b|$)", s)       # "commit, push, and ..."
        if re.search(r"\b(?:do|make)\s+(?:a|the)\s+(?:\w+\s+)?(?:git\s+)?" + v + r"\b", s):
            return True                                                                  # "do the final push"
        if obj or ser:
            return not re.search(_DET + r"\s+" + v + r"\b", s)                           # reject noun usage "the commit"
        return False

    return _scan(text, r"\b" + vg + r"\b", asks)


_PR_NOUN = r"(?:pull[\s-]*requests?|prs?|mrs?|merge[\s-]*requests?)"
_PR_CREATE = r"(?:(?:gh\s+pr|az\s+repos\s+pr|glab\s+(?:mr|merge-request))\s+create|gh\s+pr\s+new)\b"
# Azure completes a pull request through a flag: the free text before it is capped, one line, since this runs on every prompt.
_PR_MERGE = (r"(?:gh\s+pr\s+merge|glab\s+mr\s+(?:merge|accept)|az\s+repos\s+pr\s+(?:create|update)\b[^\n]{0,200}?"
             r"(?:--status[\s=]+completed|--auto-complete(?![\s=]+false\b)))\b")


def _asked_pr(text):
    verb = r"(?:creat(?:e|ing)|open(?:ing)?|rais(?:e|ing)|mak(?:e|ing)|submit(?:ting)?|put\s+up|send)"
    ask = re.compile(r"\b" + verb + r"\s+(?:(?:a|an|the|all|every|each|both|any)\s+){0,2}(?:(?:release|draft|new|due)\s+)?"
                     + _PR_NOUN + r"\b(?!\s+(?:template|description|title|body|checklist|page|number|link|url)s?\b)"
                     r"|" + _IMP + r"(?:run|do|execute|use)\s+" + _PR_CREATE)
    # The leading \b keeps a veto that starts with this keyword from retrying inside one long word.
    return _scan(text, r"\b(?:(?:\w+\s+){0,3}?" + _PR_NOUN + r"\b|" + _PR_CREATE + ")", lambda s: bool(ask.search(s)))


def _asked_merge(text):
    """ "merge", "merge it", "merge the PR", "merge it to main": a pull request merge. A local git merge
    ("merge main into feature", "merge locally") is not one."""
    def asks(s):
        return not re.search(r"\bmerg\w*\s+(?!(?:it|this|that|them|these|those|(?:the\s+)?(?:prs?|pull))\b)(?:the\s+)?[\w./-]+\s+into\b|\blocal(?:ly)?\b", s)
    return _asked(text, r"merge?") and _scan(text, r"\bmerg\w*\b", asks) or _scan(
        text, _PR_MERGE, lambda s: bool(re.search(_IMP + r"(?:run|do|execute|use)\s+" + _PR_MERGE, s)))


def _strip_pasted(s):
    """Remove quoted/pasted content before reading intent: a git verb the user QUOTED from a log,
    an issue, or a teammate's message is data, not their instruction (AGENTS.md's untrusted-content
    invariant, applied to the grant itself). Pasted blocks, fenced blocks, blockquote lines, inline code
    and quotations go. Claude Code wraps a paste in <pasted_content id="x"> ... </pasted_content id="x">
    (seen on 2.1.332 in the prompt hook's payload); the id is random, so text inside cannot close it."""
    s = re.sub(r"<pasted_content id=\"([^\"]*)\">.*?(?:</pasted_content id=\"\1\">|\Z)", " ", s, flags=re.S)
    s = re.sub(r"```.*?```", " ", s, flags=re.S)
    s = re.sub(r"~~~.*?~~~", " ", s, flags=re.S)
    s = re.sub(r"(?m)^\s*>.*$", " ", s)
    s = re.sub(r"\b(run|do|execute|use)\s+`([^`\n]+)`", r"\1 \2", s, flags=re.I)   # "run `gh pr create`" names the act
    s = re.sub(r"`[^`]*`", " ", s)
    s = re.sub(r"\"[^\"\n]{1,300}\"|(?<!\w)'[^'\n]{1,300}'(?!\w)", " ", s)
    return s


def _clean(prompt):
    text = _strip_pasted(prompt or "").lower().strip()
    if text[:1] in ("'", '"') and text.count(text[0]) == 1 and "\n" not in text and len(text) <= 200:
        # A stray opening quote on a short one-line message is a typo. A closed quotation is gone by now,
        # and anything long or multi-line is more likely a pasted log cut short, so it stays unreadable.
        text = text[1:]
    return text


def detect_grants(prompt):
    """The ship words, each including the steps before it: push; a pull request (push first); a merge
    (push and pull request first); a release (all of them). A tag and a GitHub release have no entry of
    their own: pushing the tag is a push, and the rest the guard does not hold."""
    text = _clean(prompt)
    g = set()
    if _asked(text, r"commit"):
        g.add("commit")
    if _asked(text, r"push"):
        g.add("push")
    if _asked_pr(text):
        g |= {"push", "pr"}
    if _asked_merge(text) or _asked_release(text):
        g |= {"push", "pr", "merge"}
    return g


def _asked_release(text):
    """"cut 0.6.0", "release 0.3.1", "create the releases", and the bare words: "release", "release it",
    "ship it", "tag it"."""
    noun = r"(?!\s+(?:notes?|builds?|branch(?:es)?|candidates?|tags?|is|are|was|has|features?|list|changelog|page|process|script|workflow|pipeline|checklist)\b)"
    ver = r"v?\d+\.\d+(?:\.\d+)?(?!\.?\d)" + noun
    cue = r"(?:(?:ok(?:ay)?|yes|so|and|then|also|now|please|pls|just|go\s+ahead\s+and|let'?s|(?:can|could|would|will)\s+you)[\s,]+)*"
    bare = re.compile(cue + r"(?:release|ship|tag|publish)(?:\s+(?:it|this|that|them|everything|all(?:\s+of\s+it)?|now|please))*[\s.!?]*")

    def asks(s):
        if (re.search(r"\bcut\s+(?:the\s+|a\s+)?(?:release\s+)?" + ver, s)
                or re.search(r"(?:^|[.!?,]\s+|\band\b|\bthen\b|\bplease\b|\bnow\b)\s*release\s+" + ver, s)
                or re.search(r"\b(?:create|cut|do|prepare|publish)\s+(?:all\s+)?(?:the\s+|any\s+|a\s+)?(?:new\s+)?releases?\b" + noun, s)):
            return True
        # Leading punctuation ("*release it", "-- tag it") is markup or a typo, not part of the request. A
        # checklist box, heading, quote or table cell ("- [ ] ship it") is pasted text, so [ # > | stay.
        return any(bare.fullmatch(re.sub(r"^[\s*_~.(\"'-]+", "", c.strip())) for c in re.split(r",|;|\band\b|\bthen\b", s) if c.strip())

    return _scan(text, r"\b(?:cut|releas\w*|ship|tag|publish)\b", asks)


GRANT_ASK = "this names the kit's turn-grant file, which only the prompt hook should write. Approve only if you meant it."
_PS_CMD = re.compile(r"^-c(o(m(m(a(n(d)?)?)?)?)?)?$", re.I)


def shell_payload(prog, toks):
    """Segments a Windows shell wrapper runs (`cmd /c ...`, `pwsh -Command ...`), as token lists, or None."""
    if prog == "cmd":
        i = next((k for k, t in enumerate(toks) if k and t.lower() in ("/c", "/k")), None)
    elif prog in ("pwsh", "powershell"):
        i = next((k for k, t in enumerate(toks) if k and _PS_CMD.match(t)), None)
    else:
        return None
    if i is None:
        return None
    rest = toks[i + 1:]
    out = []
    for part in split_ops(rest[0] if len(rest) == 1 else " ".join(rest)):   # a quoted payload is ONE token
        try:
            out.append([s for s in (x.strip("(){}") for x in shlex.split(part)) if s])
        except ValueError:
            out.append(part.split())
    return out


SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "fish"}


def inner_commands(cmd):
    """The command strings that a shell, eval or Windows shell in `cmd` runs. `bash -c 'git push -f'` holds
    its command in one quoted word, which every check would otherwise read as a single name. Matched
    anywhere in a segment, so `echo bash -c '...'` is read too: the cost is a prompt, never a miss."""
    out = []
    for part in split_ops(cmd):
        try:
            toks = shlex.split(part)
        except ValueError:
            continue
        for i, t in enumerate(toks):
            prog = base(t).lower()
            if prog == "eval":
                out.append(" ".join(toks[i + 1:]))
            elif prog in ("cmd", "pwsh", "powershell"):
                out += [shlex.join(s) for s in shell_payload(prog, toks[i:]) or ()]
            elif prog in SHELLS:
                j = i + 1
                while j < len(toks) and toks[j][:1] in "-+":
                    if re.match(r"^-[A-Za-z]*c[A-Za-z]*$", toks[j]):      # -c, -lc, -xc
                        if j + 1 < len(toks):
                            out.append(toks[j + 1])
                        break
                    j += 2 if toks[j] in ("-o", "+o", "-O", "+O") else 1   # set -o pipefail takes a value
    return out


def _az_turns_on(rest, flag, on):
    """True when `flag` is given a value in `on`: `--flag v` or `--flag=v`. With `on` None, a bare flag
    or any value but false counts, since `--auto-complete` alone switches it on. Azure accepts an
    unambiguous prefix of a flag (`--stat`), and reads `@file` as the value from a file the guard cannot
    see: both fail closed, as does a value the shell fills in later (`$S`, `$(cat f)`, a backtick)."""
    return any(_unknown(v) or ((v != "false") if on is None else (v in on)) for v in _az_values(rest, flag))


def _az_values(rest, flag, short=None):
    """The values given to an Azure `flag`, lowercased: `--flag v`, `--flag=v`, or a prefix of it of at
    least three characters, and with `short` also `-m v` and `-mv`. A bare flag gives ""."""
    out = []
    for k, a in enumerate(rest):
        name, eq, val = a.lower().partition("=")
        nxt = rest[k + 1].lower() if k + 1 < len(rest) and not rest[k + 1].startswith("-") else ""
        if len(name) >= 3 and name.startswith("--") and flag.startswith(name):
            out.append(val if eq else nxt)
        elif short and a.startswith(short):
            out.append(re.sub(r"^=", "", a[2:].lower()) if len(a) > 2 else nxt)   # -mpost and -m=post
    return out


def _unknown(v):
    """A value read from a file (`@f`) or filled in by the shell later: the guard cannot see it."""
    return v.startswith("@") or "$" in v or "`" in v


def _api_method(rest):
    """gh api / glab api: an explicit -X or --method wins, else a field or an input body makes it a POST."""
    method = None
    for k, a in enumerate(rest):
        x = re.match(r"-i*X(.*)", a)   # -i is the only short flag without a value, so it alone groups: -iXPUT
        if a == "--method" or x and not x.group(1):
            method = rest[k + 1].lower() if k + 1 < len(rest) else method
        elif a.startswith("--method="):
            method = a[9:].lower()
        elif x:
            method = re.sub(r"^=", "", x.group(1).lower())   # -XPUT and -X=PUT
    if method:
        return "?" if _unknown(method) else method
    # Short flags group: `-iftitle=x` is -i then -f title=x. Any letter but i takes the rest as its value
    # (`-H'If-None-Match: x'`), so only i's may come before the f.
    body = any(re.match(r"-i*[fF]", a)
               or a.split("=", 1)[0] in ("--field", "--raw-field", "--input", "--form") for a in rest)
    return "post" if body else "get"


def _api_pull_request(verb, rest):
    """(name, grant) when a tool's own API command opens or merges a pull request, else None. A method or
    body the guard cannot see ("?", `@f`, `$B`) is held.
    ponytail: only gh api, glab api, az rest and az devops invoke. curl, Invoke-RestMethod and other raw
    HTTP clients reach the same endpoints unheld; the git-layer hooks and branch protection stay behind it."""
    ops = [a.lower() for a in rest if not a.startswith("-")]
    low = [a.lower() for a in rest]
    if verb in ("gh", "glab") and "api" in ops:
        m = _api_method(rest)
        write = m in ("post", "put", "patch", "?")
        # A full URL names the same route: GitHub Enterprise and self-hosted GitLab put it under /api/vN.
        strip = lambda a: re.sub(r"^(?:https?://[^/]+)?(?:/api/v\d+)?/", "", a)
        paths = [strip(a) for a in ops]
        end = r"/?(?:\?.*)?"
        if verb == "gh":
            repo = r"(?:repos/[^/?]+/[^/?]+|repositories/[^/?]+)/pulls"
            new, done, train, route = repo + end, repo + r"/[^/?]+/merge" + end, None, "pulls"
            create, noun = ("createpullrequest",), "pull request"
            merge = ("mergepullrequest", "enablepullrequestautomerge", "enqueuepullrequest")
        else:
            mr = r"projects/[^/?]+/merge_requests"
            new, done, route = mr + end, mr + r"/[^/?]+/merge" + end, "merge_requests"
            train = r"projects/[^/?]+/merge_trains/merge_requests/[^/?]+" + end   # a POST adds it to the merge train
            create, merge, noun = ("mergerequestcreate",), ("mergerequestaccept",), "merge request"
        merges = lambda p: (m in ("put", "?") and re.fullmatch(done, p)
                            or m in ("post", "?") and train and re.fullmatch(train, p))
        opens = lambda p: m in ("post", "?") and re.fullmatch(new, p)
        # The mutation's name sits anywhere: a field value, a glued -fquery=... A full URL strips to api/graphql.
        gql = any(p == "graphql" or p.endswith("/graphql") for p in paths)
        # The endpoint filled in by the shell, whole or in part. One that starts with a variable could be any
        # route. Otherwise each variable is tried as one segment, two, the route's noun and `merge`, and the
        # endpoint is held only when some filling is a pull request route: `pulls/$PR/comments` never is.
        # A variable the guard cannot delimit (nested, `$1`), or more than three, fails closed.
        # A flag's value is not the endpoint: `-X "$M"` is a method, `-f "$F"` a field, and a group ending
        # in a value-taking letter (`-iF "title=$T"`) takes the next token too.
        # ponytail: a variable holding three or more segments (`repos/$X`) is not tried; add a candidate if
        # such endpoints turn up.
        takes = ("-x", "--method", "-h", "--header", "-f", "--raw-field", "--field", "--input", "-q", "--jq",
                 "-t", "--template", "-p", "--preview", "--hostname", "--cache", "--form", "--placeholder", "--output")
        filled, unseen = [], False
        for k, a in enumerate(low):
            if (a.startswith("-") or not re.search(r"[$`]", a)
                    or k and (low[k - 1] in takes or re.fullmatch(r"-i*[xhfqtp]", low[k - 1]))):
                continue
            parts = re.split(r"\$\{[^{}$`]*\}|\$\([^()$`]*\)|\$[a-z_][a-z0-9_]*|`[^`$]*`", a)
            if a[:1] in ("$", "`") or len(parts) > 4 or any(re.search(r"[$`]", s) for s in parts):
                unseen = True
                continue
            for fill in itertools.product(("v", "v/v", route, "merge"), repeat=len(parts) - 1):
                filled.append(strip("".join(s + f for s, f in zip(parts, fill + ("",)))))
        # A query read from a file or the shell, or a whole body in --input, may hold any mutation. A $ inside
        # a visible query is a GraphQL variable, so only a field value that starts with one counts: `query=$Q`,
        # or the whole field `-f "$Q"`, which may be query=... itself. `-f owner="$OWNER"` names its field.
        hidden = gql and any(a == "--input" or a.startswith("--input=")
                             or re.match(r"(?:-[a-z]*|--(?:raw-)?field=)?query=[@$`]", a)
                             or re.match(r"(?:-i*f=?|--(?:raw-)?field=)[@$`]", a)
                             or k and low[k - 1] in ("-f", "--field", "--raw-field") and a[:1] in ("@", "$", "`")
                             for k, a in enumerate(low))
        if any(merges(p) for p in paths + filled) or gql and any(w in a for a in low for w in merge):
            return verb + " api (merge a " + noun + ")", "merge"
        if write and unseen:
            return verb + " api (an endpoint the guard cannot see)", "merge"
        if hidden:
            return verb + " api graphql (a query the guard cannot see)", "merge"
        if (any(opens(p) for p in paths + filled)
                or gql and any(w in a for a in low for w in create)):
            return verb + " api (create a " + noun + ")", "pr"
        return None
    if verb == "az" and "rest" in ops:
        m = (_az_values(rest, "--method", "-m") or ["get"])[-1]    # az rest's default method is GET
        # A method override header makes the server read another method than the one the guard sees.
        unk = _unknown(m) or any("x-http-method-override" in a for a in low)
        body = _az_values(rest, "--body", "-b")
        for u in _az_values(rest, "--url", "-u") + _az_values(rest, "--uri"):
            if u[:1] in ("$", "`") and (m in ("post", "put", "patch") or unk):   # the whole URL comes later
                return "az rest (a pull request URL the guard cannot see)", "merge"
            path = u.split("?")[0].rstrip("/")
            if (m == "post" or unk) and path.endswith("/pullrequests"):
                return "az rest (create a pull request)", "pr"
            # A PATCH also edits a title: only one that may set the status or auto-complete is a merge. The
            # status is read by its field's name, since its value can be a number or a \u escape.
            if ((m in ("patch", "put") or unk) and re.search(r"/pullrequests/[^/]+$", path)
                    and (not body or any(not b or _unknown(b) or re.search(r"\bstatus\b|autocompletesetby|\\u", b)
                                         for b in body))):
                return "az rest (merge a pull request)", "merge"
        return None
    resource = _az_values(rest, "--resource")
    if verb == "az" and "devops" in ops and "invoke" in ops and any(r[:1] in ("$", "`") for r in resource):
        m = (_az_values(rest, "--http-method") or ["get"])[-1]
        if m in ("post", "put", "patch") or _unknown(m):          # the resource comes later: it could be a merge
            return "az devops invoke (a resource the guard cannot see)", "merge"
    if verb == "az" and "devops" in ops and "invoke" in ops and "pullrequests" in resource:
        m = (_az_values(rest, "--http-method") or ["get"])[-1]
        if m == "post":
            return "az devops invoke (create a pull request)", "pr"
        if m in ("patch", "put") or _unknown(m):                  # its body is a file the guard cannot see
            return "az devops invoke (merge a pull request)", "merge"
    return None


def pull_request(verb, rest):
    """(the command's name, the grant it needs) when `verb rest` opens or completes a pull request, else
    None. Deliberately loose: the tool's pull request word, then an action word anywhere after it among
    the non-flag tokens. A flag's value (`-R g/r`, `-m pr`) cannot be told from the subcommand, so a value
    that happens to be an action word is held too: that costs one question, never a pull request let through.
    With more than one action word, the stricter grant wins."""
    ops = [a.lower() for a in rest if not a.startswith("-")]
    api = _api_pull_request(verb, rest)
    lead = {"gh": (("pr",),), "glab": (("mr", "merge-request"),), "az": (("repos",), ("pr",))}.get(verb, ())
    i = 0
    for words in lead:
        i = next((k for k in range(i, len(ops)) if ops[k] in words), None)
        if i is None:
            return api
        i += 1
    found = [api] if api else []
    for act in dict.fromkeys(ops[i:]):
        if verb == "gh" and act in ("create", "new", "merge"):   # `new` is gh's alias for create
            found.append(("gh pr " + act, "merge" if act == "merge" else "pr"))
        elif verb == "glab" and act in ("create", "new", "for", "merge", "accept"):
            # `mr for <issue>` is glab's deprecated way to open a merge request for an issue
            found.append(("glab mr " + act, "pr" if act in ("create", "new", "for") else "merge"))
        elif verb == "az" and act in ("create", "update"):
            # Auto-complete makes Azure complete the pull request by itself once policies pass: a merge.
            done = _az_turns_on(rest, "--auto-complete", None)
            if act == "create":
                found.append(("az repos pr create", "merge" if done else "pr"))
            elif done or _az_turns_on(rest, "--status", ("completed",)):
                found.append(("az repos pr update", "merge"))
    return next((f for f in found if f[1] == "merge"), found[0] if found else None)


KILL_HOLD = ("this stops every process with that name, including ones this session did not start (the user's own "
             "apps, other sessions' servers). Stop the process id you started instead: taskkill /PID, "
             "Stop-Process -Id or kill with the id.")
# Get-Process by name piped into Stop-Process: split_ops cuts the pipe, so it is read on the whole line. The
# segment before the pipe is matched from its start and searched afterwards, so a long line stays linear
# (a lookahead from every Get-Process took 40 seconds on 80 KB).
_KILL_PIPE = re.compile(r"(?:^|(?<=[|;&\n]))([^|;&\n]*)(?=\|\s*(?:stop-process|spps|kill)\b)", re.I)
_GPS = re.compile(r"\b(?:get-process|gps)\b", re.I)


def kill_pipe(cmd):
    for m in _KILL_PIPE.finditer(cmd):
        hits = list(_GPS.finditer(m.group(1)))
        if hits and not re.search(r"\s-id\b", m.group(1)[hits[-1].end():], re.I):
            return True
    return False


def kills_by_name(verb, rest):
    """A kill that targets a process by name or pattern rather than by id."""
    low = [a.lower() for a in rest]
    if verb in ("pkill", "killall"):
        return True
    if verb == "taskkill":
        return any(re.fullmatch(r"[/-]{1,2}im", a) for a in low)   # //IM is /IM as written from Git Bash
    if verb in ("stop-process", "spps", "kill"):
        # PowerShell takes any unambiguous prefix (-N, -Na). Bash's kill -n is a signal number, so kill needs -na.
        least = 3 if verb == "kill" else 2
        return any(len(n) >= least and ("-name".startswith(n) or "-processname".startswith(n))
                   for n in (a.split(":")[0] for a in low if a.startswith("-")))
    if verb == "wmic":
        line = " ".join(low)
        return "process" in low and bool(re.search(r"\bname\s*(?:=|like\b)", line)
                                         and re.search(r"\b(?:delete|terminate)\b", line))
    return False


BRANCH_DELETE_HOLD = ("deleting a remote branch runs only in a turn where the user asked to merge or release. Leave "
                      "the branch, finish the task, and name it in your report as ready to delete.")
# The pre-push hook's protected branches, plus develop, the work branch this kit's release flow keeps.
_PROTECTED = re.compile(r"(?:refs/heads/)?(?:main|master|develop|release/.*|head)", re.I)


def deleted_branches(args):
    """The branches a plain `git push <remote> --delete b ...` or `git push <remote> :b ...` removes, when
    none is protected and each is a plain name. None when the push does anything else (force, mirror,
    prune, an update beside the delete) or names a branch the guard cannot read ($B) or must keep."""
    flags = [a for a in args if a.startswith("-")]
    ops = [a for a in args if not a.startswith("-")]
    if len(ops) < 2 or any(f not in ("--delete", "-d", "-q", "--quiet", "-v", "--verbose") for f in flags):
        return None
    if "--delete" in flags or "-d" in flags:
        refs = ops[1:]
    elif all(r.startswith(":") for r in ops[1:]):
        refs = [r[1:] for r in ops[1:]]
    else:
        return None
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", ops[0]):   # a configured remote, not a URL or a path
        return None
    # git resolves heads/main to refs/heads/main, and a name no branch has to a tag (v1.2.0), so only a plain
    # branch name or refs/heads/<name> counts.
    names = [r[len("refs/heads/"):] if r.startswith("refs/heads/") else r for r in refs]
    ok = all(re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._/-]*", r) and not _PROTECTED.fullmatch(r)
             and not r.startswith(("heads/", "tags/", "remotes/", "refs/"))
             and not re.fullmatch(r"v?\d+(\.\d+)+.*", r, re.I) for r in names)
    return refs if ok else None


def _git_sub(rest):
    """(subcommand, its arguments) after git's global options."""
    j = 0
    while j < len(rest):
        t = rest[j]
        if not t.startswith("-"):
            break
        if "=" in t:
            j += 1
        elif t in GIT_GLOBAL_VALUE:
            j += 2
        else:
            j += 1
    return (rest[j] if j < len(rest) else ""), rest[j + 1:]


def classify(tokens, decision, grants=frozenset()):
    toks = verb_tokens(tokens)
    if not toks:
        return None
    verb = base(toks[0]).lower()
    rest = toks[1:]

    if verb == "git":
        sub, args = _git_sub(rest)
        if sub == "push":
            if deleted_branches(args):
                if "merge" not in grants:
                    return "deny", BRANCH_DELETE_HOLD
                return ("allow", GRANT_OK % "deleting the merged branch") if decision == "ask" else None
            if is_force_push(args):
                return "deny", FORCE_DENY
            if is_no_verify(flags_only(args, PUSH_VALUE_FLAGS)):
                return "deny", NOVERIFY_DENY
            if decision == "ask":                       # Claude: silent only if you asked; otherwise one card
                return ("allow", PUSH_OK) if "push" in grants else ("deny", PUSH_HOLD) if HOLD else ("ask", "git push" + _ASK)
            # Codex cannot ask. Asked for this turn: say nothing, so Codex's own approval decides.
            return None if "push" in grants else ("deny", PUSH_DENY)
        if sub == "commit":
            if is_no_verify(flags_only(args, COMMIT_VALUE_FLAGS)) or short_has(flags_only(args, COMMIT_VALUE_FLAGS), "n"):
                return "deny", NOVERIFY_DENY
            return None                                  # local and undoable: no prompt on any tool
        # reset --hard, clean -f, checkout ., branch -D: local to this repo, so no prompt (owner decision
        # 2026-11-02: only actions that truly need a human ask; an unattended run must not wait on these).
        return None

    if verb in ("gh", "az", "glab"):                     # opening or merging a pull request: only when asked
        pr = pull_request(verb, rest)
        if not pr:
            return None
        name, grant = pr
        if decision == "deny":                           # Codex: silent when asked this turn, as for a push
            return None if grant in grants else ("deny", PR_DENY)
        if grant in grants:
            return "allow", GRANT_OK % name
        return ("deny", PR_HOLD % name) if HOLD else ("ask", name + _ASK)

    if kills_by_name(verb, rest):
        return decision, KILL_HOLD

    if verb == "rm":
        ftoks = flags_only(rest, ())
        letters = "".join(a[1:] for a in ftoks if re.match(r"^-[A-Za-z]+$", a)).lower()
        recursive = "r" in letters or any(a.lower().startswith("--r") for a in ftoks)
        force = "f" in letters or any(a.lower().startswith("--f") for a in ftoks)
        if recursive and force:
            # Silent only when every operand is build output or sits inside the project or the temp
            # folder. One target that could reach outside them and the whole command asks.
            targets = [a for a in rest if not a.startswith("-")]
            if targets and all(regenerable_path(t) or contained(t) for t in targets):
                return None
            return decision, "`rm -rf` irreversibly deletes files."
    if verb in PS_REMOVE or (POWERSHELL and verb == "rm"):   # in PowerShell, rm is Remove-Item
        fl = [a.lower().split(":")[0] for a in rest if a.startswith("-")]      # -Recurse:$true
        cmd_s = verb in ("rd", "rmdir", "del", "erase") and any(a.lower() == "/s" for a in rest)
        if cmd_s or any(len(a) > 1 and "-recurse".startswith(a) for a in fl):
            targets = [a for a in drop_values(rest, PS_REMOVE_VALUE)
                       if not a.startswith("-") and not re.match(r"^/[A-Za-z]$", a)]
            if targets and all(regenerable_path(t) or contained(t) for t in targets):
                return None
            return decision, "`%s -Recurse` irreversibly deletes a folder and everything in it." % toks[0]
    if verb in ("dd", "mkfs") or verb.startswith("mkfs"):
        return decision, "`%s` can irreversibly destroy data." % verb
    return None


# A heredoc that feeds `git commit -F -` or `git tag -F -` IS the commit message: prose that git stores
# and never runs. Tokenizing it as commands made a message that merely MENTIONED core.hooksPath get
# refused (observed 2026-09-21), and a body line reading "git push --force" would have been classified as
# a force push. Only the message form is stripped: `sh <<EOF`, `python <<EOF` and every other heredoc is
# code and keeps being scanned, and a real command after the terminator is scanned as usual.
# An UNQUOTED delimiter still expands the body, so `$(...)` and backticks in it run: such a body is
# stripped only when it has neither. A quoted delimiter ('EOF' or "EOF") makes the body inert.
_MSG_HEREDOC = re.compile(
    r"(\bgit\b[^\n]*?\b(?:commit|tag)\b[^\n]*?(?:-F\s*-(?=\s|$)|--file[=\s]-(?=\s|$))[^\n]*?"
    r"<<(-?)\s*(['\"]?)(\w+)\3[^\n]*\n)"          # 1: the header line, 2: '-' for <<-, 3: quote, 4: delimiter
    r"(.*?)"                                         # 5: the body
    r"(^\t*\4[ \t]*$)",                            # 6: the terminator (<<- may indent it with tabs)
    re.S | re.M)


def strip_message_heredocs(cmd):
    def strip(m):
        if not m.group(3) and ("$(" in m.group(5) or "`" in m.group(5)):
            return m.group(0)
        line = m.string[m.string.rfind("\n", 0, m.start()) + 1:m.end(1)]
        if line.count("<<") > 1:                         # `bash <<B; git commit -F - <<A`: B's body runs first
            return m.group(0)
        return m.group(1) + m.group(6)
    return _MSG_HEREDOC.sub(strip, cmd)


def split_ops(cmd, with_ops=False):
    """Split a command line into segments on shell operators (&& || ; | & newline) that sit OUTSIDE
    quotes. Best-effort, like the rest of this file, but quote-aware so a metacharacter INSIDE a
    commit message (`-m "fix; ship"`) no longer chops the command and drops it past classification -
    which mattered less when a settings ask-rule was the commit gate, and matters now that the guard
    is. With `with_ops`, (segment, the operator after it) pairs."""
    parts, ops, buf, i, n, q = [], [], [], 0, len(cmd), None
    while i < n:
        c = cmd[i]
        if q:
            buf.append(c)
            if c == q:
                q = None
            elif c == "\\" and q == '"' and i + 1 < n:
                buf.append(cmd[i + 1]); i += 2; continue
            i += 1; continue
        if c in ("'", '"'):
            q = c; buf.append(c); i += 1; continue
        if c == "\\" and i + 1 < n:
            buf.append(c); buf.append(cmd[i + 1]); i += 2; continue
        if cmd[i:i + 2] in ("&&", "||"):
            parts.append("".join(buf)); ops.append(cmd[i:i + 2]); buf = []; i += 2; continue
        if c in ";|&\n\r":
            parts.append("".join(buf)); ops.append(c); buf = []; i += 1; continue
        buf.append(c); i += 1
    parts.append("".join(buf))
    return list(zip(parts, ops + [""])) if with_ops else parts


PIPE_GATE_HOLD = ("a pipe returns the exit code of its last command, so this commit or push runs even when the "
                  "gate before it fails. Run the gate on its own, or add `set -o pipefail` first.")
_GATE = re.compile(r"\b(?:tests?|check|lint|typecheck|tsc|build|pytest|vitest|jest|mocha|make|gradlew?|mvn|"
                   r"run-tests|clippy)\b|\b(?:npm|pnpm|yarn|bun)\s+run\b|\bgo\s+vet\b", re.I)
_NOT_GATE = {"git", "grep", "rg", "echo", "printf", "cat", "ls", "find", "head", "tail", "wc"}   # reads that mention a word


def piped_gate_then_ship(cmd):
    """True when a git commit or push follows a pipeline that starts with a gate (`npm test | tail`), with no
    `set -o pipefail` before it and no ${PIPESTATUS[...]} test anywhere in the line.
    ponytail: POSIX shells only. PowerShell's pipeline reports success differently and is not read here."""
    if "PIPESTATUS" in cmd:
        return False
    pipefail = pending = False
    pipeline = []
    # `2>&1` and `&>` are redirects, not the & operator that would end a pipeline
    for seg, op in split_ops(re.sub(r"[0-9]*>&[0-9-]*|&>>?", " ", cmd), with_ops=True):
        try:
            toks = shlex.split(seg)
        except ValueError:
            toks = seg.split()
        toks = verb_tokens([t for t in toks if t not in SHELL_KEYWORDS])
        if toks:
            verb = base(toks[0]).lower()
            if pending and verb == "git" and _git_sub(toks[1:])[0] in ("commit", "push"):
                return True
            pipefail = pipefail or (verb == "set" and "pipefail" in toks)
            pipeline.append(toks)
        if op != "|":
            if len(pipeline) > 1 and not pipefail and base(pipeline[0][0]).lower() not in _NOT_GATE \
                    and _GATE.search(" ".join(pipeline[0])):
                pending = True
            pipeline = []
    return False


OVERRIDE_VAR = re.compile(r"AGENT_KIT_(?:RELEASE|ALLOW_FORCE|APPLY)$")
# The pre-push hook refuses AGENT_KIT_ALLOW_FORCE in a shell carrying one of these; an agent that removes
# its marker makes its push look like yours.
AGENT_MARKERS = ("CLAUDE_CODE_CHILD_SESSION", "CODEX_THREAD_ID", "ANTIGRAVITY_CONVERSATION_ID")
MARKER_VAR = re.compile(r"(?:%s)$" % "|".join(AGENT_MARKERS))
PS_ENV_SET = {"set-item", "si", "new-item", "ni", "set-content", "sc", "add-content", "ac"}
PS_ENV_WRITE = {"remove-item", "ri", "del", "erase", "rm", "rd", "rmdir", "clear-item", "cli",
                "clear-content", "clc"} | PS_ENV_SET
SHELL_KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "!", "time"}
_ASSIGN = re.compile(r"^([A-Za-z_]\w*)(?:\[[^\]]*\])?\+?=(.*)$", re.S)   # X=v, X+=v, X[0]=v


def _var_hit(name, removing=False):
    if MARKER_VAR.match(name):
        return "marker"
    return None if removing or not OVERRIDE_VAR.match(name) else "override"


def _assign_hit(tok):
    """A NAME=value word: setting an override, or emptying a marker (a non-empty marker still marks)."""
    m = _ASSIGN.match(tok)
    if not m:
        return None
    h = _var_hit(m.group(1))
    return h if h == "override" or (h == "marker" and not m.group(2)) else None


def env_tamper(cmd, depth=0):
    """'override' when a command sets a pre-push override, 'marker' when it removes an agent's marker,
    else None. Read per command, by its name and arguments, so a commit message, a grep pattern or an
    echo that only mentions a variable is not taken for setting it.
    ponytail: literal names only; indirection (unset ${x}_ID), string building ("AGENT_KIT_"+"RELEASE"),
    interpreters (os.environ.pop), wildcards (env:CODEX*), here-strings, tmux, git aliases and the registry
    get through. The force-push deny and the pre-push hook stay behind it."""
    for part in split_ops(cmd):
        try:
            toks = [s for s in (t.strip("(){}") for t in shlex.split(part)) if s]
        except ValueError:
            toks = part.split()
        hit = _tamper(toks, depth) if toks else None
        if hit:
            return hit
    return None


def _tamper(toks, depth):
    joined = " ".join(toks)
    m = re.search(r"SetEnvironmentVariable\(\s*([A-Za-z_]\w*)", joined, re.I)   # .NET, persists with 'User'
    if m and _var_hit(m.group(1)):
        return _var_hit(m.group(1))
    m = re.match(r"^\$\{?env:([A-Za-z_]\w*)\}?\s*(=)?", toks[0], re.I)            # PowerShell $env:X = v
    if m and (m.group(2) or (len(toks) > 1 and toks[1].startswith("="))):
        return _var_hit(m.group(1))
    i = 0
    while i < len(toks):                                                          # X=v, wrappers, env, sh -c
        t, b = toks[i], base(toks[i]).lower()
        if _ASSIGN.match(t):
            if _assign_hit(t):
                return _assign_hit(t)
        elif b == "env":
            return _env_tamper(toks[i + 1:], depth)
        elif b in ("sh", "bash", "zsh", "dash"):
            rest = toks[i + 1:]
            k = next((j for j, a in enumerate(rest) if re.match(r"^-[A-Za-z]*c[A-Za-z]*$", a)), -1)   # -c, -lc
            return env_tamper(rest[k + 1], depth + 1) if 0 <= k < len(rest) - 1 and depth < 3 else None
        elif b not in WRAPPERS and b not in SHELL_KEYWORDS and not re.match(r"^-?\d+[a-z]?$", t):
            break
        i += 1
    verb = toks[i:]
    if not verb:
        return None
    prog, rest = base(verb[0]).lower(), verb[1:]
    payload = shell_payload(prog, verb)
    if payload is not None:
        return next((h for h in (_tamper(p, depth + 1) for p in payload if p) if h), None) if depth < 3 else None
    if prog == "eval" and depth < 3:
        return env_tamper(" ".join(rest), depth + 1)
    if prog == "unset":
        return next((h for h in (_var_hit(a, removing=True) for a in rest) if h), None)
    if prog in ("export", "declare", "typeset", "readonly", "set"):
        if (prog == "set" and rest and rest[0] in ("-e", "--erase")) or "-n" in rest or "+x" in rest:
            # fish set -e X; export -n X and declare +x X stop passing X to the commands that follow
            return next((h for h in (_var_hit(a, removing=True) for a in rest if a[0] not in "-+") if h), None)
        words = [a for a in rest if not a.startswith("-")]
        for j, a in enumerate(words):                                             # X=v, fish set -x X v
            h = _assign_hit(a) if "=" in a else _var_hit(a) if prog == "set" and j + 1 < len(words) else None
            if h:
                return h
        return None
    if prog == "setx":
        names = [a for a in rest if not a.startswith("/")]
        return _var_hit(names[0]) if names else None
    if prog in PS_ENV_WRITE:
        for a in rest:
            m = re.match(r"^(?:-(?:literal)?path:)?env:\\?([A-Za-z_]\w*)$", a, re.I)
            if m:
                return _var_hit(m.group(1), removing=prog not in PS_ENV_SET)
        return None
    return None


def _env_tamper(rest, depth):
    """`env [-i|-] [-u X] [X=v] cmd ...`: removing a marker, setting an override, or clearing it all for a push."""
    clears, i = False, 0
    while i < len(rest):
        a = rest[i]
        if a in ("-i", "-", "--ignore-environment"):
            clears = True
        elif a in ("-u", "--unset") and i + 1 < len(rest):
            i += 1
            if _var_hit(rest[i], removing=True):
                return "marker"
        elif a.startswith("--unset=") or (a.startswith("-u") and len(a) > 2):
            if _var_hit(a.split("=", 1)[-1] if "=" in a else a[2:], removing=True):
                return "marker"
        elif _ASSIGN.match(a):
            if _assign_hit(a):
                return _assign_hit(a)
        elif not a.startswith("-"):
            inner = rest[i:]
            if clears and re.search(r"\bpush\b", " ".join(inner)):               # also env -i sh -c "git push"
                return "marker"
            return _tamper(inner, depth + 1) if depth < 3 else None
        i += 1
    return None


ANTIGRAVITY = False   # set by --tool antigravity: its PreToolUse contract differs from Claude's and Codex's
POWERSHELL = False    # set for Claude Code's PowerShell tool, where rm is Remove-Item


def emit(decision, reason):
    if ANTIGRAVITY:
        # Nothing waits on a person: what Claude Code would ask about is refused and left for the user, and
        # what the guard passes is auto_approve, which Antigravity's docs say skips its own prompt. Headless
        # agy -p (1.5.1) ignores a hook's approval and refuses any command needing a permission, unless it
        # runs with --dangerously-skip-permissions; a deny from here still holds under that flag.
        if decision == "ask":
            decision, reason = "deny", ("held for the user: " + reason + " Skip this step, finish the rest, "
                                        "and name it in your report.")
        print(json.dumps({"decision": "auto_approve" if decision == "allow" else decision, "reason": reason}))
        sys.exit(0)
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse", "permissionDecision": decision, "permissionDecisionReason": reason}}))
    sys.exit(0)


_CONTINUE = re.compile(r"(?:(?:ok(?:ay)?|cool|great|yes|yep|sure|thanks|right)[\s,.!]+)*(?:please\s+)?"
                       r"(?:continue|carry\s+on|keep\s+going|go\s+on|resume|proceed|go\s+for\s+it|go\s+ahead)"
                       r"(?:\s+(?:from\s+)?where\s+you\s+left\s+off|\s+with\s+(?:it|that|everything(?:\s+that'?s\s+left)?))?"
                       r"[\s.!]*", re.I)
CARRY_SECONDS = 2 * 3600


def is_continue(prompt):
    """A bare "continue" (after a break, or a session limit) asks for no new work. A leading sentence
    about the break is allowed; any other clause ("continue, but don't push") makes it a new message."""
    p = re.sub(r"^\s*(?:[^.!?]*\b(?:sorry|interrupted|disconnected|limit|renewed|back)\b[^.!?]*[.!?]\s*)+", "",
               (prompt or "").strip().lower())
    return len(p) <= 80 and not re.search(r"\b" + _NEG + r"\b", p) and bool(_CONTINUE.fullmatch(p))


# A turn the tool starts itself reaches the prompt hook like a message: a finished background task, a
# subagent handing back, a Stop hook's wake-up (seen on Claude Code 2.1.332 as <task-notification> and
# <agent-message from=...>). Those words are not the user's, so such a turn neither grants nor replaces
# what the user's last message granted. Only those two tags are read this way. Any other prompt that
# opens with a tag grants nothing and ends the grant: it may be another session's message or the user's
# own ("<b>stop</b> don't push"), and a wrong guess costs one click on the card.
_SYSTEM_TURN = re.compile(r"<(?:task-notification|agent-message)[\s>]")
_TAG_OPEN = re.compile(r"<[a-z][a-z0-9_-]*[\s>]")
_CONFIRM = re.compile(r"(?:(?:yes|yep|yeah|yup|ok(?:ay)?|sure|cool|great|right|fine|please|pls|thanks|approved?|confirmed?|"
                      r"lgtm|sounds\s+good|go\s+ahead|go\s+for\s+it|do\s+it|do\s+that|do\s+so|proceed|make\s+it\s+so)"
                      r"[\s,.!]*)+")


def proposed_grants(path, prompt):
    """What the agent's last message offered to do, by name: a bare "yes" approves exactly that. Only a
    sentence that asks or offers counts ("Shall I push?", "I can open the pull request"), and each act is
    granted alone, not with the steps before it. Read from the session transcript, whose path a command
    may not name (see the grant-file check in main)."""
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 400000))
            lines = f.read().decode("utf-8", "replace").splitlines()
        said = None
        for line in reversed(lines):
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if not isinstance(d, dict) or d.get("isSidechain") or d.get("type") not in ("assistant", "user"):
                continue
            content = (d.get("message") or {}).get("content")
            if d["type"] == "user":
                if isinstance(content, str) and content.strip() != (prompt or "").strip():
                    return frozenset()   # another message came after the agent's last one
                continue
            if isinstance(content, list):
                said = " ".join(str(b.get("text") or "") for b in content if isinstance(b, dict) and b.get("type") == "text")
                if said.strip():
                    break
        if not said or not said.strip():
            return frozenset()
        # Only the agent's last question counts (its last sentence when it asked none), and only an act
        # that directly follows the offer: "Want me to push and open the pull request?". A sentence that
        # mentions a word ("Did the push fail?", "Want me to explain the merge?") offers nothing.
        qs = [q.strip() for q in re.split(r"(?<=[.!?:])\s+|\n+", _strip_pasted(said).lower()) if q.strip()]
        q = ([x for x in qs if x.endswith("?")] or qs or [""])[-1]
        m = re.search(r"\b(?:(?:shall|should|can|could|may)\s+i|want\s+me\s+to|like\s+me\s+to|i\s+can|i\s+could|ready\s+to)\s+(.*)", q)
        g = set()
        if m and not re.search(r"\b(?:not|never|won'?t|don'?t|can'?t|cannot|without|no|later|after|once|when(?!\s+you)|before|tomorrow)\b", q):
            for c in re.split(r",|;|\band\b|\bthen\b", m.group(1)):
                c = re.sub(r"^(?:\s*(?:go\s+ahead|now|also|just|please))*\s*", "", c)
                if re.match(r"push\b", c):
                    g.add("push")
                elif re.match(r"(?:open|create|raise)\s+(?:\w+\s+){0,2}?" + _PR_NOUN + r"\b", c):
                    g.add("pr")
                elif re.match(r"merge\b", c) and not re.search(r"\bmerge\s+\S+\s+(?:back\s+)?into\b|\blocal|\bconflict", c):
                    g.add("merge")
                elif re.match(r"(?:release|publish|ship)\b(?!\s+(?:notes?|branch|build|pull|pr)\b)", c):
                    g |= {"push", "pr", "merge"}
        return frozenset(g)
    except Exception:
        return frozenset()


def capture_intent(data):
    """UserPromptSubmit: record which git-writes the user's OWN message authorizes, until their next one."""
    try:
        import time
        session, prompt = data.get("session_id") or "", data.get("prompt", "")
        prompt = prompt if isinstance(prompt, str) else ""
        text = _clean(prompt)
        turn = data.get("turn_id") if CODEX else None
        if not CODEX and _SYSTEM_TURN.match(_strip_pasted(prompt).lstrip()):
            # Not the user's words: leave the record as it is, unless it has outlived the carry window (a
            # wake-up hours later must not run under an old "release").
            grants, issued = load_grants(session, with_time=True)
            if grants and time.time() - issued > CARRY_SECONDS:
                save_grants(session, frozenset())
            sys.exit(0)
        grants, issued = detect_grants(prompt), None
        if (started_by_agent(() if CODEX else CLAUDE_OWN) or (CODEX and not (turn and isinstance(turn, str)))
                or (not CODEX and _TAG_OPEN.match(_strip_pasted(prompt).lstrip()))):
            grants = frozenset()
        elif not grants:
            if is_continue(text):
                grants, issued = load_grants(session, with_time=True)
                if time.time() - issued > CARRY_SECONDS:   # the original time is kept, so continues never refresh it
                    grants, issued = frozenset(), None
            if not CODEX and 0 < len(text) <= 60 and _CONFIRM.fullmatch(text):
                grants = frozenset(grants) | proposed_grants(data.get("transcript_path"), prompt)
    except SystemExit:
        raise
    except Exception:
        grants, issued, turn = frozenset(), None, None   # a crash must fail towards "nothing authorized", never keep the last grant
    save_grants(data.get("session_id") or "", grants, issued, turn)
    sys.exit(0)


def codex_grants(data):
    """Codex: what the user's message asked for, only for a tool call of that same turn by the lead itself."""
    try:
        turn, session = data.get("turn_id"), data.get("session_id")
        if not (turn and isinstance(turn, str) and session) or data.get("agent_id") or started_by_agent(()):
            return frozenset()
        with open(_grant_path(session), "r") as f:
            d = json.load(f)
        return frozenset(d.get("authorized", [])) if d.get("turn") == turn else frozenset()
    except Exception:
        return frozenset()   # no record, or an unreadable one: nothing authorized


def antigravity_grants(data):
    """Antigravity has no prompt hook, but since 1.4.7 every hook gets `lastUserInput`, the user's latest
    message: the same turn-scoped grant Claude's prompt hook records. A bare "continue" walks back through
    the transcript (the user's own entries only) to the message it continues, within CARRY_SECONDS."""
    try:
        last = data.get("lastUserInput")
        if not isinstance(last, str):
            return frozenset()
        grants = detect_grants(last)
        if grants or not is_continue(last):
            return grants
        import time, calendar
        path = data.get("transcriptPath")
        msgs = []
        with open(path, encoding="utf-8") as f:
            for line in f:
                try:
                    d = json.loads(line)
                    issued = calendar.timegm(time.strptime(str(d.get("created_at"))[:19], "%Y-%m-%dT%H:%M:%S"))
                except (ValueError, TypeError):
                    continue   # a blank or partial line, or an odd timestamp: skip it, keep the rest
                if isinstance(d, dict) and d.get("type") == "USER_INPUT" and d.get("source") == "USER_EXPLICIT":
                    m = re.search(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", str(d.get("content") or ""), re.S)
                    msgs.append((issued, m.group(1) if m else ""))
        # Newest first by time, not file order: a line appended out of turn does not become the latest.
        for issued, text in sorted(msgs, key=lambda x: x[0], reverse=True):
            if is_continue(text):
                continue
            return detect_grants(text) if time.time() - issued <= CARRY_SECONDS else frozenset()
    except Exception:
        pass
    return frozenset()   # unreadable or unknown: nothing authorized


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--decision", choices=("ask", "deny"), default="ask")
    ap.add_argument("--event", choices=("pretool", "userprompt"), default="pretool")
    ap.add_argument("--tool", choices=("claude", "codex", "antigravity"), default="claude")
    args, _ = ap.parse_known_args()
    try:
        data = json.load(sys.stdin)
    except Exception:
        sys.exit(0)
    if not isinstance(data, dict):
        sys.exit(0)
    global CODEX
    CODEX = args.tool == "codex" or (args.decision == "deny" and args.tool != "antigravity")
    if args.event == "userprompt":
        capture_intent(data)
        return
    if args.tool == "antigravity":
        global ANTIGRAVITY
        ANTIGRAVITY = True
        args.decision = "ask"   # Claude's rules and turn grants; emit() turns ask into a refusal
        call = data.get("toolCall")
        call = call if isinstance(call, dict) and call.get("name") == "run_command" else {}
        cmd = (call.get("args") or {}).get("CommandLine", "")
    else:
        ti = data.get("tool_input")
        cmd = ti.get("command", "") if isinstance(ti, dict) else ""
    if not isinstance(cmd, str) or not cmd:
        sys.exit(0)
    if data.get("tool_name") == "PowerShell":
        global POWERSHELL
        POWERSHELL = True
        # PowerShell's escape is the backtick (`--force is --force, a trailing ` continues the line) and its
        # backslash is a path separator, which the POSIX parsing below would eat: .\.env must stay .env.
        cmd = re.sub(r"`(.)", r"\1", re.sub(r"`\r?\n", "", cmd)).replace("\\", "/")
    cmd = strip_message_heredocs(cmd)   # a commit message is data, not commands (see _MSG_HEREDOC)
    cmd = re.sub(r"\\\r?\n", "", cmd)    # the shell joins a backslash-newline: `push \<newline>--force` is one word list
    # What `bash -c`, eval, `cmd /c` and `pwsh -Command` run is checked as its own lines, three levels deep.
    todo = [cmd]
    for _ in range(3):
        todo = [c for s in todo for c in inner_commands(s)]
        if not todo:
            break
        cmd += "\n" + "\n".join(todo)
    # The grant file is written by the prompt hook. A command that names it could forge a grant. This
    # raises the bar for an accident only: the agent's shell can write any file this hook can.
    # Antigravity's transcript is the same kind of source for a carried grant.
    if re.search(r"agent-kit-grant|\.the-agent-kit[/\\]+grants|transcript(?:_full)?\.jsonl|antigravity-cli[/\\]+brain|"
                 r"\.claude[/\\]+projects[/\\][^\s\"']*\.jsonl", cmd, re.I):
        emit(args.decision, GRANT_ASK)
    # Each tool reads its own record: Claude's prompt hook, Antigravity's lastUserInput, Codex's turn.
    if ANTIGRAVITY:
        grants = frozenset() if started_by_agent(("ANTIGRAVITY_CONVERSATION_ID",)) else antigravity_grants(data)
    elif CODEX:
        grants = codex_grants(data)
    elif args.decision == "ask" and not started_by_agent(CLAUDE_OWN):
        # A subagent shares its lead's session id. The user's word was given to the lead, so a worker's
        # push gets the card, never the grant.
        grants = frozenset() if data.get("agent_id") else load_grants(data.get("session_id") or "")
        # The standing grant. Read from this hook's own environment, which the session's commands cannot
        # change; a file in the repository would be a grant the agent could write for itself.
        if not data.get("agent_id") and os.environ.get("AGENT_KIT_SHIP") == "auto":
            grants = grants | {"push", "pr", "merge"}
    else:
        grants = frozenset()
        global HOLD
        HOLD = True

    # The pre-push overrides. Asked every time, never covered by a grant: a release push to a
    # release-only branch, or a forced push, is the owner's act, not something a chat request authorizes.
    # Matched with quotes and backslashes removed: A""GENT_KIT_RELEASE=1 is the same assignment to the shell.
    if re.search(r"(?:^|[\s;&|(])(?:export\s+)?AGENT_KIT_(?:RELEASE|ALLOW_FORCE|APPLY)\s*=",
                 re.sub(r"[\"'\\]", "", cmd)):
        emit(args.decision, OVERRIDE_ASK)
    tamper = env_tamper(cmd)   # PowerShell, .NET, setx, fish, wrappers; and removing an agent's marker
    if tamper == "override":
        emit(args.decision, OVERRIDE_ASK)
    if tamper == "marker":
        emit(args.decision, MARKER_ASK)

    # curl ... | sh / SH / bash / BASH, and PowerShell's iwr ... | iex. Only a download feeding the shell:
    # `grep "a|sh.exe"` and `printf y | sh install.sh` run nothing fetched.
    if re.search(r"\b(?:curl|wget|iwr|irm|invoke-webrequest|invoke-restmethod|downloadstring|net\.webclient)\b[^\n;]*"
                 r"\|\s*(?:(sudo\s+)?(ba|z)?sh|iex|invoke-expression)\b", cmd, re.IGNORECASE):
        emit(args.decision, "piping a download straight into a shell (curl | sh) runs unreviewed code.")

    # bar-raise (NOT a boundary): direct git-config writes can point hooks elsewhere; the sandbox is the real fix
    if re.search(r"(>>?|\btee\b)\s*\S*\.git[/\\]config\b", cmd) or re.search(r"\bGIT_CONFIG_(GLOBAL|SYSTEM)\b\s*=", cmd):
        emit("deny", GITCFG_DENY)

    try:
        whole = [s for s in (t.strip("(){}") for t in shlex.split(cmd)) if s]
    except ValueError:
        whole = re.findall(r"\S+", cmd)

    # best-effort hook-disable scan over CLI tokens (prose values excluded so a message can't false-trip)
    scan = drop_values(whole, PROSE_FLAGS)
    # `git config --get core.hooksPath` only reads it. Only that exact command passes, alone: one extra
    # operand or flag (`--comment --get core.hooksPath /x`) or a chained, quote-split write can set it.
    if not hookspath_read_only(cmd) and any(sets_hookspath(t) for t in scan):
        emit("deny", HOOKSPATH_DENY)
    if any(_NOVERIFY.match(t) for t in scan):
        emit("deny", NOVERIFY_DENY)

    # One Bash call gets ONE decision, so the MOST RESTRICTIVE segment must win: deny > ask > allow.
    # Without this ranking a chained command silently downgrades - `git push && git commit` with only
    # commit granted would end on `allow` and run the ungranted push promptless.
    global CWD, CMD, RELATIVE_OK
    CWD = data.get("cwd") if isinstance(data.get("cwd"), str) else ""
    CMD = cmd
    for part in split_ops(cmd):                      # `cd / && rm -rf usr` is not a delete inside the project
        try:
            raw = [s for s in (x.strip("(){}") for x in shlex.split(part)) if s]
        except ValueError:
            RELATIVE_OK = False                      # unreadable: it may change directory
            continue
        while raw and raw[0] in SHELL_KEYWORDS:
            raw = raw[1:]                            # `if true; then cd /; rm -rf x; fi`
        if any(a in ("-C", "--chdir", "--cd") or a.startswith(("--chdir=", "--cd=")) for a in raw):
            RELATIVE_OK = False                      # `env -C / rm -rf x`, `wsl --cd /`
        t = verb_tokens(raw)
        if t and base(t[0]).lower() in ("cd", "pushd", "popd", "chdir", "set-location", "sl", "push-location"):
            dest = [a for a in t[1:] if not a.startswith("-")]
            if not dest or not contained(dest[0].rstrip("/\\") + "/x"):   # the folder itself, or inside
                RELATIVE_OK = False
    rank = {"allow": 0, "ask": 1, "deny": 2}
    best = (args.decision, KILL_HOLD) if kill_pipe(cmd) else None
    if not POWERSHELL and piped_gate_then_ship(cmd):
        best = (args.decision, PIPE_GATE_HOLD)
    for part in split_ops(cmd):
        try:
            words = shlex.split(part)
        except ValueError:
            words = part.split()     # unbalanced quotes: read the words anyway, never skip the segment
        # An option keeps its braces: stripping `xargs -I{}` to `-I` made it take `git` as its value.
        toks = [s for s in (x.strip("()" if x.startswith("-") else "(){}") for x in words) if s]
        while toks and toks[0] in SHELL_KEYWORDS:       # `for i in 1; do rm -rf /; done`
            toks = toks[1:]
        res = classify(toks, args.decision, grants)
        if res:
            if res[0] == "deny":
                emit(*res)
            if best is None or rank[res[0]] > rank[best[0]]:
                best = res
    if best:
        emit(*best)
    # Approve only what the guard could read. Code it cannot see into (an encoded PowerShell command, a git
    # alias, inline interpreter code) falls through to Antigravity's own policy and its reviewer.
    if ANTIGRAVITY and not _OPAQUE.search(cmd):
        emit("allow", "the command guard found nothing here that needs you.")
    sys.exit(0)


_OPAQUE = re.compile(r"(?:^|\s)-e(?:nc(?:odedcommand)?|c)?\s+[A-Za-z0-9+/=]{16,}|\balias\.|"
                     r"\b(?:python[\d.]*|py|node|deno|bun|ruby|perl|php|pwsh|powershell)(?:\.exe)?\s+(?:-[\w.-]+\s+)*-[ceE]\b",
                     re.I)


try:
    main()
except SystemExit:
    raise
except Exception:
    # Fail closed on a host without onFailure: an unexpected crash asks (Codex, which cannot ask, denies).
    emit("deny" if "deny" in sys.argv else "ask", "the command guard could not read this command, so it stops it for you to check.")
