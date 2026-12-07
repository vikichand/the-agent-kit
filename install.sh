#!/bin/sh
# the-agent-kit installer.
#
#   ./install.sh              install or reinstall: copy the kit to ~/.the-agent-kit, add it to your Claude
#                             Code, Codex and Antigravity settings, git hooks and skills (asks first), then,
#                             inside a git repo, bring that project to this kit (full rules: AGENTS.md + a
#                             CLAUDE.md that imports it, path rules, skills, git hooks). Ends with check
#   ./install.sh --lean       the same, but the project gets a project-config stub that extends your global rules
#   ./install.sh --print      machine-wide, by hand: copy the kit and PRINT the snippets to merge yourself
#   ./install.sh update       pull the latest kit from GitHub, install it as above, then bring every project
#                             that holds the kit to it (listed in ~/.the-agent-kit/.projects; asked once)
#   ./install.sh uninstall    take out what the kit installed in this project and on this machine (asked
#                             first, verified after), then the kit's own folder
#   ./install.sh check        doctor: what is installed, and that the guard actually fires
#   ./install.sh tidy         list orphaned MCP trees; add --kill to terminate them
# Every install and update first removes what the old kit put in and this one no longer ships, from the
# install records (setup/machine.py, setup/project.py).
# `install.sh project` is the project half on its own (the test suite uses it).
# cli: install update uninstall check  (kits 0.6.0 to 0.9.0 look for this line in the installer their update
# downloads and, when it is missing, hand over with --setup, which is gone: keep the line as it is)
#
# Safe by design: never overwrites an existing CLAUDE.md or git hook, or an AGENTS.md's PROJECT-CONFIG
# block (the rules around it are the kit's). In your tool settings it
# changes only the kit's own entries, listed in an install record (setup/machine.py): what the old kit put
# in and the new one no longer ships comes out, what you changed stays. After you say yes, with a backup
# first, and verified after; --print prints them for a hand merge
# instead. Run check to confirm what is actually live.
set -eu

KIT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODE="${1:-}"
# Where update pulls from. Overridable so a fork (or the test suite) can point elsewhere.
KIT_REPO="${AGENT_KIT_REPO:-https://github.com/vikichand/the-agent-kit.git}"

# ---- how it looks ------------------------------------------------------------------------------------
# A person at a terminal gets a banner, numbered steps, colour and a spinner. Anything else (an agent, a
# pipe, the test suite) gets the plain text, byte for byte: agents read it and tests match it. So colour
# never changes a line's text, and whatever is only decoration goes to stderr.
# A terminal gets the compact view: each stage is one titled line with a count, and the lines behind it are
# held back unless they need the reader (a ! line, WARN, FAIL), the stage dies, or the reader asks for
# them at the question. It is a view: nothing the installer does, asks or writes depends on it.
# AGENT_KIT_UI=1 is that view without a terminal (no spinner then), =full is every line in colour, =0 is
# the plain text; NO_COLOR drops the colour.
UI=0; UI_SPIN=0; SPIN_PID=""; COMPACT=0; TW=""
SEC=0; SEC_BUF=""; SEC_SHOW=""; SEC_LAST=0; SEC_NOTES=0; ALL_BUF=""; SEC_ONCE=""; SEC_PROJ=""
s_add=0; s_upd=0; s_del=0; s_same=0; s_warn=0; s_ok=0; s_note=0; s_fail=0
NL='
'
C_0=""; C_B=""; C_D=""; C_G=""; C_Y=""; C_R=""; C_C=""; C_O=""
I_DOT="#"; I_TODO="."; I_OK="+"; I_NO="x"; I_GO=">"; I_RULE="-"; I_SEP="/"; I_FRAMES='| / - \'
case "${AGENT_KIT_UI:-}" in
  1) UI=1; COMPACT=1 ;;
  full) UI=1 ;;
  0) ;;
  *) # Never for an agent's shell, even when its tool gives it a terminal: an agent reads every line. The
     # markers are the ones the pre-push hook uses (Claude Code, Codex, Antigravity).
     if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ] \
        && [ -z "${CLAUDE_CODE_CHILD_SESSION:-}${CODEX_THREAD_ID:-}${ANTIGRAVITY_CONVERSATION_ID:-}" ]; then
       UI=1; COMPACT=1; if [ -t 2 ]; then UI_SPIN=1; fi
     fi ;;
esac
if [ "${AGENT_KIT_LIB:-0}" = 1 ]; then UI=0; UI_SPIN=0; COMPACT=0; fi   # a sourced function is a part, not a run
if [ "$UI" = 1 ]; then
  if [ -z "${NO_COLOR:-}" ]; then
    C_0=$(printf '\033[0m'); C_B=$(printf '\033[1m'); C_D=$(printf '\033[2m'); C_G=$(printf '\033[32m')
    C_Y=$(printf '\033[33m'); C_R=$(printf '\033[31m'); C_C=$(printf '\033[36m'); C_O=$(printf '\033[38;5;202m')
  fi
  # Dots and ticks only where the terminal is known to draw them; anywhere else they would be garbage.
  case "${LC_ALL:-} ${LC_CTYPE:-} ${LANG:-} ${WT_SESSION:+utf-8} ${TERM_PROGRAM:-}" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*|*mintty*|*vscode*|*Apple_Terminal*|*iTerm*)
      I_DOT=$(printf '\342\227\217'); I_TODO=$(printf '\342\227\213'); I_OK=$(printf '\342\234\223'); I_NO=$(printf '\342\234\227')
      I_GO=$(printf '\342\226\270'); I_RULE=$(printf '\342\224\200'); I_SEP=$(printf '\302\267')
      I_FRAMES=$(printf '\342\240\213 \342\240\231 \342\240\271 \342\240\270 \342\240\274 \342\240\264 \342\240\246 \342\240\247') ;;
  esac
fi

styled() {  # true where a line reaches the screen: never inside $(...), whose text is compared and matched
  [ "$UI" = 1 ] && { [ -t 1 ] || [ -n "${AGENT_KIT_UI:-}" ]; }
}

compact() { [ "$COMPACT" = 1 ] && styled; }

ui_exit() { spin_off; sec_flush; }   # every way out: no spinner left behind, nothing a stage held back lost
ui_traps() {
  trap 'ui_exit' EXIT
  trap 'ui_exit; exit 130' INT
  trap 'ui_exit; exit 143' TERM
}

spin_start() { [ "$SEC" = 1 ] || spin_on "$1"; }   # inside a stage its own spinner is already running
spin_stop()  { [ "$SEC" = 1 ] || spin_off; }

spin_on() {  # $1 = what is happening: a spinner for a wait that prints nothing, on a real terminal only
  [ "$UI_SPIN" = 1 ] || return 0
  spin_off
  ( i=0
    while :; do
      n=0; for f in $I_FRAMES; do [ "$n" = "$i" ] && break; n=$((n + 1)); done
      printf '\r  %s %s ' "${C_O}${f}${C_0}" "$1" >&2
      i=$((i + 1)); [ "$i" -lt 8 ] && [ "$i" -lt "$(set -- $I_FRAMES; echo $#)" ] || i=0
      sleep 0.1 2>/dev/null || sleep 1
    done ) &
  SPIN_PID=$!
  # A spinner left running writes over the next line, and on Windows keeps the downloaded installer open
  # so update cannot remove its temp folder.
  ui_traps
}

spin_off() {
  [ -n "$SPIN_PID" ] || return 0
  kill "$SPIN_PID" 2>/dev/null || true
  wait "$SPIN_PID" 2>/dev/null || true
  SPIN_PID=""
  printf '\r\033[K' >&2
}

sec_begin() {  # $1 = what is happening: open a stage. Until sec_end its lines are held back and counted
  compact || return 0
  SEC=1; SEC_BUF=""; SEC_SHOW=""; SEC_LAST=0
  s_add=0; s_upd=0; s_del=0; s_same=0; s_warn=0; s_ok=0; s_note=0; s_fail=0
  ui_traps
  spin_on "$1"
}

sec_take() {  # $1 = one or more lines said inside a stage: held back, counted, and kept to show if they need the reader
  while IFS= read -r pl || [ -n "$pl" ]; do
    pt=${pl#"${pl%%[! ]*}"}; sh=0
    case "$pt" in
      "+ "*)    s_add=$((s_add + 1)) ;;
      "~ "*)    s_upd=$((s_upd + 1)) ;;
      "- "*)    s_del=$((s_del + 1)) ;;
      "= "*)    s_same=$((s_same + 1))   # left alone: shown when it leaves the reader something to do or to know
                case "$pt" in *" left "*|*"by hand"*|*"saved your copy"*|*"your copy saved"*) sh=1 ;; esac ;;
      "! "*)    s_warn=$((s_warn + 1)); sh=1 ;;
      "OK:"*)   s_ok=$((s_ok + 1)) ;;
      "NOTE:"*) s_note=$((s_note + 1)); sh=$SEC_NOTES ;;
      "WARN:"*) s_warn=$((s_warn + 1)); sh=1 ;;
      "FAIL:"*) s_fail=$((s_fail + 1)); sh=1 ;;
      *)        case "$pl" in "    "*) sh=$SEC_LAST ;; esac ;;   # the rest of a line that is being shown
    esac
    case "$pt" in *"by hand"*|*"review with"*) sh=1 ;; esac   # whatever its sign, it asks the reader for something
    # Over several projects the same review line is said once, after them all (update_projects).
    if [ -n "$SEC_ONCE" ]; then
      case "$pt" in *"review with git diff AGENTS.md"*) sh=0; printf '%s\n' "$SEC_PROJ" >> "$SEC_ONCE" ;; esac
    fi
    SEC_LAST=$sh
    SEC_BUF="$SEC_BUF$pl$NL"
    if [ "$sh" = 1 ]; then SEC_SHOW="$SEC_SHOW  $pl$NL"; fi
  done <<EOF
$1
EOF
}

cnt() {  # $1 = how many, $2 = the word for one, $3 = for more: added to the stage's counts
  if [ "$1" -gt 0 ]; then
    if [ "$1" = 1 ]; then c="${c:+$c $I_SEP }$1 $2"; else c="${c:+$c $I_SEP }$1 $3"; fi
  fi
}

sec_end() {  # $1 = what was done, $2 = plan | done | check | none (which counts follow it): close a stage
  compact || return 0
  [ "$SEC" = 1 ] || return 0
  SEC=0; spin_off
  ALL_BUF="$ALL_BUF$SEC_BUF"
  c=""
  case "${2:-none}" in
    plan)  cnt $((s_add + s_upd + s_del)) change changes ;;
    done)  cnt "$s_add" added added; cnt "$s_upd" updated updated; cnt "$s_del" removed removed
           cnt "$s_same" unchanged unchanged ;;
    check) cnt "$s_ok" passed passed; cnt "$s_note" note notes; cnt "$s_warn" warning warnings
           cnt "$s_fail" failed failed
           if [ "$s_note" -gt 0 ] && [ "$SEC_NOTES" != 1 ]; then c="$c (install.sh check lists the notes)"; fi ;;
  esac
  if [ "$s_fail" -gt 0 ]; then ic="${C_R}${I_NO}${C_0}"
  elif [ "$s_warn" -gt 0 ]; then ic="${C_Y}!${C_0}"
  else ic="${C_G}${I_OK}${C_0}"; fi
  fit_w
  if [ -n "$c" ] && [ $((2 + 2 + ${#1} + 2 + ${#c})) -ge "$TW" ]; then   # a long title keeps its counts below it
    printf '  %s %s\n' "$ic" "$1"; printf '%s\n' "    ${C_D}$c${C_0}"
  else printf '  %s %s%s\n' "$ic" "$1" "${c:+  ${C_D}$c${C_0}}"; fi
  [ -z "$SEC_SHOW" ] || paint "${SEC_SHOW%"$NL"}"
}

sec_flush() {  # a stage that never closed (the run is dying): everything it held back, so nothing is lost
  [ "$SEC" = 1 ] || return 0
  SEC=0
  [ -z "$SEC_BUF" ] || paint "${SEC_BUF%"$NL"}"
}

details() {  # every line the stages have held back so far: what the question is about
  [ -z "$ALL_BUF" ] || paint "${ALL_BUF%"$NL"}"
}

out_say() {  # "$@" = a command that prints straight to stdout: through say in the compact view, so a stage holds it
  if compact; then
    os_rc=0; os_out=$("$@") || os_rc=$?
    [ -z "$os_out" ] || say "$os_out"
    return "$os_rc"
  fi
  "$@"
}

term_cols() {  # cols = the window's width, 0 when it cannot be known
  cols=${COLUMNS:-}
  [ -n "$cols" ] || cols=$( (stty size </dev/tty | cut -d' ' -f2) 2>/dev/null ) || cols=""
  case "$cols" in ''|*[!0-9]*) cols=0 ;; esac
  cols=${cols#"${cols%%[!0]*}"}   # no leading zero: the shell would count 089 as octal and stop on it
  case "$cols" in ''|?????*) cols=0 ;; esac
}

paint() {  # $1 = one or more lines: each in the colour of what it says, its text unchanged
  spin_stop
  pjs=0
  while IFS= read -r rl || [ -n "$rl" ]; do
    if [ "$COMPACT" != 1 ]; then paint_one "$rl"; continue; fi
    # A verdict written over two lines is fitted to the window as one, or its second line wraps a second time.
    if [ "$pjs" = 1 ]; then
      case "$rl" in
        "$pji      WARN:"*|"$pji      NOTE:"*|"$pji      FAIL:"*|"$pji      OK:"*) ;;   # a verdict of its own
        "$pji      "[!" "]*) pj="$pj ${rl#"$pji      "}"; continue ;;
      esac
      paint_fit "$pj"
    fi
    pj=$rl; pjs=1; pjt=${rl#"${rl%%[! ]*}"}; pji=${rl%"$pjt"}
    case "$pjt" in WARN:*|NOTE:*|FAIL:*|OK:*) ;; *) paint_fit "$pj"; pjs=0 ;; esac
  done <<EOF
$1
EOF
  [ "$pjs" != 1 ] || paint_fit "$pj"
}

fit_w() {  # TW = the window's width, at most 120: the kit's own long lines are written to fit that
  [ -z "$TW" ] || return 0
  term_cols; TW=$cols
  if [ "$TW" -lt 40 ] || [ "$TW" -gt 120 ]; then TW=120; fi
}

paint_fit() {  # $1 = one line in the compact view: one wider than the window is broken at spaces, the rest under its text
  fit_w
  [ "${#1}" -ge "$TW" ] || { paint_one "$1"; return 0; }
  wt=${1#"${1%%[! ]*}"}; wi=${1%"$wt"}
  case "$wt" in
    "NOTE:"*"): "*)   # the check's "(what it is): command to run": the command stays whole, so it can be copied
      wr=${wt#*"): "}; paint_fit "$wi${wt%%"): "*}):"; printf '%s\n' "$wi      $wr"; return 0 ;;
    "! "*) wc=$C_Y; wh="  " ;;
    "= "*) wc=$C_D; wh="  " ;;
    "FAIL:"*) wc="$C_R$C_B"; wh="      " ;;
    "WARN:"*|"NOTE:"*|"OK:"*) wc=""; wh="      " ;;
    *) wc=""; wh="  " ;;
  esac
  ww=$((TW - ${#wi} - ${#wh} - 1))
  [ "$ww" -ge 20 ] || { paint_one "$1"; return 0; }   # too deep an indent to wrap in: whole, never lost
  # Broken at spaces only: fold -s cuts a word longer than the width (a path, a URL) in two, and then it
  # can no longer be copied. Such a word gets a line of its own, wider than the window.
  wf=$(printf '%s\n' "$wt" | awk -v w="$ww" '{
    s = $0
    while (length(s) > w) {
      b = 0
      for (i = w + 1; i >= 1; i--) if (substr(s, i, 1) == " ") { b = i; break }
      if (b == 0) b = index(s, " ")
      if (b == 0) break
      p = substr(s, 1, b - 1); sub(/ +$/, "", p); print p
      s = substr(s, b + 1); sub(/^ +/, "", s)
    }
    print s
  }' 2>/dev/null) || wf=""
  [ -n "$wf" ] || { paint_one "$1"; return 0; }   # no awk here: the line whole
  wn=0
  printf '%s\n' "$wf" | while IFS= read -r wp; do
    if [ "$wn" = 0 ]; then paint_one "$wi${wp% }"; wn=1
    else printf '%s\n' "$wi$wh$wc${wp% }${wc:+$C_0}"; fi
  done
}

paint_one() {  # $1 = one line
  pl=$1
    pt=${pl#"${pl%%[! ]*}"}; pi=${pl%"$pt"}   # the line without its indent, and the indent
    case "$pt" in
      "+ "*)      printf '%s\n' "$pi${C_G}+${C_0}${pt#+}" ;;
      "~ "*)      printf '%s\n' "$pi${C_Y}~${C_0}${pt#\~}" ;;
      "- "*)      printf '%s\n' "$pi${C_R}-${C_0}${pt#-}" ;;
      "! "*)      printf '%s\n' "${C_Y}${pl}${C_0}" ;;
      "= "*)      printf '%s\n' "${C_D}${pl}${C_0}" ;;
      "OK:"*)     printf '%s\n' "$pi${C_G}OK:${C_0}${pt#OK:}" ;;
      "WARN:"*)   printf '%s\n' "$pi${C_Y}WARN:${C_0}${pt#WARN:}" ;;
      "FAIL:"*)   printf '%s\n' "${C_R}${C_B}${pl}${C_0}" ;;
      "NOTE:"*)   printf '%s\n' "$pi${C_C}NOTE:${C_0}${pt#NOTE:}" ;;
      *) case "$pl" in
           Verified:*|"Already set up"*) printf '%s\n' "${C_G}${pl}${C_0}" ;;
           [A-Z][A-Z]*)                  printf '%s\n' "${C_B}${pl}${C_0}" ;;
           *)                            printf '%s\n' "$pl" ;;
         esac ;;
    esac
}

say() {
  if compact && [ "$SEC" = 1 ]; then sec_take "$*"
  elif styled; then paint "$*"
  else printf '%s\n' "$*"; fi
}
note() {  # like say, for a line the reader must not miss: a stage shows it under its title
  if compact && [ "$SEC" = 1 ]; then SEC_BUF="$SEC_BUF$*$NL"; SEC_SHOW="$SEC_SHOW    $*$NL"; else say "$*"; fi
}
hr()  {
  if compact; then
    if [ "$SEC" = 1 ]; then SEC_BUF="$SEC_BUF------------------------------------------------------------$NL"; fi
    return 0
  fi
  if styled; then spin_stop; printf '%s\n' "${C_D}------------------------------------------------------------${C_0}"
  else printf '%s\n' "------------------------------------------------------------"; fi
}

step() {  # $1 = number, $2 = of, $3 = title: where the run is. Decoration, so stderr
  styled || return 0
  spin_stop
  sb=""; si=1
  while [ "$si" -le "$2" ]; do
    if [ "$si" -le "$1" ]; then sb="$sb${C_O}${I_DOT}${C_0}"; else sb="$sb${C_D}${I_TODO}${C_0}"; fi
    si=$((si + 1))
  done
  printf '\n%s\n' "${C_O}${I_GO}${C_0} ${C_B}Step $1 of $2${C_0}  $sb  ${C_B}$3${C_0}" >&2
}

closing() {  # $1 = ok | no, $2 = the last line of a run. Decoration, so stderr
  styled || return 0
  spin_stop
  if [ "$1" = ok ]; then printf '\n%s\n' "${C_G}${I_OK} $2${C_0}" >&2
  else printf '\n%s\n' "${C_R}${I_NO} $2${C_0}" >&2; fi
  if compact; then printf '%s\n' "  ${C_D}To see every line: AGENT_KIT_UI=full in front of the command.${C_0}" >&2; fi
  printf '\n' >&2
}

banner() {  # the README banner, once a run: update starts the installer a second time, and that one is quiet
  [ "$UI" = 1 ] && [ -z "${AGENT_KIT_BANNER:-}" ] || return 0
  AGENT_KIT_BANNER=1; export AGENT_KIT_BANNER
  term_cols
  {
    printf '\n'
    if [ "$cols" -ge 74 ]; then
      printf '  %s\n' "${C_B}RULES + GUARDRAILS ${C_O}${I_DOT}${C_0}${C_B} FOR CODING AGENTS${C_0}"
      rl=""; ri=0; while [ "$ri" -lt 69 ]; do rl="$rl$I_RULE"; ri=$((ri + 1)); done
      printf '  %s\n\n' "${C_D}${rl}${C_0}"
      printf '  %s\n\n' "${C_D}[ SENIOR ENGINEER ]${C_0} ${C_O}-> NOT EAGER INTERN${C_0}"
      # The letters as the banner draws them, a dot a cell; E marks the one orange letter.
      sed -e 's/\(E[E ]*\)/@\1%/' -e "s/[#E]/${I_DOT}/g" -e "s/@/${C_O}/" -e "s/%/${C_0}${C_B}/" \
          -e "s/^/  ${C_B}/" -e "s/\$/${C_0}/" <<'ART'
##### #   # #####    ###   ###  EEEEE #   # #####   #   #  ###  #####
  #   #   # #       #   # #   # E     ##  #   #     #  #    #     #
  #   #   # #       #   # #     E     # # #   #     # #     #     #
  #   ##### ####    ##### #  ## EEEE  #  ##   #     ##      #     #
  #   #   # #       #   # #   # E     #   #   #     # #     #     #
  #   #   # #       #   # #   # E     #   #   #     #  #    #     #
  #   #   # #####   #   #  ###  EEEEE #   #   #     #   #  ###    #
ART
      printf '\n  %s\n' "${C_O}${I_DOT}${C_0} ${C_D}READ FIRST${C_0}   ${C_O}${I_DOT}${C_0} ${C_D}TEST FIRST${C_0}   ${C_O}${I_DOT}${C_0} ${C_D}ROOT CAUSE${C_0}   ${C_O}${I_DOT}${C_0} ${C_D}MEASURED, NOT ASSERTED${C_0}"
      printf '  %s\n' "${C_D}CLAUDE CODE ${I_SEP} CODEX ${I_SEP} ANTIGRAVITY${C_0}"
    else
      printf '  %s\n' "${C_B}THE AG${C_O}E${C_0}${C_B}NT KIT${C_0}  ${C_D}RULES + GUARDRAILS FOR CODING AGENTS${C_0}"
    fi
    printf '\n'
  } >&2
}

detect_py() {  # print the first interpreter that ACTUALLY runs Python 3 (rejects the Windows Store stub); else empty
  # Probe order is by measured startup cost, because this runs on EVERY Bash call via the PreToolUse
  # hook and the cost is paid thousands of times a session. On Windows `python3` is usually the
  # WindowsApps alias and is the slowest of the three; the `py -3` launcher is markedly faster.
  # Measured on one Windows 11 box: py -3 = 140 ms/call, python3 = 237 ms/call.
  # On Linux `py` simply does not exist and the loop falls through to `python3` as before.
  # The probe reads the MAJOR VERSION rather than just "does it run", so a legacy `python` that is
  # Python 2 is rejected instead of being selected and then crashing the guard at runtime.
  for p in "python" "py -3" "python3"; do
    if [ "$(printf 'import sys;print(sys.version_info[0])' | $p - 2>/dev/null)" = "3" ]; then
      printf '%s' "$p"; return 0
    fi
  done
  printf ''
}

subst() {  # $1=kit share path  $2=python  $3=template -> stdout with __AGENT_KIT__/__PY__ filled
  awk -v kit="$1" -v py="$2" '
    BEGIN{ gsub(/[\\&]/,"\\\\&",kit); gsub(/[\\&]/,"\\\\&",py) }
    { gsub(/__AGENT_KIT__/,kit); gsub(/__PY__/,py); print }' "$3"
}

git_hooks_dir() {  # $1 = repo root -> absolute hooks dir (worktree/submodule safe) or empty
  d=$( (cd "$1" 2>/dev/null && git rev-parse --git-path hooks 2>/dev/null) ) || d=""
  [ -n "$d" ] || { printf ''; return; }
  case "$d" in /*|[A-Za-z]:*) : ;; *) d="$1/$d" ;; esac
  printf '%s' "$d"
}

hooks_in_repo() {  # $1 = hooks dir, $2 = repo root -> true when the hooks dir is inside this repo's folder
  # A repo sets its own core.hooksPath (and its .git can name another git dir), so a cloned or unpacked one
  # could name any folder: the kit writes and removes git hooks only inside the repo's own folder. pwd -P
  # resolves links, and `..` is refused because a missing folder before it cannot be resolved. A linked
  # worktree or a submodule keeps its hooks outside its folder, so there they are left for you to add.
  case "/$1/" in */../*) return 1 ;; esac
  d=$1; while [ ! -d "$d" ]; do d=$(dirname "$d"); done
  d=$(cd "$d" 2>/dev/null && pwd -P) && r=$(cd "$2" 2>/dev/null && pwd -P) || return 1
  case "$d/" in "$r"/*) return 0 ;; esac
  return 1
}

install_git_hooks() {  # $1 = repo root
  hd=$(git_hooks_dir "$1")
  [ -n "$hd" ] || { say "  ! not a git repo - skipped the git hooks."; return; }
  if same_dir "$hd" "$HOME/.the-agent-kit/git-hooks"; then
    say "  = git hooks: core.hooksPath is the kit's own folder, so the kit's hooks already run here."; return
  fi
  if ! hooks_in_repo "$hd" "$1"; then
    say "  ! git hooks: this repo's core.hooksPath points outside it ($hd) - left alone. Copy the kit's hooks there by hand if you want them."
    return
  fi
  mkdir -p "$hd"
  for h in commit-msg pre-commit pre-push; do
    if [ -e "$hd/$h" ]; then
      say "  = $h already exists in $hd - left untouched (Husky / commitlint / a scanner?). Merge by hand."
    else
      cp "$KIT/hooks/$h" "$hd/$h" && chmod +x "$hd/$h"
      say "  + installed git hook: $h"
    fi
  done
}


write_rules() {  # $1 = target AGENTS.md - the kit's rules with an EMPTY project block
  # Never `cp` AGENTS.md: this repo fills its OWN PROJECT-CONFIG block (branches, gates, careful
  # zones), and copying it verbatim would ship the kit's project config into every project that
  # installs it. The rules above the markers are the floor; what sits between them belongs to the
  # project. A later install already swaps the kit's block for the target's, so only a fresh install
  # needed fixing.
  awk '
    /PROJECT-CONFIG:START/ { skip = 1
      print "<!-- PROJECT-CONFIG:START -->"
      print "<!-- Not configured yet. Run the setup prompt (~/.the-agent-kit/docs/project-setup-prompt.md) to fill this in. -->"
      print "<!-- PROJECT-CONFIG:END -->" }
    !skip { print }
    /PROJECT-CONFIG:END/   { skip = 0 }
  ' "$KIT/AGENTS.md" > "$1"
}




# The adherence harness (test/adherence/run.sh) sources this file and builds the Codex and Antigravity
# arms of an eval with the next five functions, against the kit version under test, which may predate
# setup/project.py. A real install uses project.py; test/project_cases.py checks the two stay byte-identical.
codex_skill_desc() {  # $1 = rule basename without .md -> the Codex skill description, or "" if not ported.
  # Codex has no path-scoped rules. It loads a skill when the TASK matches its description, keeping
  # only name + description in context until then, which is the closest thing it has to a rule that
  # costs nothing until it applies. Four of the six depth files are domain-shaped and get an honest
  # trigger below. code-correctness (any source file) and tests (any test file) are path-shaped: the
  # only true description is "use when writing code", which fires always or never, so they are NOT
  # ported - Codex gets their one-line versions from AGENTS.md and nothing more. Routing lives here,
  # in the adapter; the rule text stays single-sourced in claude/rules/.
  case "$1" in
    web-security)     printf '%s' "Use when adding or changing auth, sessions, API routes, middleware, webhooks, payments, uploads, rate limits, CORS, CSRF, security headers, or edge config (nginx, Caddy, vercel.json, wrangler.toml, fly.toml) - the server-side security defaults a senior engineer applies without being asked." ;;
    data-layer)       printf '%s' "Use when writing or changing migrations, models, schema, SQL, or anything that reads or stores data - staged schema changes, N+1 queries and indexes, money and time column types, and keeping personal data out of logs." ;;
    frontend-quality) printf '%s' "Use when building or changing user-facing UI: components, pages, screens, forms - accessibility, internationalisation, loading states, and restraint in visual polish." ;;
    ci-cd)            printf '%s' "Use when editing CI or delivery config: GitHub workflows, Dockerfiles, GitLab CI, Jenkinsfiles, Azure pipelines - pinned actions, least-privilege tokens, untrusted checkouts, secrets in logs, and gates that fail closed." ;;
    *)                printf '' ;;
  esac
}

rule_to_skill() {  # $1 = rule file  $2 = skill name  $3 = description  -> SKILL.md on stdout
  # Swap the `paths:` frontmatter for skill frontmatter; the body is byte-identical to the rule's.
  printf -- '---\nname: %s\ndescription: %s\n---\n' "$2" "$3"
  awk 'NR==1 && $0!="---" {all=1} all {print; next} fm<2 && /^---$/ {fm++; next} fm>=2 {print}' "$1"
}

install_codex_skills() {  # $1 = repo root. Everything Codex can load lazily, in the dir it reads for that.
  # .agents/skills is discovered by Codex from the repo root down (no trust prompt, unlike
  # .codex/skills) and is NOT read by Claude Code, so nothing here double-loads on Claude.
  ssrc=""; [ -d "$KIT/claude/skills" ] && ssrc="$KIT/claude/skills"
  [ -z "$ssrc" ] && [ -d "$KIT/skills" ] && ssrc="$KIT/skills"
  rsrc=""; [ -d "$KIT/claude/rules" ] && rsrc="$KIT/claude/rules"
  [ -z "$rsrc" ] && [ -d "$KIT/rules" ] && rsrc="$KIT/rules"
  [ -n "$ssrc$rsrc" ] || return 0
  if [ -n "$ssrc" ]; then
    for sd in "$ssrc"/*/; do
      [ -d "$sd" ] || continue
      b=$(basename "$sd")
      if [ -e "$1/.agents/skills/$b/SKILL.md" ]; then
        say "  = .agents/skills/$b already exists - left untouched."
      else
        mkdir -p "$1/.agents/skills/$b"
        cp -r "$sd." "$1/.agents/skills/$b/"
        say "  + wrote .agents/skills/$b (Codex and Antigravity: loads when a task matches it)"
      fi
    done
  fi
  skipped=""
  if [ -n "$rsrc" ]; then
    for r in "$rsrc"/*.md; do
      [ -e "$r" ] || continue
      n=$(basename "$r" .md); d=$(codex_skill_desc "$n")
      if [ -z "$d" ]; then skipped="$skipped $n"; continue; fi
      if [ -e "$1/.agents/skills/$n/SKILL.md" ]; then
        say "  = .agents/skills/$n already exists - left untouched."
      else
        mkdir -p "$1/.agents/skills/$n"
        rule_to_skill "$r" "$n" "$d" > "$1/.agents/skills/$n/SKILL.md"
        say "  + wrote .agents/skills/$n (Codex and Antigravity: the $n rule, matched by task instead of by path)"
      fi
    done
  fi
  [ -n "$skipped" ] && say "  = not ported to Codex skills:$skipped - path-shaped (any source / test file), no honest task trigger; Codex has their one-line versions in AGENTS.md."
  return 0
}

rule_to_glob() {  # $1 = rule file -> Antigravity glob rule on stdout: `paths:` list -> one `globs:` string
  awk 'NR==1 && $0=="---" {fm=1; next}
       fm==1 && /^---$/ {printf "---\ntrigger: glob\nglobs: \"%s\"\n---\n", g; fm=2; next}
       fm==1 { if (match($0, /^ *- *"[^"]*"/)) { p=$0; sub(/^ *- *"/, "", p); sub(/".*$/, "", p); g = g (g=="" ? "" : ", ") p }; next }
       {print}' "$1"
}

install_antigravity() {  # $1 = repo root. Antigravity reads AGENTS.md and the .agents/skills Codex gets
  # (the three skills and four domain rules). What only it has: glob-triggered rules, for the two
  # path-shaped depth files Codex skips. The four domain rules stay skills only; writing them here too
  # would load them twice. The guard hook and its launcher come from setup/project.py alone.
  src=""
  [ -d "$KIT/claude/rules" ] && src="$KIT/claude/rules"
  [ -z "$src" ] && [ -d "$KIT/rules" ] && src="$KIT/rules"
  for n in code-correctness tests; do
    [ -n "$src" ] && [ -e "$src/$n.md" ] || continue
    if [ -e "$1/.agents/rules/$n.md" ] || [ -L "$1/.agents/rules/$n.md" ]; then say "  = .agents/rules/$n.md already exists - left untouched."
    else
      mkdir -p "$1/.agents/rules"; rule_to_glob "$src/$n.md" > "$1/.agents/rules/$n.md"
      say "  + wrote .agents/rules/$n.md (Antigravity: loads when a matching file is touched)"
    fi
  done
}

kit_time() {  # the commit time of the kit being installed: a project recorded by a newer kit is left alone
  # Only when $KIT is the top of its own repo: ~/.the-agent-kit inside a dotfiles repo is not the kit's history.
  t=""; [ -z "$(git -C "$KIT" rev-parse --show-prefix 2>/dev/null || printf x)" ] && t=$(git -C "$KIT" log -1 --format=%ct 2>/dev/null)
  [ -n "$t" ] || t=$(cat "$KIT/.kit-time" 2>/dev/null) || t=""
  printf '%s' "${t:-0}"
}

project() {  # $1 = install | uninstall | check, $2 = repo root, then flags -> setup/project.py
  pr_act=$1; pr_root=$2; shift 2
  py=$(detect_py)
  [ -n "$py" ] || { say "  ! no working Python 3 found - the kit's project install and its guard both need it."; exit 2; }
  $py "$(nat "$KIT/setup/project.py")" "$pr_act" --root "$(nat "$pr_root")" --kit "$(nat "$KIT")" \
    --kit-time "$(kit_time)" "$@"
}

project_apply() {  # $1 = repo root, then flags: the project install, its lines coloured when styled
  pa_root=$1; shift
  # Without Python, project() ends the whole run; captured, that exit would end only the capture. So the
  # styled path is taken only when it cannot happen.
  if styled && [ -n "$(detect_py)" ]; then
    spin_start "Bringing this project to the kit"
    pa_rc=0; pa_out=$(project install "$pa_root" "$@" --apply) || pa_rc=$?
    spin_stop
    [ -z "$pa_out" ] || say "$pa_out"
    return "$pa_rc"
  fi
  project install "$pa_root" "$@" --apply
}

install_project() {   # self-contained: full rules + git hooks. $1 = repo root (default: this repo, or here)
  root=${1:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
  say "Installing FULL rules + git hooks into: $root"
  # AGENTS.md holds the rules (the cross-tool standard: Codex, Cursor, Aider, Copilot...). Claude Code
  # reads AGENTS.md itself only while no CLAUDE.md or CLAUDE.local.md exists, so CLAUDE.md IMPORTS
  # AGENTS.md rather than duplicating it - one source of truth, no drift. Everything the kit writes here is in .agents/the-agent-kit.json (setup/project.py).
  prc=0; project_apply "$root" || prc=$?
  install_git_hooks "$root"
  [ "$prc" = 0 ]
}

install_extension() { # lean: project-config stub + git hooks. $1 = repo root (default: this repo, or here)
  root=${1:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
  say "Installing project EXTENSION into: $root"
  if [ ! -e "$HOME/.claude/CLAUDE.md" ] && [ ! -e "$HOME/.codex/AGENTS.md" ]; then
    say "  ! WARNING: no global rules found (~/.claude/CLAUDE.md or ~/.codex/AGENTS.md). This stub carries NO"
    say "    universal rules - add the global rules first, or use plain './install.sh' for a self-contained file."
  fi
  prc=0; project_apply "$root" --lean || prc=$?
  install_git_hooks "$root"
  [ "$prc" = 0 ]
}

same_dir() {  # $1 $2 -> true when both name the same folder (Windows: git says C:/x, sh says /c/x)
  a=$(cd "$1" 2>/dev/null && pwd -P) && b=$(cd "$2" 2>/dev/null && pwd -P) && [ "$(nat "$a")" = "$(nat "$b")" ]
}

is_kit_checkout() {  # $1 = a folder -> true when it is a checkout of the kit, told by its files
  # Not by $KIT alone: update runs the installer from a temp clone, so $KIT is not the checkout it is run in,
  # and installing there would put the released rules over the ones being worked on.
  [ -f "$1/install.sh" ] && [ -f "$1/hooks/kit-check.py" ]
}

project_root() {  # the repo the project half works on: the git repo this runs in, or empty
  # Never outside a git repo (run from your home folder, a plain install would write the rules there), and
  # never the home folder (a dotfiles repo), the share, or the kit's own checkout (the kit is not its own project).
  r=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
  is_kit_checkout "$r" && return 0
  for x in "$HOME" "$HOME/.the-agent-kit" "$KIT"; do
    same_dir "$r" "$x" && return 0
  done
  printf '%s' "$r"
}

merge_recommended() {  # $1 = the kit's list  $2 = the user's list (~/.the-agent-kit/recommended.json)  $3 = plan | apply (default)
  # plan only describes the change (exit 10 when there is one): install shows it and writes after consent.
  # Items are matched by id. New upstream items are added and changed ones replaced; an item the user
  # removed (it was offered before, so it is in `seeded`) or dismissed never comes back; entries without
  # an id are the user's own and are never touched. A list from before ids existed is matched by name,
  # and its missing originals count as deleted, which is what deleting an entry meant then.
  py=$(detect_py)
  [ -n "$py" ] || return 1
  $py - "$(nat "$1")" "$(nat "$2")" "${3:-apply}" <<'RECO'
import json, os, shutil, sys, tempfile, time
up_path, path, mode = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(up_path, encoding="utf-8-sig") as f:
        up = json.load(f)
    ups = [i for i in up["items"] if isinstance(i, dict) and i.get("id")]
except (OSError, ValueError, KeyError, TypeError):
    ups = []
if not ups:
    sys.exit(0)   # no usable list from the kit: nothing to merge, and nothing may be retired from a bad download
if os.path.islink(path):
    print("  ! recommended.json is a symlink - left untouched."); sys.exit(0)
fresh = not os.path.exists(path)
cur = {"items": []}
if not fresh:
    try:
        with open(path, encoding="utf-8-sig") as f:
            cur = json.load(f)
        if not isinstance(cur, dict) or not all(isinstance(cur.get(k, []), list) for k in ("items", "seeded", "dismissed")):
            raise ValueError
    except ValueError:
        print("  ! ~/.the-agent-kit/recommended.json is not valid JSON - left as it is, so the tool reminders use it unchanged. Fix or delete it.")
        sys.exit(0)
items = cur.get("items", [])
legacy = not fresh and "seeded" not in cur
seeded, dismissed = set(cur.get("seeded", [])), list(cur.get("dismissed", []))
added, updated, dropped = [], [], []
upstream_ids = {u["id"] for u in ups}
for n in range(len(items) - 1, -1, -1):   # a kit item that was offered and has since been retired goes
    i = items[n]
    if isinstance(i, dict) and i.get("id") in seeded and i["id"] not in upstream_ids:
        dropped.append(i.get("name", i["id"])); del items[n]
for u in ups:
    entry = {k: v for k, v in u.items() if k not in ("since", "replaces")}
    if u["id"] in dismissed:
        continue
    names = [u["name"]] + list(u.get("replaces", []))
    at = next((n for n, i in enumerate(items) if isinstance(i, dict) and (
        i.get("id") == u["id"] or (not i.get("id") and i.get("name") in names))), None)
    if at is not None:
        if items[at] != entry:
            items[at] = entry; updated.append(u["name"])
    elif u["id"] in seeded or (legacy and int(u.get("since", 1)) <= 1):
        dismissed.append(u["id"])   # offered before and gone from the list: the user removed it
    else:
        items.append(entry); added.append(u["name"])
new = {"_about": up.get("_about", cur.get("_about")), "items": items, "seeded": sorted(upstream_ids),
       "dismissed": list(dict.fromkeys(dismissed))}
new.update({k: v for k, v in cur.items() if k not in new})
if not fresh and json.dumps(new, sort_keys=True) == json.dumps(cur, sort_keys=True):
    sys.exit(0)
if mode == "plan" and not fresh:   # the list comes off the network on update: show it, write only after a yes
    bits = [("add", added), ("update", updated), ("retire", dropped)]
    print("  + recommended tools: " + ("; ".join("%s %s" % (k, ", ".join(v)) for k, v in bits if v)
          if any(v for _, v in bits) else "bring the list up to date") + " (items you removed or dismissed stay gone)")
    sys.exit(10)
if not fresh:
    bak, n ="%s.bak-agent-kit-%s" % (path, time.strftime("%Y%m%d-%H%M%S")), 1
    while os.path.exists(bak):   # two runs in one second must not overwrite the first backup
        n += 1; bak = "%s.bak-agent-kit-%s-%d" % (path, time.strftime("%Y%m%d-%H%M%S"), n)
    shutil.copy2(path, bak)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(path)), prefix=".recommended.", suffix=".tmp")
with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
    json.dump(new, f, indent=2, ensure_ascii=False); f.write("\n")
os.replace(tmp, path)   # a kill mid-write must never leave the user's list half written
RECO
}

refresh_globals() {  # $1 = share  $2 = plan | apply: the kit's rules between AGENT-KIT markers in the global files
  # plan lists each global rules file whose marked block differs from the share's AGENTS.global.md (exit 10
  # when there is one); apply backs each up, then replaces only what is between its markers. A file without
  # both markers, exactly once and in order, is a copy pasted by hand and is never rewritten.
  py=$(detect_py)
  [ -n "$py" ] || return 1
  $py - "$(nat "$1")" "$(nat "$HOME")" "$2" <<'GLOB'
import os, re, shutil, sys, tempfile, time
share, home, mode = sys.argv[1:4]
START, END = re.compile(r"<!-- AGENT-KIT:START (\S+) -->"), "<!-- AGENT-KIT:END -->"
try:
    with open(os.path.join(share, "AGENTS.global.md"), encoding="utf-8") as f:
        new = f.read()
except OSError:
    sys.exit(0)   # a share from before the markers: nothing to refresh from
m = START.match(new)
if not m or not new.rstrip("\n").endswith(END):
    sys.exit(0)
new_ver, new = m.group(1), new.rstrip("\n")
todo = False
for rel in (".claude/CLAUDE.md", ".codex/AGENTS.md", ".gemini/AGENTS.md"):
    path = os.path.join(home, *rel.split("/"))
    if not os.path.isfile(path):
        continue
    if os.path.islink(path):
        print("  ! ~/%s is a symlink: left as it is" % rel); continue
    with open(path, encoding="utf-8", newline="") as f:
        text = f.read()
    starts = list(START.finditer(text))
    if not starts:
        continue   # unmarked: a hand-pasted copy, never rewritten
    end = text.find(END, starts[0].end())
    if len(starts) > 1 or end < 0 or text.count(END) > 1:
        print("  ! ~/%s has the AGENT-KIT markers more than once, or out of order: left as it is" % rel); continue
    end += len(END)
    nl = "\r\n" if "\r\n" in text else "\n"
    block = new.replace("\n", nl)
    if text[starts[0].start():end] == block:
        continue
    if mode == "plan":
        print("  + ~/%s: replace the kit's rules between its AGENT-KIT markers (%s to %s); the rest of the file stays"
              % (rel, starts[0].group(1), new_ver))
        todo = True; continue
    bak, n = "%s.bak-agent-kit-%s" % (path, time.strftime("%Y%m%d-%H%M%S")), 1
    while os.path.exists(bak):   # two runs in one second must not overwrite the first backup
        n += 1; bak = "%s.bak-agent-kit-%s-%d" % (path, time.strftime("%Y%m%d-%H%M%S"), n)
    shutil.copy2(path, bak)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".agent-kit.", suffix=".tmp")
    with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
        f.write(text[:starts[0].start()] + block + text[end:])
    shutil.copymode(path, tmp)
    os.replace(tmp, path)   # a kill mid-write must never leave the rules file half written
    print("  = refreshed the kit's rules in ~/%s (backup: %s)" % (rel, os.path.basename(bak)))
sys.exit(10 if todo else 0)
GLOB
}

formatters() {  # $1 = repo root  $2 = plan | apply | check: keep the project's formatter off the kit's files
  # A formatter that rewrites .agents/ or .claude/ changes the files the project record fingerprints, so the
  # next install reads the kit's own files as your edits (and a project gate fails on them). plan lists the
  # exclusion each config lacks (exit 10 when one can be added for you); apply adds it after a backup; check
  # prints a WARN per config that lacks it. A config that is not plain JSON is never rewritten: plan and
  # check print the exclusion to add by hand.
  py=$(detect_py)
  [ -n "$py" ] || return 0
  $py - "$(nat "$1")" "$2" <<'FMT'
import glob, json, os, re, shutil, sys, time
root, mode = sys.argv[1], sys.argv[2]
DIRS = (".agents", ".claude")

def read(rel):
    try:
        with open(os.path.join(root, rel), encoding="utf-8-sig") as f:
            return f.read()
    except OSError:
        return None

def excluded(text, d, neg):   # a pattern naming the folder, as an exclusion
    return re.search(r'%s(\*\*/|/)?%s(/|/\*\*)?(["\s]|$)' % (neg, re.escape(d)), text, re.M) is not None

def dump(v, ind, lw, depth=0, lead=0):
    # The layout Biome and Prettier give JSON: objects open, a list of plain values on one line when it fits.
    pad, inner = ind * depth, ind * (depth + 1)
    if isinstance(v, dict) and v:
        items = ['%s%s: %s' % (inner, json.dumps(k, ensure_ascii=False),
                               dump(x, ind, lw, depth + 1, len(inner) + len(json.dumps(k, ensure_ascii=False)) + 2))
                 for k, x in v.items()]
        return "{\n" + ",\n".join(items) + "\n" + pad + "}"
    if isinstance(v, list) and v:
        flat = "[" + ", ".join(json.dumps(x, ensure_ascii=False) for x in v) + "]"
        if all(not isinstance(x, (dict, list)) for x in v) and lead + len(flat) + 1 <= lw:
            return flat
        return "[\n" + ",\n".join(inner + dump(x, ind, lw, depth + 1, len(inner)) for x in v) + "\n" + pad + "]"
    return json.dumps(v, ensure_ascii=False)

found = []   # (config, missing patterns, how to add them, edit function or None)
if read("biome.json") is not None:
    text = read("biome.json")
    miss = ['!**/%s' % d for d in DIRS if not excluded(text, d, "!{1,2}")]
    edit = None
    try:
        cfg = json.loads(text)
        files = cfg.get("files", {}) if isinstance(cfg, dict) else None
        inc = files.get("includes", ["**"]) if isinstance(files, dict) else None
        if isinstance(inc, list) and all(isinstance(i, str) for i in inc):
            def edit(cfg=cfg, inc=inc, miss=miss):
                cfg.setdefault("files", {})["includes"] = inc + miss
                return cfg, (cfg.get("formatter") or {}).get("lineWidth", 80)
    except ValueError:
        pass
    if miss:
        found.append(("biome.json", miss, "add %s to files.includes" % ", ".join('"%s"' % m for m in miss), edit))
if glob.glob(os.path.join(root, ".prettierrc*")):
    text = read(".prettierignore") or ""
    miss = ['%s/' % d for d in DIRS if not re.search(r'^(\*\*/|/)?%s/?(\*\*)?\s*$' % re.escape(d), text, re.M)]
    if miss:
        found.append((".prettierignore", miss, "add the lines %s" % ", ".join(miss), "lines"))
if read("dprint.json") is not None:
    text = read("dprint.json")
    miss = ['**/%s' % d for d in DIRS if not excluded(text, d, "")]
    edit = None
    try:
        cfg = json.loads(text)
        exc = cfg.get("excludes", []) if isinstance(cfg, dict) else None
        if isinstance(exc, list) and all(isinstance(i, str) for i in exc):
            def edit(cfg=cfg, exc=exc, miss=miss):
                cfg["excludes"] = exc + miss
                return cfg, cfg.get("lineWidth", 120)
    except ValueError:
        pass
    if miss:
        found.append(("dprint.json", miss, "add %s to excludes" % ", ".join('"%s"' % m for m in miss), edit))

todo = False
for rel, miss, how, edit in found:
    if mode == "check":
        print("  WARN: %s does not keep the formatter off the kit's files: %s" % (rel, how)); continue
    if edit is None:
        print("  ! %s is not JSON the kit can edit safely (comments?), so it is left as it is: %s yourself" % (rel, how)); continue
    if mode == "plan":
        print("  + %s: %s%s" % (rel, how, "" if edit == "lines" else " (the file is rewritten in the formatter's JSON layout; review with git diff)"))
        todo = True; continue
    path = os.path.join(root, rel)
    if os.path.islink(path):
        print("  ! %s is a symlink: left as it is" % rel); continue
    bak = ""
    if os.path.exists(path):
        bak = "%s.bak-agent-kit-%s" % (rel, time.strftime("%Y%m%d-%H%M%S"))
        shutil.copy2(path, os.path.join(root, bak))
    if edit == "lines":
        text = read(rel) or ""
        with open(path, "a", encoding="utf-8", newline="\n") as f:
            f.write(("" if not text or text.endswith("\n") else "\n") + "\n".join(miss) + "\n")
    else:
        raw = read(rel)
        m = re.search(r"^([ \t]+)\S", raw, re.M)
        cfg, lw = edit()
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(dump(cfg, m.group(1) if m else "\t", lw if isinstance(lw, int) else 80) + "\n")
    print("  = %s: %s%s" % (rel, how.replace("add", "added", 1), " (your copy saved as %s)" % bak if bak else ""))
sys.exit(10 if todo else 0)
FMT
}

formatter_offer() {  # $1 = repo root: after a project install, offer the formatter exclusion with the same yes
  frc=0; fplan=$(formatters "$1" plan 2>&1) || frc=$?
  [ -n "$fplan" ] || return 0
  hr
  say "FORMATTER: keep this project's formatter off the kit's files (.agents/ and .claude/), or the next"
  say "install reads the kit's reformatted files as your edits"
  say "$fplan"
  [ "$frc" = 10 ] || return 0
  if confirm; then
    formatters "$1" apply || say "  ! the formatter config could not be changed: add the exclusion above by hand"
  else
    say "  To add it by hand instead, the exclusion is listed above."
  fi
}

copy_share() {  # copy this kit into ~/.the-agent-kit, so the download it came from can be deleted
  share="$HOME/.the-agent-kit"
  # Every run is a clean reinstall: the kit is built whole in a staging folder, then swapped in for the
  # old copy, so a file the kit stopped shipping never lingers. Building first means a copy that fails
  # halfway leaves the old kit working, never a share with no guard or git hooks. The user's own state
  # stays: recommended.json (and its backups), and dot-files are never touched (version stamp, reminder
  # markers); the swap's own .incoming and .old-* folders are cleared on the next run if one is left.
  st="$share/.incoming"
  spin_start "Copying the kit to $share"
  rm -rf "$st"; mkdir -p "$st/hooks" "$st/git-hooks" "$st/docs" "$st/claude" "$st/codex" "$st/setup"
  # Copy the WHOLE kit, not just the hooks, so the clone you ran this from becomes disposable.
  # git-hooks/ is the core.hooksPath target (those three only); hooks/ is the full set, which is
  # what the relocated install.sh compares against in check and copies from per project.
  for h in command-guard.py kit-check.py compact-restore.py env-repair.py dispatch-check.py turn-end.py agent-kit-check.py agent-kit-progress.py progress.py mcp-orphans.py mcp-wrap.py tidy-procs.py tidy-scan.py commit-msg pre-commit pre-push; do
    case "$h" in mcp-*|tidy-*|agent-kit-*) [ -f "$KIT/hooks/$h" ] || continue ;; esac
    cp "$KIT/hooks/$h" "$st/hooks/$h"
  done
  for h in commit-msg pre-commit pre-push; do cp "$KIT/hooks/$h" "$st/git-hooks/$h"; done
  # The recommended-tools list is the user's once seeded. hooks/recommended.json beside it is the kit's
  # pristine copy, which install merges in by id (merge_recommended): a declined item stays declined.
  cp "$KIT/hooks/recommended.json" "$st/hooks/recommended.json" 2>/dev/null || true
  [ -f "$share/recommended.json" ] || out_say merge_recommended "$KIT/hooks/recommended.json" "$share/recommended.json" \
    || cp "$KIT/hooks/recommended.json" "$share/recommended.json" 2>/dev/null || true
  # AGENTS.md goes through write_rules, never cp: this repo's file carries its OWN project block, and
  # the share is what a project install and the "prefer the rules global" append both read. A cp here put
  # this repo's branch rules into every user's global rules (Q3, found 2026-09-26 before it shipped).
  write_rules "$st/AGENTS.md"
  # The copy people append to their global rules files, between markers, so the install can find and
  # refresh it later (refresh_globals). The version is the latest release in the changelog: the tag is the
  # version and there is no version file.
  kv=$(sed -n 's/^## \[\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)\].*/\1/p' "$KIT/CHANGELOG.md" 2>/dev/null | head -1)
  { printf '<!-- AGENT-KIT:START %s -->\n' "${kv:-unknown}"; cat "$st/AGENTS.md"; printf '<!-- AGENT-KIT:END -->\n'; } > "$st/AGENTS.global.md"
  cp "$KIT/CLAUDE.md" "$KIT/install.sh" "$st/"
  # The installer prints these as merge snippets, so the relocated copy must carry them too.
  cp "$KIT/claude/settings.json" "$st/claude/" 2>/dev/null || true
  cp "$KIT/codex/config.toml" "$KIT/codex/hooks.json" "$st/codex/" 2>/dev/null || true
  cp "$KIT/setup/machine.py" "$KIT/setup/project.py" "$st/setup/"   # no fallback: without them the kit cannot install or uninstall
  # Only docs git would publish: anything git ignores is the owner's private working notes (plans,
  # research, todo lists), never the kit's. A copy with no .git (a zip) has no ignored files to leak.
  for f in "$KIT/docs/"*.md; do
    [ -f "$f" ] || continue
    git -C "$KIT" check-ignore -q "$f" 2>/dev/null && continue
    cp "$f" "$st/docs/"
  done
  # Optional files a project copies in by hand (the pull-request description check), named in the README.
  [ -d "$KIT/docs/templates" ] && mkdir -p "$st/docs/templates" && cp "$KIT/docs/templates/"* "$st/docs/templates/"
  mkdir -p "$st/rules"
  cp "$KIT/claude/rules/"*.md "$st/rules/" 2>/dev/null || cp "$KIT/rules/"*.md "$st/rules/" 2>/dev/null || true
  # Replace the share's skills wholesale. `cp -r src dest` with dest already present copies INTO it,
  # which on the second update left a nested skills/skills/ and a stale top level: projects updated
  # from that copy silently missed every skill added after the first install (observed 2026-09-18).
  mkdir -p "$st/skills"
  if [ -d "$KIT/claude/skills" ]; then cp -r "$KIT/claude/skills/." "$st/skills/" 2>/dev/null || true
  elif [ -d "$KIT/skills" ]; then cp -r "$KIT/skills/." "$st/skills/" 2>/dev/null || true; fi
  # The optional performance profile ships in the share too, so the README's paths exist after update.
  for pd in claude/performance codex/performance; do
    [ -d "$KIT/$pd" ] && mkdir -p "$st/$pd" && cp -r "$KIT/$pd/." "$st/$pd/" 2>/dev/null
  done
  chmod +x "$st/hooks/"* "$st/git-hooks/"* "$st/install.sh"
  for p in "$share"/*; do   # the swap: whatever is not the user's own and not in the new kit goes
    n=${p##*/}
    case "$n" in recommended.json|recommended.json.bak-agent-kit-*) continue ;; esac
    [ -e "$st/$n" ] || rm -rf "$p" || say "  ! could not remove $p (a file in use?); re-run to retry"
  done
  # Then each item is replaced by renames, never by deleting first: the old copy is moved aside, the new
  # one moved in, and the old one deleted last. A rename either happens whole or not at all, so a locked
  # file on Windows or an interrupted run leaves the old copy or the new one in place, never a hooks/
  # half deleted (the guard runs with onFailure=block, and core.hooksPath points at git-hooks/).
  for p in "$st"/*; do
    n=${p##*/}
    case "$n" in recommended.json|recommended.json.bak-agent-kit-*) continue ;; esac   # never the user's own
    rm -rf "$share/.old-$n" 2>/dev/null || true
    if [ -e "$share/$n" ] || [ -L "$share/$n" ]; then
      mv "$share/$n" "$share/.old-$n" 2>/dev/null || { say "  ! could not replace $share/$n (a file in use?) - kept the old copy; re-run to retry"; continue; }
    fi
    if mv "$p" "$share/$n"; then rm -rf "$share/.old-$n" 2>/dev/null || true   # a leftover goes on the next run
    else
      [ -e "$share/.old-$n" ] && mv "$share/.old-$n" "$share/$n"
      say "  ! could not install the new $n - kept the old copy; re-run to retry"
    fi
  done
  rm -rf "$st" 2>/dev/null || true
  # Stamp the source commit so update can tell "already current" from "a month behind", and show
  # you what actually changed. Absent (or "unknown") when installed from a non-git copy - not fatal.
  ver=$( (cd "$KIT" && git rev-parse --short HEAD 2>/dev/null) || true )
  printf '%s\n' "${ver:-unknown}" > "$share/.kit-version"
  kit_time > "$share/.kit-time"   # read by a project install, to leave alone a project a newer kit recorded
  say "Copied the kit to $share (rules + hooks + installer + docs)"
  say "  -> $share is now self-contained: the clone you ran this from can be deleted."
}

install_global() {  # copy the kit, then PRINT the settings snippets for a hand merge (install applies them)
  share="$HOME/.the-agent-kit"
  # Running the installed copy's own --print would copy every file onto itself and die under
  # set -e ("are the same file"). Refreshing the share is update's job.
  if [ "$KIT" = "$share" ]; then
    say "This IS the installed copy - nothing to copy onto itself. To refresh it from GitHub:"
    say "    $share/install.sh update"
    return 0
  fi
  copy_share

  py=$(detect_py)
  if [ -z "$py" ]; then
    hr; say "  ! WARNING: no working python found - the tool-layer guard will not run. Install Python 3"
    say "    and re-run, or fix the interpreter in the snippet below. ('./install.sh check' verifies.)"; py="python3"
  fi

  hr
  say "GIT-LAYER HOOKS (every repo, via git core.hooksPath) - commit-msg + pre-commit + pre-push"
  existing=$(git config --global --get core.hooksPath 2>/dev/null || true)
  if [ -n "$existing" ]; then
    say "  core.hooksPath already set to: $existing"
    say "  -> copy $share/git-hooks/* into that dir (keep your own hooks alongside - never overwrite)."
  else
    say "  A global core.hooksPath makes git use ONLY that dir for EVERY repo, SHADOWING any repo's own"
    say "  .git/hooks (Husky, a secret scanner, ...). If you rely on those, prefer the per-project install."
    say "  To enable globally anyway:   git config --global core.hooksPath \"$share/git-hooks\""
    say "  Run that in a NORMAL terminal, not inside an agent session: this kit denies"
    say "  'git config core.hooksPath' so an agent cannot point git away from the hooks,"
    say "  and that denial applies to you too while you are in one."
  fi

  hr
  say "TOOL GUARD - Claude Code    merge into  ~/.claude/settings.json :"
  subst "$share" "$py" "$KIT/claude/settings.json"
  hr
  say "TOOL GUARD - Codex          merge into  ~/.codex/hooks.json  (+ see codex/config.toml) :"
  subst "$(nat "$share")" "$py" "$KIT/codex/hooks.json"   # Codex on Windows runs hooks in cmd.exe
  hr
  say "CODEX SANDBOX / APPROVAL    merge into  ~/.codex/config.toml :"
  cat "$KIT/codex/config.toml"

  hr
  say "THE KIT'S SKILLS - one real copy for all three tools (install.sh does this for you, after asking):"
  say "  copy each folder in $share/skills to ~/.agents/skills/<name>   (Codex reads it there)"
  say "  link ~/.claude/skills/<name> to that copy: ln -s on macOS and Linux; on Windows a junction, which needs no admin:"
  say "      cmd //c mklink /J <link> <target>      (remove it later with rmdir, never rm -rf)"
  say "  add {\"path\": \"~/.agents/skills\", \"include_only\": [<the skill names>]} to \"entries\" in ~/.gemini/config/skills.json (Antigravity)"

  hr
  say "ANTIGRAVITY SESSION-START CHECK - a SessionStart hook, run once when a conversation starts. Copy"
  say "  $share/hooks/agent-kit-check.py to ~/.gemini/config/, then add this under its own name to"
  say "  ~/.gemini/config/hooks.json (keep your other hooks; replace an older \"PreInvocation\" entry of the kit's):"
  say "    \"the-agent-kit-check\": {\"SessionStart\": [{\"type\": \"command\", \"command\": \"$py agent-kit-check.py --tool antigravity\", \"timeout\": 10}]}"
  say "  For progress updates, copy $share/hooks/agent-kit-progress.py there too and add:"
  say "    \"the-agent-kit-progress\": {\"PreInvocation\": [{\"type\": \"command\", \"command\": \"$py agent-kit-progress.py --tool antigravity --event invocation\", \"timeout\": 10}]}"

  hr
  # $share, never $KIT. Under update, $KIT is a temp clone this run deletes on its way out, so a
  # command printed with that path is already broken by the time anyone reads it. $share is where
  # the kit actually lives afterwards.
  say "The tool guard is NOT active until you merge the snippet(s) above - then verify:"
  say "    $share/install.sh check"
  say "Optional global rules (lets projects stay lean via --lean), review the merge first:"
  say "    cat \"$share/AGENTS.global.md\" >> ~/.claude/CLAUDE.md   ;   cat \"$share/AGENTS.global.md\" >> ~/.codex/AGENTS.md"
  say "    mkdir -p ~/.gemini && cat \"$share/AGENTS.global.md\" >> ~/.gemini/AGENTS.md"
  say "  (the AGENT-KIT markers around it let install.sh and update refresh that copy later, after asking)"
  say "Antigravity: the guard hook stays per project; run $share/install.sh inside each project."
}

nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }   # a path Python and git accept on every OS

machine() {  # $1 = install | uninstall | check, $2 = share, $3 = python, then flags -> setup/machine.py
  # Everything the kit puts outside its own folder goes through machine.py and its install record.
  m_act=$1; m_share=$2; m_py=$3; shift 3
  $m_py "$(nat "$m_share/setup/machine.py")" "$m_act" --home "$(nat "$HOME")" --share "$(nat "$m_share")" \
    --share-cmd "$(nat "$m_share")" --py "$m_py" "$@"
}

has_tty() { [ -t 0 ]; }   # someone to ask (its own function so the suite can stand in for a terminal)

confirm() {  # consent to write the user's settings: a terminal answer, or AGENT_KIT_APPLY=1
  # AGENT_KIT_APPLY is the only way without a terminal, and the kit's tool guard asks the user before any
  # agent command sets it: an agent cannot rewrite its own permissions without the human saying yes.
  [ "${AGENT_KIT_APPLY:-}" = 1 ] && return 0
  # update hands this same yes to the installer it downloads, so one update applies the new settings. That
  # adds nothing an attacker lacks: update already runs that installer. In a terminal, the question below.
  if has_tty; then
    while :; do
      if styled; then spin_stop; printf '%s' "${C_O}?${C_0} " >&2; printf '%s' "$C_B"; fi
      if compact && [ -n "$ALL_BUF" ]; then printf 'Apply these changes? [y/N, or d to list every one] '
      else printf 'Apply these changes? [y/N] '; fi
      if styled; then printf '%s' "$C_0"; fi
      read -r ans || ans=""
      case "$ans" in
        y|Y|yes|YES|Yes) return 0 ;;
        d|D) if compact && [ -n "$ALL_BUF" ]; then details; continue; fi ;;   # anywhere else d is just "not yes"
      esac
      break
    done
    say "  Nothing changed."
    return 1
  fi
  if compact; then details; fi   # nobody to ask: "the changes listed above" must be listed
  say "  Nothing changed: there is no terminal to ask you in. To apply the changes listed above, run"
  say "  $HOME/.the-agent-kit/install.sh in a terminal, or AGENT_KIT_APPLY=1 in front of it."
  return 1
}



setup_machine() {  # the machine half of install: everything a machine needs, applied with the user's consent, then verified
  share="$HOME/.the-agent-kit"
  if [ "$KIT" != "$share" ]; then sec_begin "Copying the kit"; copy_share; sec_end "Kit copied to $share"; fi
  py=$(detect_py)
  [ -n "$py" ] || { say "  ! no working Python 3 found - the kit's guard and this setup both need it. Install it and re-run."; exit 2; }
  sec_begin "Working out what to change on this machine"
  hr
  say "THE KIT ON THIS MACHINE - settings, git hooks, skills and Antigravity's check. What the old kit put in"
  say "and this one no longer ships comes out; what you changed yourself stays (machine.py, the install record)"
  spin_start "Working out what to change"
  mrc=0; plan=$(machine install "$share" "$py" 2>&1) || mrc=$?
  if [ -n "$plan" ]; then say "$plan"; else say "  already current"; fi
  hr
  # The kit's list may have just come off the network (update), and its text ends up in the agent's
  # context, so it is shown first and merged only after the same yes as the settings.
  say "RECOMMENDED TOOLS - the list the session-start check reminds from (~/.the-agent-kit/recommended.json)"
  rrc=0; rplan=$(merge_recommended "$KIT/hooks/recommended.json" "$share/recommended.json" plan 2>&1) || rrc=$?
  if [ -n "$rplan" ]; then say "$rplan"; else say "  already current"; fi
  hr
  # The kit's rules pasted into a global rules file between AGENT-KIT markers are refreshed with the same yes.
  grc=0; gplan=$(refresh_globals "$share" plan 2>&1) || grc=$?
  if [ -n "$gplan" ]; then say "GLOBAL RULES: the kit's rules in your global rules files (only between the AGENT-KIT markers)"; say "$gplan"; hr; fi
  say "Antigravity's command guard is still wired per project: run $share/install.sh inside each project."
  if [ "$mrc" != 10 ] && [ "$rrc" != 10 ] && [ "$grc" != 10 ]; then
    [ "$mrc" = 1 ] && { say "Fix the file named above (it could not be read safely), then run this again."; exit 1; }
    say "Already set up: your settings, git hooks and skills carry the kit."
    sec_end "Your settings, git hooks and skills already carry the kit"
    return 0
  fi
  sec_end "Changes to your settings, git hooks and skills" plan
  if compact && [ "${AGENT_KIT_APPLY:-}" = 1 ]; then details; fi   # agreed in advance: no question to answer d at
  confirm || { DECLINED=1; return 0; }   # install_all leaves the project alone after a no
  ASKED=1                                # update_projects was listed above this question: it does not ask again
  arc=0
  sec_begin "Applying the changes"
  if [ "$mrc" = 10 ]; then
    # Bound to the plan shown above: if anything changed since the yes, machine.py applies nothing.
    spin_start "Applying the changes"
    pf=$(mktemp) && printf '%s\n' "$plan" > "$pf"
    aout=$(AGENT_KIT_APPLY=1 machine install "$share" "$py" --apply --expect "$(nat "$pf")" 2>&1) || arc=$?
    rm -f "$pf"
    spin_stop
    al=$(printf '%s\n' "$aout" | grep -E '^  (!|Backups)') || al=""
    [ -z "$al" ] || say "$al"
  fi
  if [ "$rrc" = 10 ]; then
    out_say merge_recommended "$KIT/hooks/recommended.json" "$share/recommended.json" apply || say "  ! the recommended-tools list could not be updated"
  fi
  if [ "$grc" = 10 ]; then
    out_say refresh_globals "$share" apply || say "  ! the kit's rules in your global rules files could not be refreshed"
  fi
  # Done means verified: everything the record now lists is in place with the value the kit wrote (or
  # the user's own change), read back from the files, not assumed from the apply's exit code.
  spin_start "Checking that everything is in place"
  vrc=0; vout=$(machine check "$share" "$py" 2>&1) || vrc=$?
  spin_stop
  if [ "$vrc" != 0 ]; then
    say "  ! the install did not finish: these are still not as the kit installs them:"
    say "$vout"
    say "  Fix what is named above, then run $share/install.sh again."
    exit 1
  fi
  say "Verified: everything the kit installs on this machine is in place."
  note "Backups of changed files sit beside them as *.bak-agent-kit-<time>."
  say "Restart Claude Code and Codex: hooks load when a session starts."
  # Codex keeps a hash of each hook definition it was told to trust and skips any new or changed one.
  case "$plan" in *".codex/hooks.json"*)
    note "Codex runs a new or changed hook only once you trust it: in Codex, run /hooks and trust the kit's" ;
    note "  command-guard.py, kit-check.py and progress.py entries. Until then Codex skips them without a warning," ;
    note "  and refuses every push: the prompt hook is what records that you asked for one." ;;
  esac
  say "Then in each project:   $share/install.sh     (and run the setup prompt once)"
  if [ "$arc" = 0 ]; then sec_end "Applied, and checked that everything is in place"
  else s_warn=$((s_warn + 1)); sec_end "Applied in part: see the lines marked ! above"; fi
  [ "$arc" = 0 ] || exit 1
  return 0
}

update_kit() {  # refresh ~/.the-agent-kit from GitHub, so the clone stays disposable
  share="$HOME/.the-agent-kit"
  command -v git >/dev/null 2>&1 || { say "  ! git not found - cannot update. Install git, or re-clone by hand."; exit 2; }
  [ -n "${AGENT_KIT_REPO:-}" ] && say "  ! AGENT_KIT_REPO override active - updating from $KIT_REPO, NOT the official repo."
  old=$(cat "$share/.kit-version" 2>/dev/null || printf 'unknown')
  tmp=$(mktemp -d) || exit 2
  sec_begin "Getting the latest kit"
  say "Fetching the latest kit from $KIT_REPO"
  spin_start "Downloading"
  if ! git clone --quiet --depth 50 "$KIT_REPO" "$tmp/kit" 2>/dev/null; then
    rm -rf "$tmp"; say "  ! clone failed (offline, or the repo moved) - NOTHING was changed."; exit 2
  fi
  spin_stop
  # Never overwrite a working install from a surprise payload: prove the download is actually the kit
  # before it touches anything. A moved/renamed/hijacked repo fails here instead of half-installing.
  for f in install.sh AGENTS.md hooks/command-guard.py hooks/mcp-orphans.py hooks/mcp-wrap.py hooks/tidy-procs.py hooks/tidy-scan.py hooks/pre-commit; do
    case "$f" in hooks/mcp-*|hooks/tidy-*) [ -f "$tmp/kit/$f" ] || continue ;; esac
    [ -f "$tmp/kit/$f" ] || { rm -rf "$tmp"; say "  ! downloaded tree has no $f - that is not the kit. NOTHING was changed."; exit 2; }
  done
  new=$( (cd "$tmp/kit" && git rev-parse --short HEAD 2>/dev/null) || printf 'unknown' )
  if [ "$old" = "$new" ] && [ "$old" != "unknown" ]; then
    rm -rf "$tmp"; say "  = already at $new - nothing to update."
    sec_end "Already the latest kit ($new)"
    # A listed project can still be behind (on another branch that day, or listed since): the installed
    # kit brings those current. exec, because that installer may be this very file (see below).
    [ -s "$share/.projects" ] && [ -f "$share/install.sh" ] || return 0
    AGENT_KIT_UPDATE=1; export AGENT_KIT_UPDATE
    exec sh "$share/install.sh" install
  fi
  say "  $old -> $new"
  # Shallow clones may not reach `old`, so this is best-effort context, never a gate.
  if compact; then   # the same list, held by the stage so d can show it
    gl=$( (cd "$tmp/kit" && git log --oneline "$old..$new" 2>/dev/null | sed 's/^/    /') ) || gl=""
    [ -z "$gl" ] || say "$gl"
  else
    (cd "$tmp/kit" && git log --oneline "$old..$new" 2>/dev/null | sed 's/^/    /') || true
  fi
  hr
  sec_end "Downloaded the latest kit ($old to $new)"
  # Run the DOWNLOADED installer, not this one: a newer kit can ship files an older installer does
  # not know to copy. It is code from the network, which is why the identity check above runs first.
  #
  # exec, and nothing after it, is load-bearing. You are usually running $share/install.sh, which
  # the install is about to overwrite - and sh reads a script lazily by byte offset, so a shell that
  # kept going here would resume at a stale offset inside the NEW file and execute whatever fragment
  # of a line landed there ("sac: command not found", observed). exec replaces this process, so not
  # one more byte is read from the file being replaced. Keep the tail below inside the handoff.
  # AGENT_KIT_UPDATE tells the downloaded installer to go on to every listed project (update_projects).
  AGENT_KIT_UPDATE=1; export AGENT_KIT_UPDATE
  exec sh -c '
    # A handler, never trap "": an ignored signal is inherited, and the installer could not be interrupted.
    # It runs once the installer has ended, so the clone is not removed under it.
    trap '\''rm -rf "$2"; exit 130'\'' INT; trap '\''rm -rf "$2"; exit 143'\'' TERM
    sh "$1/install.sh" install; irc=$?   # your yes (a terminal, or AGENT_KIT_APPLY=1) carries over: one run, nothing left pending
    rm -rf "$2"   # a failed install too: the clone is never needed again
    [ "$irc" = 0 ] || exit "$irc"
    rm -f "$3/.update-check"   # cached before this update, it would call an older main "newer" until tomorrow
  ' _ "$tmp/kit" "$tmp" "$share"
}

register_project() {  # $1 = repo root: add it to the list update works through, once
  [ -d "$HOME/.the-agent-kit" ] || return 0
  rp=$(nat "$1")
  grep -Fxq -- "$rp" "$HOME/.the-agent-kit/.projects" 2>/dev/null || printf '%s\n' "$rp" >> "$HOME/.the-agent-kit/.projects"
}

holds_kit() {  # $1 = a line of the project list -> true when it names a project the kit is installed in
  # The list is a plain file that the session-start check also adds to, so a line is never trusted to be a
  # project: it must be an absolute path, the top of a git repo, holding the kit's own record. Never the
  # home folder or the share, and never the kit's checkout.
  case "$1" in
    /*) : ;;
    [A-Za-z]:[\\/]*) command -v cygpath >/dev/null 2>&1 || return 1 ;;   # a drive path only where there are drives
    *) return 1 ;;
  esac
  [ -f "$1/.agents/the-agent-kit.json" ] && [ ! -L "$1/.agents/the-agent-kit.json" ] || return 1
  is_kit_checkout "$1" && return 1
  ht=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) && same_dir "$ht" "$1" || return 1
  for x in "$HOME" "$HOME/.the-agent-kit" "$KIT"; do
    same_dir "$1" "$x" && return 1
  done
  return 0
}

list_projects() {  # $1 = the project this run does itself, or empty: name every other listed project
  # Shown before the one question of the run (setup_machine's, or update_projects' own), so the yes covers it.
  PLIST="$HOME/.the-agent-kit/.projects"; PKEEP=""; PTODO=""; PGONE=""; UREV=""
  [ -s "$PLIST" ] || return 0
  PKEEP=$(mktemp) && PTODO=$(mktemp) || { PKEEP=""; return 0; }
  while IFS= read -r lp || [ -n "$lp" ]; do
    lp=${lp%"$(printf '\r')"}
    case "$lp" in ""|*[[:cntrl:]]*) continue ;; esac   # never printed, never a path; gone at the rewrite
    if holds_kit "$lp"; then
      lp=$(nat "$lp")
      grep -Fxq -- "$lp" "$PKEEP" && continue
      printf '%s\n' "$lp" >> "$PKEEP"
      { [ -n "$1" ] && same_dir "$lp" "$1"; } || printf '%s\n' "$lp" >> "$PTODO"
    else
      PGONE="$PGONE
    $lp"
    fi
  done < "$PLIST"
  [ -s "$PTODO" ] || [ -n "$PGONE" ] || return 0
  if compact; then
    lpn=$(grep -c . "$PTODO") || true
    if [ "$lpn" = 1 ]; then say "1 other project that holds the kit will be brought to it, its own block kept:"
    elif [ "$lpn" -gt 1 ]; then say "$lpn other projects that hold the kit will be brought to it, each project's own block kept:"; fi
    [ "$lpn" = 0 ] || say "$(sed 's/^/      /' "$PTODO")"
    if [ -n "$PGONE" ]; then
      lpg=$(printf '%s\n' "$PGONE" | grep -c .)
      if [ "$lpg" = 1 ]; then lpw="1 listed project will be dropped"; else lpw="$lpg listed projects will be dropped"; fi
      say "$lpw from the list (moved, deleted, or the kit is no longer installed there):"
      say "$(printf '%s\n' "$PGONE" | sed '/^$/d; s/^ */      /')"
    fi
    return 0
  fi
  hr; say "YOUR OTHER PROJECTS THAT HOLD THE KIT ($PLIST)"
  [ ! -s "$PTODO" ] || { say "  To bring to this kit, each project block kept:"; sed 's/^/    /' "$PTODO"; }
  [ -z "$PGONE" ] || say "  To drop from the list (moved, deleted, or the kit is no longer installed there):$PGONE"
}

update_projects() {  # after the yes: the list loses its dead lines, then each listed project is installed
  uprc=0
  if [ -n "$PKEEP" ] && { [ -s "$PTODO" ] || [ -n "$PGONE" ]; } && { [ "${ASKED:-}" = 1 ] || confirm; }; then
    cat "$PKEEP" > "$PLIST"
    [ -z "$PGONE" ] || { hr; say "Dropped from the list:$PGONE"; }
    # No temp file: each project then says its own review line, as the plain view does.
    UREV=""; if compact; then UREV=$(mktemp 2>/dev/null) || UREV=""; fi
    while IFS= read -r lp; do
      pn=$((${pn:-0} + 1)); ptot=$(grep -c . "$PTODO")
      if ! compact; then
        if styled; then printf '\n%s\n' "${C_O}${I_GO}${C_0} ${C_B}Project $pn of $ptot${C_0}" >&2; fi
        hr; say "PROJECT $lp"
      fi
      # A subshell: the install functions set this run's own variables and can exit, and one project that
      # fails must not stop the rest.
      ( SEC_ONCE=$UREV; SEC_PROJ=$lp; sec_begin "Project $pn of $ptot: $lp"; irc=0
        if grep -q 'universal rules live in your global' "$lp/AGENTS.md" 2>/dev/null; then install_extension "$lp" || irc=$?
        else install_project "$lp" || irc=$?; fi
        sec_end "Project $pn of $ptot: $lp" done
        exit "$irc" ) </dev/null \
        || { uprc=1; say "  ! $lp was not brought current (named above): run install.sh inside it to see why"; }
    done < "$PTODO"
    if [ -s "$UREV" ]; then
      say "  The rules in AGENTS.md were replaced in $(grep -c . "$UREV") project(s) above (each PROJECT-CONFIG block kept, anything else edited outside it replaced): review each with git diff AGENTS.md"
      say "$(sed 's/^/      /' "$UREV")"
    fi
  fi
  [ -z "$PKEEP" ] || rm -f "$PKEEP" "$PTODO" ${UREV:+"$UREV"}
  [ "$uprc" = 0 ]
}

install_all() {  # install.sh [--lean]: the machine, then the project this runs in, then check
  root=$(project_root)
  PKEEP=""; [ "${AGENT_KIT_UPDATE:-}" != 1 ] || list_projects "$root"
  steps=3; [ -z "$PKEEP" ] || [ ! -s "$PTODO" ] || steps=4
  step 1 "$steps" "This machine"
  setup_machine
  prc=0
  step 2 "$steps" "This project"
  hr
  if [ -n "$root" ] && [ "${DECLINED:-}" = 1 ]; then
    say "Nothing changed in this project either: you did not say yes above. Run this again to install it."
  elif [ -n "$root" ]; then
    sec_begin "Bringing this project to the kit"
    say "THE KIT IN THIS PROJECT"
    if [ "${1:-}" = lean ]; then install_extension "$root" || prc=1; else install_project "$root" || prc=1; fi
    sec_end "$root" done
    [ "$prc" != 0 ] || register_project "$root"
    formatter_offer "$root"
  elif compact; then
    say "  No project here: this run sets up the machine only. To add the kit to a project, run $HOME/.the-agent-kit/install.sh inside it."
  else
    say "No project here (not inside a git repo, or it is your home folder or the kit itself): the machine only."
    say "To add the kit to a project, run $HOME/.the-agent-kit/install.sh inside it."
  fi
  # update goes on to every other listed project. Not after a no above: nothing was agreed to.
  if [ -n "$PKEEP" ] && [ "${DECLINED:-}" = 1 ]; then rm -f "$PKEEP" "$PTODO" ${UREV:+"$UREV"}
  elif [ -n "$PKEEP" ]; then [ "$steps" = 3 ] || step 3 4 "Your other projects"; update_projects || prc=1; fi
  # Done means checked: the same doctor as install.sh check, run where the project is.
  step "$steps" "$steps" "Check"
  drc=0; ( [ -z "$root" ] || cd "$root"; DOCTOR_QUIET=1; doctor ) || drc=$?
  if [ "$prc" != 0 ] || [ "$drc" != 0 ]; then closing no "Something needs you: see the lines marked ! or FAIL above."; exit 1; fi
  if [ "${DECLINED:-}" = 1 ]; then closing no "Nothing was changed. Run it again and answer y to install."
  else closing ok "The Agent Kit is in place and checked. Restart Claude Code and Codex to load it."; fi
}

uninstall_all() {  # install.sh uninstall: this project's kit files, the machine's entries, then the kit's folder
  share="$HOME/.the-agent-kit"
  py=$(detect_py)
  [ -n "$py" ] || { say "  ! no working Python 3 found - uninstalling needs it."; exit 2; }
  root=$(project_root)
  say "UNINSTALL - everything the kit installed here and on this machine comes out; what you changed yourself stays"
  prc=0; pplan=""; khooks=""; mrc=0; mplan=""; keep=""
  if [ -n "$root" ]; then
    pplan=$(project uninstall "$root" 2>&1) || prc=$?
    case "$prc" in 0|10) ;; *)
      # A project's record is the project's, so anyone who can commit can make it unreadable or "newer":
      # that stops the project half only, never the machine's.
      hr; say "THIS PROJECT ($root)"; say "$pplan"
      say "  ! this project's kit files could not be handled (named above), so they are left as they are."
      pplan=""; prc=0; root="" ;;
    esac
  fi
  if [ -n "$root" ]; then
    # Git hooks the kit copied into this clone: only an exact copy of the kit's, and only inside the repo
    # (a repo's own core.hooksPath could name any folder). Hooks the global core.hooksPath points at go
    # with the kit's folder.
    hd=$(git_hooks_dir "$root"); hnote=""
    if [ -n "$hd" ] && ! same_dir "$hd" "$share/git-hooks" && hooks_in_repo "$hd" "$root"; then
      for h in commit-msg pre-commit pre-push; do
        if [ -f "$hd/$h" ] && cmp -s "$KIT/hooks/$h" "$hd/$h"; then khooks="$khooks $h"
        elif [ -f "$hd/$h" ] && grep -q 'the-agent-kit' "$hd/$h" 2>/dev/null; then
          hnote="$hnote
  = left the git hook $hd/$h: it names the kit but is not this kit's copy (an older kit's, or edited); remove it by hand"
        fi
      done
    fi
    if [ -n "$pplan$khooks$hnote" ]; then
      hr; say "THIS PROJECT ($root)"
      [ -z "$pplan" ] || say "$pplan"
      for h in $khooks; do say "  - remove the git hook $h (an exact copy of the kit's)"; done
      [ -z "$hnote" ] || say "${hnote#?}"
    fi
  fi
  if [ -f "$share/setup/machine.py" ]; then
    mplan=$(machine uninstall "$share" "$py" 2>&1) || mrc=$?
    [ -z "$mplan" ] || { hr; say "THIS MACHINE"; say "$mplan"; }
    [ "$mrc" = 0 ] || [ "$mrc" = 10 ] || { say "Fix the file named above (it could not be read safely), then run this again."; exit 1; }
  elif [ -d "$share" ]; then
    keep="it has no setup/machine.py to take the kit out of your settings with: run $share/install.sh first, then this again"
  fi
  [ -d "$share" ] && [ -z "$keep" ] && { hr; say "  - remove $share: the kit itself, its install record and your recommended-tools list"; }
  if [ "$prc" != 10 ] && [ -z "$khooks" ] && [ "$mrc" != 10 ] && { [ ! -d "$share" ] || [ -n "$keep" ]; }; then
    [ -z "$keep" ] || say "Kept $share: $keep."
    say "  nothing of the kit's is installed here"; return 0
  fi
  hr
  confirm || return 0
  arc=0
  if [ "$prc" = 10 ]; then
    # Bound to the plan shown above, as the machine's is by --expect: a project that changed since is asked about again.
    now=$(project uninstall "$root" 2>&1) || true
    if [ "$now" != "$pplan" ]; then
      say "  ! this project changed since you said yes: nothing changed. Run it again to see the new plan."; exit 1
    fi
    aout=$(project uninstall "$root" --apply 2>&1) || arc=1
    printf '%s\n' "$aout" | grep -E '^  (!|=)' || true
  fi
  for h in $khooks; do rm -f "$hd/$h" || { arc=1; say "  ! could not remove $hd/$h"; }; done
  if [ "$mrc" = 10 ]; then
    pf=$(mktemp) && printf '%s\n' "$mplan" > "$pf"
    aout=$(AGENT_KIT_APPLY=1 machine uninstall "$share" "$py" --apply --expect "$(nat "$pf")" 2>&1) || arc=1
    rm -f "$pf"
    printf '%s\n' "$aout" | grep -E '^  (!|=|Backups)' || true
  fi
  # Done means checked, while machine.py is still here to check with: nothing of the kit's is left.
  left=""
  if [ -n "$root" ]; then
    vrc=0; vout=$(project uninstall "$root" 2>&1) || vrc=$?
    [ "$vrc" = 0 ] || left="$left$vout
"
    for h in $khooks; do [ -e "$hd/$h" ] && left="$left  $hd/$h
"; done
  fi
  if [ -f "$share/setup/machine.py" ]; then
    vrc=0; vout=$(machine uninstall "$share" "$py" 2>&1) || vrc=$?
    [ "$vrc" = 0 ] || left="$left$vout
"
  fi
  if [ -n "$left" ]; then
    say "  ! the uninstall did not finish; still in place:"; printf '%s' "$left"
    say "  Fix what is named above, then run this again."; exit 1
  fi
  say "Verified: nothing the kit installed is left here or on this machine, apart from anything named above as yours."
  [ "$arc" = 0 ] || exit 1
  if [ ! -d "$share" ] || [ -n "$keep" ]; then
    [ -z "$keep" ] || say "Kept $share: $keep."
    return 0
  fi
  # An entry you changed is kept, and may still run the kit's guard from the share: removing the share
  # under it would break that hook (Claude Code blocks every command when its guard cannot start). The
  # record says so, and so does any hook still naming a script in the share, whatever the record says.
  for f in "$HOME/.claude/settings.json" "$HOME/.codex/hooks.json" "$HOME/.gemini/config/hooks.json"; do
    grep -qiE 'the-agent-kit[\\/]+hooks' "$f" 2>/dev/null && keep="$keep ${f#"$HOME/"}"
  done
  if [ -f "$share/.install-record.json" ] || [ -n "$keep" ]; then
    say "Kept $share: hooks you changed still run the kit's scripts from it${keep:+ (in$keep)}. Remove them, then run this again."
    return 0
  fi
  # The share goes last, in an exec'd shell: this script may be $share/install.sh, and sh reads it by byte
  # offset as it goes, so nothing more may be read from it once the folder is being deleted (as in update_kit).
  exec sh -c '
    rm -rf "$1" 2>/dev/null
    if [ -e "$1" ]; then
      printf "%s\n" "  ! could not remove all of $1 (a file in use?): close Claude Code, Codex and Antigravity, then delete it."
      exit 1
    fi
    printf "%s\n" "Removed $1. The kit is uninstalled; your settings files keep backups beside them as *.bak-agent-kit-<time>."
  ' _ "$share"
}

guard_probe() {  # "$@" = the guard's flags, the call on stdin: the guard as it answers a person's session
  # An agent's marker (Codex or Antigravity running this check) would make the guard hold the probe as a
  # worker's call, and the check report a failure that is not there. The list is test/command_guard_cases.py's.
  ( unset CLAUDE_CODE_CHILD_SESSION CODEX_THREAD_ID ANTIGRAVITY_CONVERSATION_ID CLAUDECODE \
      CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_ENTRYPOINT AGENT_KIT_SHIP
    $py "$KIT/hooks/command-guard.py" "$@" 2>/dev/null )
}

doctor() {
  dfail=0
  [ -n "${DOCTOR_QUIET:-}" ] || SEC_NOTES=1   # asked for on its own, the check shows its notes too
  sec_begin "Checking the guard, the hooks and the rules"
  hr; say "the-agent-kit check (doctor)"
  # The compatibility tuple: a measurement or a bug report means nothing without the tool versions.
  for cli in claude codex agy; do
    v=$($cli --version 2>/dev/null | head -1)
    [ -n "$v" ] && say "  OK:   $cli = $v" || say "  NOTE: $cli not on PATH"
  done
  py=$(detect_py)
  if [ -z "$py" ]; then
    dfail=1; say "  FAIL: no working python (python3/python/py). On Windows 'python3' is often a no-op Store stub."
    say "        -> the command-guard cannot start, and it fails closed (onFailure: block): Claude Code refuses"
    say "           every Bash call until Python 3 is installed and this check passes."
  else
    say "  OK:   python = $py"
    d=$(printf '%s' '{"tool_input":{"command":"git push"}}'         | guard_probe --decision ask)
    case "$d" in *'"ask"'*'was not asked for'*)  say "  OK:   command-guard asks about an unrequested 'git push'" ;; *) dfail=1; say "  FAIL: command-guard did not ask about an unrequested 'git push'" ;; esac
    f=$(printf '%s' '{"tool_input":{"command":"git push --force"}}' | guard_probe --decision ask)
    case "$f" in *'"deny"'*) say "  OK:   force-push is denied" ;; *) dfail=1; say "  FAIL: force-push not denied" ;; esac
    n=$(printf '%s' '{"tool_input":{"command":"git commit -an -m x"}}' | guard_probe --decision ask)
    case "$n" in *'"deny"'*) say "  OK:   bundled --no-verify (git commit -an) is denied" ;; *) dfail=1; say "  FAIL: bundled --no-verify (-an) NOT denied" ;; esac
    h=$(printf '%s' '{"tool_input":{"command":"git -c core.hooksPath=/x commit -m y"}}' | guard_probe --decision ask)
    case "$h" in *'"deny"'*) say "  OK:   -c core.hooksPath override is denied" ;; *) dfail=1; say "  FAIL: -c core.hooksPath NOT denied" ;; esac
    e=$(printf '%s' '{"tool_input":{"command":"nice -n 5 git commit --no-verify -m x"}}' | guard_probe --decision ask)
    case "$e" in *'"deny"'*) say "  OK:   wrapper-composed --no-verify is denied" ;; *) dfail=1; say "  FAIL: wrapper-composed --no-verify NOT denied" ;; esac
    g=$(printf '%s' '{"tool_input":{"command":"printf x >> .git/config"}}' | guard_probe --decision deny)
    case "$g" in *'"deny"'*) say "  OK:   direct .git/config write is flagged" ;; *) dfail=1; say "  FAIL: direct .git/config write NOT flagged" ;; esac
    a=$(printf '%s' '{"toolCall":{"name":"run_command","args":{"CommandLine":"git push --force"}}}' | guard_probe --tool antigravity)
    case "$a" in *'"decision": "deny"'*) say "  OK:   command-guard answers Antigravity (force-push denied)" ;; *) dfail=1; say "  FAIL: command-guard gave Antigravity no decision for a force-push" ;; esac
  fi
  for h in commit-msg pre-commit pre-push; do
    if [ -x "$KIT/hooks/$h" ]; then say "  OK:   hooks/$h present + executable"; else say "  WARN: hooks/$h missing or not executable"; fi
  done
  # The session-start check is optional (it is wired only if you merged the SessionStart snippet), so
  # its absence is a NOTE, and opting out is reported as a choice rather than a fault.
  if [ ! -f "$KIT/hooks/kit-check.py" ]; then
    say "  NOTE: hooks/kit-check.py not in this kit copy - the session-start update check is unavailable"
  elif [ "${AGENT_KIT_NO_UPDATE_CHECK:-}" = 1 ]; then
    say "  NOTE: session-start update check is switched off (AGENT_KIT_NO_UPDATE_CHECK=1)"
  else
    say "  OK:   hooks/kit-check.py present (session-start update check; wired if you merged SessionStart)"
    # The recommended-tools gaps, optional ones included, which the session reminder never carries.
    # kit-check reads ~ through USERPROFILE on Windows, so hand it the same home this script uses.
    if compact; then   # the same command, its lines through say so the stage counts and holds them
      kd=""; [ -z "$py" ] || kd=$(HOME="$HOME" USERPROFILE="$(nat "$HOME")" $py "$KIT/hooks/kit-check.py" --doctor 2>/dev/null) || true
      [ -z "$kd" ] || say "$kd"
    else
      [ -n "$py" ] && HOME="$HOME" USERPROFILE="$(nat "$HOME")" $py "$KIT/hooks/kit-check.py" --doctor 2>/dev/null || true
    fi
  fi
  # Claude Code session folders whose set-up files a hook keeps appending to: past a point every command fails.
  if [ -n "$py" ] && [ -f "$KIT/hooks/env-repair.py" ]; then
    ed=$(HOME="$HOME" USERPROFILE="$(nat "$HOME")" $py "$KIT/hooks/env-repair.py" --doctor 2>/dev/null) || true
    [ -z "$ed" ] || say "$ed"
  fi
  for h in mcp-orphans.py mcp-wrap.py tidy-procs.py tidy-scan.py; do
    if [ -f "$KIT/hooks/$h" ]; then say "  OK:   hooks/$h present"; else say "  NOTE: hooks/$h unavailable in this kit copy"; fi
  done
  # The /tidy skill is copied into each project but its scripts live on the machine: a project installed
  # before they shipped, or cloned onto another machine, has the skill and nothing for it to run.
  if { [ -d .claude/skills/tidy ] || [ -d .agents/skills/tidy ]; } && [ ! -f "$HOME/.the-agent-kit/hooks/tidy-scan.py" ]; then
    say "  NOTE: /tidy is installed in this project but its scripts are missing; run install.sh"
  fi
  # The settings are where the tool guard and the session-start check are wired. Checking the scripts
  # alone reported all OK on a machine whose Codex had no guard at all (2026-09-29).
  share="$HOME/.the-agent-kit"
  if [ -n "$py" ] && [ -f "$share/setup/machine.py" ]; then
    src=0; m=$(machine check "$share" "$py" --brief 2>&1) || src=$?
    case "$src" in
      0) say "  OK:   $m" ;;
      10) say "  WARN: $m - run: $share/install.sh" ;;
      *) say "  WARN: $m" ;;
    esac
  elif [ -n "$py" ] && [ -d "$share" ]; then
    say "  WARN: $share predates the install record - run: $share/install.sh update"
  fi
  # The project's half, from its own record: a file the kit ships that is missing, changed or retired.
  if [ -n "$py" ] && [ -f .agents/the-agent-kit.json ] && [ -f "$KIT/setup/project.py" ]; then
    pc=0; project check "$(pwd)" >/dev/null 2>&1 || pc=$?
    case "$pc" in
      0) say "  OK:   the kit's files in this project: current (.agents/the-agent-kit.json)" ;;
      10) say "  WARN: the kit's files in this project are not this kit's - run: $share/install.sh here" ;;
      *) say "  WARN: the kit's files in this project could not be checked - run: $share/install.sh here, and read what it says" ;;
    esac
    out_say formatters "$(pwd)" check
  fi
  hd=$(git_hooks_dir "$(pwd)")
  if [ -z "$hd" ]; then
    say "  NOTE: not a git repo - no git-layer hooks to check here."
  else
    hp=$(git config core.hooksPath 2>/dev/null || true)
    if [ -n "$hp" ]; then
      say "  NOTE: core.hooksPath=$hp - git runs hooks from THERE, not .git/hooks (the kit's install, Husky, lefthook?)."
    fi
    # Existence is not enough: another tool's hook in that slot means OUR guard is not running.
    # Three distinguishable states, reported separately so you know how strong the evidence is:
    #   byte-identical to the kit's hook -> proven
    #   mentions the kit (Husky/lefthook shim that calls it) -> text match only, eyeball it
    #   neither -> our guard is not running
    for h in commit-msg pre-commit pre-push; do
      if [ ! -e "$hd/$h" ]; then
        say "  NOTE: $h not installed here - run ./install.sh in this repo."
      elif cmp -s "$KIT/hooks/$h" "$hd/$h" 2>/dev/null; then
        say "  OK:   $h live in $hd (kit hook, byte-identical)"
      elif grep -q 'the-agent-kit' "$hd/$h" 2>/dev/null; then
        say "  OK:   $h in $hd calls the kit (shim) - text match only; open it to confirm it still runs."
      else
        dfail=1; say "  FAIL: $hd/$h is NOT the kit's - that guard is INACTIVE. Merge the kit's $h into it."
      fi
    done
    # Suggest only: a .gitignore is the project's, and one added after the first commit untracks nothing.
    if grep -q 'the-ultimate-gitignore-ai:START' .gitignore 2>/dev/null; then
      say "  OK:   .gitignore carries the-ultimate-gitignore-ai"
    else
      say "  NOTE: no AI-aware .gitignore - agent overrides (*.local.*) and session files can be committed by"
      say "        accident. See https://github.com/vikichand/the-ultimate-gitignore-ai (kit README: Customise per project)."
    fi
  fi
  # Rules files. Both tools enforce a limit SILENTLY: Codex truncates AGENTS.md past
  # project_doc_max_bytes (32 KiB default, no warning); Claude Code loads CLAUDE.md in full but
  # adherence drops past ~200 lines. Block-level HTML comments are stripped before Claude's context,
  # so they cost nothing and are excluded from the line count below.
  if [ -e AGENTS.md ]; then
    ab=$(wc -c < AGENTS.md 2>/dev/null | tr -d ' ' || true)
    case "$ab" in ''|*[!0-9]*) ab=-1 ;; esac
    if [ "$ab" -lt 0 ]; then
      say "  WARN: AGENTS.md exists but could not be read to measure it (permissions? file lock?)."
    elif [ "$ab" -gt 32768 ]; then
      dfail=1; say "  FAIL: AGENTS.md is $ab bytes - Codex SILENTLY truncates past 32768 (project_doc_max_bytes)."
      say "        That cap applies to the COMBINED AGENTS.md chain read root-to-leaf, so nested files count too."
    elif [ "$ab" -gt 24000 ]; then
      say "  WARN: AGENTS.md is $ab bytes - Antigravity cuts each rules file at 24000 bytes."
    else
      say "  OK:   AGENTS.md $ab bytes (Codex truncates past 32768, Antigravity each file past 24000)"
    fi
    # Claude Code docs, Memory > Write effective instructions: "target under 200 lines per CLAUDE.md
    # file. Longer files consume more context and reduce adherence." Block-level HTML comments are
    # stripped before Claude's context, so they are excluded from this count.
    # Delete self-closed one-line comments FIRST, then true multi-line comment ranges. Order is
    # load-bearing: `<!-- PROJECT-CONFIG:START -->` holds both delimiters, so a bare `/<!--/,/-->/d`
    # opened a range there and closed it at `<!-- PROJECT-CONFIG:END -->`, silently excluding the
    # project's whole config from the budget it is supposed to be counted against. That under-reported
    # this repo by 7 lines and every filled install by the size of its block (found 2026-09-26).
    al=$(sed -e '/^[[:space:]]*<!--.*-->[[:space:]]*$/d' -e '/<!--/,/-->/d' AGENTS.md 2>/dev/null | grep -c . || true)
    case "$al" in ''|*[!0-9]*) al=-1 ;; esac
    if [ "$al" -lt 0 ]; then
      :
    elif [ "$al" -gt 200 ]; then
      say "  WARN: AGENTS.md is $al effective lines - Claude Code targets under 200; adherence drops past it."
    else
      say "  OK:   AGENTS.md $al effective lines (target: under 200; HTML comments excluded: Claude Code strips them, Codex and Antigravity read them)"
    fi
    # The single highest-value anti-hallucination content is this project's REAL commands. Shipping the
    # placeholder means the agent guesses how to build, test, and verify - so say so loudly.
    if grep -q 'PROJECT-CONFIG:START' AGENTS.md 2>/dev/null && grep -q 'fill this in' AGENTS.md 2>/dev/null; then
      say "  WARN: PROJECT-CONFIG is still the empty placeholder. Without it the agent GUESSES this project's"
      say "        build / test / lint commands. Fill it via ~/.the-agent-kit/docs/project-setup-prompt.md - biggest win."
    elif grep -q 'PROJECT-CONFIG:START' AGENTS.md 2>/dev/null && ! grep -q '^\*\*Branches:\*\*' AGENTS.md 2>/dev/null; then
      # A block filled before 2026-09-26 has no branch model, and an install keeps the block byte for
      # byte, so without this the gap is invisible: the agent guesses which branch takes work.
      say "  WARN: this project's block has no **Branches:** line, so the agent guesses which branch takes work"
      say "        and whether one is release-only. Re-run ~/.the-agent-kit/docs/project-setup-prompt.md to add it."
    fi
    # The depth tier. It is invisible by design - it loads only on matching paths - so if it silently
    # failed to install, nothing else would ever say so. The doctor is the only place that can.
    if [ -d .claude/rules ]; then
      rn=$(ls .claude/rules/*.md 2>/dev/null | wc -l | tr -d ' ')
      rbad=0
      for rf in .claude/rules/*.md; do
        [ -e "$rf" ] || continue
        grep -q '^paths:' "$rf" 2>/dev/null || rbad=$((rbad+1))
      done
      if [ "$rn" -eq 0 ]; then
        say "  WARN: .claude/rules exists but holds no rules - the depth tier is not installed here."
      elif [ "$rbad" -gt 0 ]; then
        say "  WARN: $rbad of $rn rules in .claude/rules lack 'paths:' frontmatter - those load on EVERY"
        say "        turn instead of only on matching files, which is the opposite of the intent."
      else
        say "  OK:   $rn path-scoped rules in .claude/rules (load only on matching paths, free otherwise)"
      fi
    else
      say "  NOTE: no .claude/rules here - the deep conditional rules are not installed. Run ./install.sh"
      say "        in this repo to add them (they cost nothing until a matching file is opened)."
    fi
    # Antigravity: the guard is a workspace hook, so it is per project, not machine-wide.
    hk="absent"
    if [ -n "$py" ] && [ -f .agents/hooks.json ]; then
      hk=$($py - .agents/hooks.json <<'HKCHK' 2>/dev/null
import json, sys
try:
    c = json.load(open(sys.argv[1], encoding="utf-8"))["the-agent-kit"]["PreToolUse"][0]["hooks"][0]["command"]
except Exception:
    print("absent"); sys.exit(0)
one = [p + " agent-kit-guard.py --tool antigravity" for p in ("py -3", "python3", "python")]   # setup/project.py AG_CMD
print("ok" if str(c) in one + [" || ".join(one)] else "other")
HKCHK
)
    fi
    # cmd /c looks in the hook's folder before PATH, and Python puts the launcher's folder first on sys.path,
    # so a file there named like an interpreter, or any other .py, runs instead of the guard.
    pl=$(ls -A .agents 2>/dev/null | grep -iE '^(pyw?|python[0-9.]*w?)(\.(com|exe|bat|cmd|vbs|vbe|js|jse|wsf|wsh|msc))?$|\.py$' \
      | grep -vx 'agent-kit-guard.py' | tr '\n' ' ')
    if [ -n "$pl" ]; then
      say "  WARN: .agents/ holds $pl- the Antigravity hook can run these instead of the guard. Remove them."
    elif [ "$hk" = ok ] && [ -f .agents/agent-kit-guard.py ] && [ ! -L .agents/agent-kit-guard.py ]; then
      say "  OK:   Antigravity guard wired (.agents/hooks.json + .agents/agent-kit-guard.py)"
      if [ ! -f "$HOME/.the-agent-kit/hooks/command-guard.py" ]; then
        say "  WARN: the launcher has no guard to call (~/.the-agent-kit/hooks/command-guard.py missing): commands pass UNCHECKED. Run install.sh."
      fi
    elif [ "$hk" = other ]; then
      say "  WARN: the Antigravity guard command in .agents/hooks.json is not the kit's - it is not wired, whatever else it runs."
    elif [ -d .agents ]; then
      say "  NOTE: Antigravity guard not wired in this project - run ./install.sh here."
    fi
    if [ -e CLAUDE.md ]; then
      if grep -q '@AGENTS.md' CLAUDE.md 2>/dev/null; then
        say "  OK:   CLAUDE.md imports AGENTS.md - one source of truth"
      else
        say "  WARN: CLAUDE.md does not import AGENTS.md - two copies of the rules will drift apart."
      fi
    else
      say "  WARN: no CLAUDE.md - Claude Code does NOT read AGENTS.md. Add a file containing '@AGENTS.md'."
    fi
  fi
  hr
  orphan_line=""
  if [ -n "$py" ]; then
    orphan_line=$($py "$KIT/hooks/mcp-orphans.py" --json 2>/dev/null | $py -c '
import json, sys
trees = json.load(sys.stdin)
if not isinstance(trees, list):
    sys.exit(1)
count = sum(len(t["pids"]) for t in trees)
mb = sum(t["mb"] for t in trees)
print("  WARN: %d orphaned MCP processes (%.1f MB) - run: install.sh tidy (add --kill after reading the list)" % (count, mb) if trees else "  OK:   no orphaned MCP processes")
' 2>/dev/null) || orphan_line=""
  fi
  say "${orphan_line:-  NOTE: orphan check unavailable}"
  # A doctor that prints FAIL and exits 0 is worse than no doctor: CI and scripts read the exit code,
  # and a green exit over red text is false confidence.
  sec_end "Checked the guard, the hooks and the rules" check
  if [ "$dfail" -ne 0 ]; then
    [ -n "${DOCTOR_QUIET:-}" ] || closing no "The check found a problem: see the lines marked FAIL above."
    exit 1
  fi
  [ -n "${DOCTOR_QUIET:-}" ] || closing ok "The check passed."
}

# Library mode: the adherence harness sources this file for install_codex_skills, so the Codex arm
# of the eval is built by the same code as a real install and the two cannot drift. Nothing below
# this line runs when sourced that way.
if [ "${AGENT_KIT_LIB:-0}" = 1 ]; then return 0 2>/dev/null || exit 0; fi

USAGE="Usage: ./install.sh [install [--lean | --print] | update | uninstall | check | tidy [--kill] [reaper options]]"
[ "$MODE" = install ] && MODE=${2:-install}
case "$MODE" in
  ""|install)                   banner; install_all ;;
  --lean)                       banner; install_all lean ;;
  --print)                      UI=0; UI_SPIN=0; install_global ;;   # its output is snippets to copy
  update)                       banner; update_kit ;;
  uninstall)                    banner; uninstall_all ;;
  check)                        banner; doctor ;;
  project)                      install_project || exit 1 ;;
  tidy)
    shift
    py=$(detect_py)
    [ -n "$py" ] || { say "Python 3 unavailable - cannot run orphan check"; exit 1; }
    exec $py "$KIT/hooks/mcp-orphans.py" "$@"
    ;;
  -h|--help)                    UI=0; say "$USAGE" ;;
  *) UI=0; say "Unknown mode: $MODE"; say "$USAGE"; exit 2 ;;
esac
