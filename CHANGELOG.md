# Changelog

Every user-visible change to the-agent-kit. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html): the major moves when an
update changes what an installed project must do, the minor when rules or tooling are added, the
patch for fixes. Below 1.0.0, a minor version may also change what an installed project must do.

Each entry says what you get, not how the code does it. `develop` carries the commits; each release is
one squash-merged pull request on `main`, tagged, with that version's section below as its message.
See [`docs/branches-and-releases.md`](docs/branches-and-releases.md).

## [Unreleased]

## [0.13.0] - 2026-12-23

### Added

- **A commit that adds unresolved merge conflict markers is blocked.** A review of real projects found
  files committed with `<<<<<<<` and `>>>>>>>` lines still in them. The git `pre-commit` hook now refuses a
  commit when one file's added lines hold both, and names the file. A lone `=======` never counts, markers
  inside a code fence in a doc pass, an old file you did not touch never blocks, and a test fixture that
  holds markers on purpose says `conflict-marker-exempt: <reason>`.

- **A turn no longer ends on a list of work the agent could still do (Claude Code).** Ending with "What's
  left" items it could do itself, or "Want me to continue?", was the most repeated complaint, and the rule
  against it did not hold. A new `Stop` hook sends the agent back once when its last message lists leftovers
  or offers to continue without saying they need you, telling it to do what a tool call can and to say what it
  needs from you for the rest. It never fires twice in a turn, for a subagent, or while background work runs.
  Run `install.sh` to wire it in; turn it off with `AGENT_KIT_NO_LEFTOVERS_CHECK=1`.

- **A subagent no longer runs on the lead's model by accident (Claude Code).** The rule to name a model on
  every dispatch was written down and still skipped most of the time. A new `PreToolUse` hook on the
  `Agent` tool refuses a dispatch that names no model when it would fall through to the lead's model, and
  tells the agent in one line to add a model and an effort. A fork, a definition that sets its own model
  and `CLAUDE_CODE_SUBAGENT_MODEL` pass. Run `install.sh` to wire it in; turn it off with
  `AGENT_KIT_NO_DISPATCH_CHECK=1`.

- **A long session no longer dies because a plugin keeps repeating its shell set-up (Claude Code).**
  Some hooks append the same `export` lines to `CLAUDE_ENV_FILE` on every session start, and once
  that set-up outgrows what the shell accepts, every command fails, even `echo ok`. A new
  `SessionStart` hook removes the repeated lines on every start, resume, `/clear` and compaction,
  keeping the last copy of each so no value changes, and tells the agent which variables were
  repeating. `install.sh check` warns about sessions whose set-up has grown. For a session that is
  already stuck, reopen it with `claude --resume`. Run `install.sh` to wire it in; turn it off with
  `AGENT_KIT_NO_ENV_REPAIR=1`.
- **An agent no longer stops your own apps or another session's server by name.** The command guard
  now asks before a kill by name or pattern (`taskkill /IM`, `Stop-Process -Name`,
  `Get-Process <name> | Stop-Process`, `pkill`, `killall`, `wmic process where name=... delete`), and
  tells the agent to stop the process id it started instead. A kill by process id runs as before.
- **A failed test run no longer gets committed through a pipe.** In `npm test | tail -5 && git commit`
  the pipe returns the exit code of `tail`, so the commit ran even when the tests failed. The command
  guard now asks before a commit or push that follows a piped gate (tests, lint, typecheck, build) on
  the same line, and tells the agent to run the gate on its own or add `set -o pipefail`. A gate with
  no pipe, a pipe that is no gate, and a line with `set -o pipefail` or a `${PIPESTATUS[0]}` test run
  as before.
- **"merge" and "release" now cover deleting the merged branch on the remote.** Before, the agent
  handed every merged branch back to you. `git push origin --delete <branch>` and
  `git push origin :<branch>` now run when your message asked to merge or release, and are still
  refused under a plain "push", for `main`, `master`, `develop` and `release/*` however spelled
  (`heads/main`), for a name shaped like a version tag (`v1.2.0`) or under `tags/`, for a remote
  given as a URL or path, for a branch name the guard cannot read, and beside a forced push.
- **The report skill now checks the render against its source.** A renderer dropped 11 of 27 items from
  one report without an error. The `generating-reports` skill now says to count the tables, list items
  and cards in the page against the markdown, and to open the page.

### Fixed

- **"*release it", "-- release" and "(tag it" now count as asking for a release.** Leading punctuation
  before a bare release word defeated the match, so the push and merge asked again.

## [0.12.0] - 2026-12-04

### Added

- **Your own words come back after a compaction (Claude Code).** Right after Claude Code compacts a
  session, a new `SessionStart` hook prints the messages you typed in it, word for word and oldest
  first, so instructions the summary thinned out are back in context. A header tells the agent the
  later of two messages wins and that none of them is a new request or a new approval to push, open
  a pull request, merge or release. Long messages are cut and, in a long session, messages from the
  middle are left out, so the output stays under Claude Code's 10,000 character cap for a hook. Run
  `install.sh` to wire it in; turn it off with `AGENT_KIT_NO_RESTORE=1`.
- **The guard holds Azure DevOps and GitLab pull requests like GitHub's.** An agent could open or
  complete a pull request with `az` or `glab` without being asked. Now `az repos pr create` and
  `glab mr create` need you to have asked for a pull request that turn, and `glab mr merge`,
  `az repos pr update --status completed` and anything that turns on Azure's auto-complete need you
  to have asked for a merge. "Run glab mr create" in your message counts as asking, as
  "run gh pr create" does.
- The guard finds the pull request command wherever it sits among the flags, so
  `gh pr -R owner/repo create` is held too (it was not), and so is `gh pr new`. The price: a flag
  value that is itself one of those words, as in `glab mr list --label merge`, is held as well. In
  your own Claude Code session that is one question; Codex, Antigravity and worker sessions are
  refused until you ask for the pull request or merge.
- The guard also holds a pull request opened or merged through a tool's API command: `gh api`,
  `glab api`, `az rest` and `az devops invoke`. The check reads the command as typed and is best
  effort: an endpoint, a method or a GraphQL query that comes from a file or a shell variable is
  held because the guard cannot see it, while `pulls/$PR/comments` and other routes that cannot
  open or merge are left alone. A raw HTTP client such as `curl` is not covered.
- A project whose `.gitignore` is a link, a folder or unreadable is told to add the line by hand.
- **A project install ignores `.claude/worktrees/`.** Claude Code creates its worktrees in that
  folder, and unignored they show up as untracked files. When nothing ignores it yet, `install` adds
  the line to the project's `.gitignore` under a comment that names the kit. `uninstall` takes the
  two lines out again. An ignore line you wrote yourself is left alone, and a `.gitignore` that is a
  link is never written through. `update` does this in every listed project, so expect a one-line
  `.gitignore` change in each to commit. To opt out, delete the two lines: the project's record
  remembers they were added once, and later installs leave the file alone. One limit: a kit older
  than this release that rewrites the project's record forgets the opt-out, so the lines come back
  once.

### Fixed

- **`check` no longer fails because an agent ran it.** When Codex or Antigravity ran
  `install.sh check` (or an install, which ends with the check), the guard's self-test picked up
  their session marker and reported "command-guard did not ask about an unrequested 'git push'",
  exit 1. The self-test now always tests the guard as a person's session.
- `update` removes its temporary clone when the install it hands over to fails or is interrupted.
  It used to leave the clone behind.
- **A statement no longer counts as a request.** "I will create the pull request myself", "the docs
  say to open a pull request" and "I ran gh pr create and it failed" used to let a push or pull
  request through. They grant nothing now. Each rule stops at the end of its clause, so "it says all
  checks passed, merge it" is still a request. A list of actions is one clause ("I'll commit, push
  and open the PR myself"), and after "the docs say to" the whole sentence is a report, so "it says
  to push with tags, so push it" costs one question.

### Changed

- **A terminal now shows one line a stage.** `install`, `update` and `check` used to print every line
  (about 150 for a first install). Each stage is now a spinner and a title while it works, then what
  was done and a count: "31 changes", "40 added", "30 passed, 2 notes, 1 warning". The installer does,
  asks and writes exactly what it did.
- What needs you is still on the screen: every `!`, `WARN` and `FAIL` line, anything the installer
  left for you to do by hand or kept because you changed it, where the backups are, and the Codex note
  about trusting a changed hook. A stage that fails prints everything it was holding.
- The question takes a third answer: `d` lists every change and asks again. Only `y` is a yes. When
  there is nobody to ask, or the yes was given in advance with `AGENT_KIT_APPLY=1`, the changes to
  your settings are listed, as before.
- `AGENT_KIT_UI=full` gives a terminal every line in colour, which is what 0.11.0 showed.
  `AGENT_KIT_UI=1` now means the short view without a terminal. The short view changes nothing for
  agents, pipes and scripts: without a terminal they still get every line as plain text. An agent
  whose tool gives its shell a terminal (Claude Code, Codex, Antigravity) gets the plain text too.
- In that view a line wider than the window, or than 120 characters, wraps at a space and continues
  under its text. A command that a `NOTE` from the check suggests goes on a line of its own,
  unbroken, so it can be copied. Plain text and `AGENT_KIT_UI=full` are never wrapped.
- A word is never split by that wrapping: one longer than the window, such as a long path, gets a
  line to itself. When a stage's title and counts do not fit on one line, the counts go below it.
- In that view `update` names your other projects in one plain sentence, says so in one line when
  there is no project where you ran it, and tells you once, after the last project, to review the
  replaced rules with `git diff AGENTS.md`.
- `uninstall` still lists every item it will remove.
- **`orchestrating-work`** tells a worker not to call the advisor unless its brief asks, and says
  Explore runs on the lead's model unless the dispatch names a smaller one.

## [0.11.0] - 2026-11-29

### Added

- **The installer looks like something is happening.** In a terminal, `install`, `update`, `uninstall`
  and `check` open with the kit's banner, number their steps, colour each line by what it says (added,
  updated, removed, left alone, `OK`, `WARN`, `FAIL`), spin beside the waits that print nothing, and
  end on one line that says whether you are done.
- Nothing changes for an agent, a pipe or a script: without a terminal the output is the same plain
  text as before, byte for byte. The colour never changes a line's words, and the banner, step headers
  and spinner go to stderr.
- `NO_COLOR=1` drops the colour, `AGENT_KIT_UI=0` turns the styling off in a terminal, and
  `AGENT_KIT_UI=1` turns it on without one. `--help`, `--print` and `tidy` are never styled.

## [0.10.1] - 2026-11-29

### Fixed

- `install.sh update` run from inside a checkout of the kit no longer treats that checkout as a project.
  Before, it could put the released rules over rules being worked on there. A plain `install.sh` run
  from the checkout was already safe.

## [0.10.0] - 2026-11-29

### Removed

- **The old command names are gone.** `--setup`, `--global`, `--extension`, `--update`,
  `--update-rules`, `--undo`, `--check`, `--project` and `--tidy`, with their bare forms (`setup`,
  `global`, `extension`, `update-rules`, `undo`, `doctor`, `lean`), now stop with the usage line and
  exit code 2. What to run in their place:

  | Old | New |
  |---|---|
  | `--setup` | `install.sh` |
  | `--global` | `install.sh --print` |
  | `--extension` | `install.sh --lean` |
  | `--update` | `install.sh update` |
  | `--update-rules`, `--project` | `install.sh`, inside the project |
  | `--undo` | `install.sh uninstall` |
  | `--check`, `doctor` | `install.sh check` |
  | `--tidy` | `install.sh tidy` |

  The installer now has five commands (`install`, `update`, `uninstall`, `check`, `tidy`) and three
  flags (`install --lean`, `install --print`, `tidy --kill`), plus `--help`.
- Updating to this release from an installed kit: on 0.6.0 to 0.9.0 run `install.sh update`. The old
  `--update` stops at the usage line and changes nothing. A kit older than 0.6.0 has only `--update`,
  so download `install.sh` again and run it, as in the README's Quick Start.

### Added

- **One `update` for every project.** `install.sh update` brings the machine current and then every
  project that holds the kit, each in the way it was installed (full rules or the `--lean` stub) and
  with its own block kept. It names the projects before the one question of the run, so one yes covers
  them all, and without a yes it changes none of them. Run it from anywhere.
- The projects are listed in `~/.the-agent-kit/.projects`. `install.sh` adds the project it runs in,
  and the session-start check adds the project a session starts in when it holds the kit, so your
  existing projects list themselves as you open them. A project that moved, was deleted or no longer
  holds the kit is dropped from the list and named.
- `update` with the kit already current still brings a listed project that fell behind up to it.

### Changed

- Coming from 0.6.0 to 0.9.0, the first `update` is run by the old installer, which does the machine
  and the project you run it in. The list starts with that project; each other project joins it the
  next time a session starts there or `install.sh` runs there, and `update` covers it from then on.
- When one listed project cannot be updated, `update` names it, carries on with the rest and exits 1.

## [0.9.0] - 2026-11-28

### Added

- A standing grant for Claude Code, off by default: start it with `AGENT_KIT_SHIP=auto` set and a push,
  pull request or merge runs without your word or the approval card. It does not reach a subagent or a
  session another agent started, and force-push, `--no-verify` and deleting a remote branch or tag stay
  refused.

### Changed

- **One word ships the whole step, and Claude Code asks where it used to refuse.** Before, a push,
  pull request or merge your message had not named was refused and handed back for you to type. Now:
  - Four words, each including the steps before it: "push", "raise the PRs", "merge", and "release"
    (also "ship it", "tag it", "publish"). The rules tell the agent to do everything the word covers.
  - Anything you did not ask for shows Claude Code's approval card: one key, no retyping. Codex and
    Antigravity cannot ask, so they still refuse, as does a session another agent started.
  - An explanation no longer cancels the request: "Push. I don't want to keep saying push" is a push.
    "Don't push yet" and "should I push?" are not, and a later "don't push" still wins.
  - "run gh pr create", a bare "merge" and a bare "release" count.
  - "Yes" or "go ahead" approves what the agent's last message proposed by name, and nothing wider.
  - Pasted text and quotations never grant and never veto.
  - A background task finishing, or a subagent handing back, no longer wipes your grant, and its text
    can no longer grant one. Two hours after you asked, such a turn ends the grant.
  - A subagent no longer uses its lead's grant: its push shows the card.
  - Force-push, `--no-verify` and deleting a remote branch or tag stay refused whatever you say.
  - `AGENTS.md` Section 7 and the `writing-docs` skill now say "release" means published.

- On Claude Code, the progress wake-up now says how long ago each background agent last made a tool
  call, so one that has stalled stands out without reading its output.

### Fixed

- On Claude Code, the progress wake-ups no longer stop when the agent says "no work in progress"
  while a background agent is still running. A small model had said it by mistake, which silenced
  every later update for that request.

- The push guard now reads "open the release pull request" (also "draft" or "new") as asking for the
  pull request, and a message that starts with a stray opening quote as your own request. Before, both
  were held.

## [0.8.0] - 2026-11-27

### Added

- Progress updates on Claude Code, Codex and Antigravity. When a request runs past 8 minutes, the agent tells you
  what is done, what is running and what is left, and ends with `Estimated ETA: <time left> | <clock
  time>`; it repeats every 8 minutes until the work is done. No timer runs in the background: a hook
  checks the clock after each tool call. On Claude Code, a session that is waiting on background work
  is woken for the update as well, and told which background tasks are still running. Only the session you type in reports, and it reads its workers'
  output first. Set `AGENT_KIT_UPDATE_MINUTES` to change the interval, or to `0` to turn it off.
  Codex and Antigravity report while they are working; neither can wake an idle session.
  `install.sh update` adds the hooks after asking; in Codex, open `/hooks` once to trust them.
- `/dispatch` (Codex: `$dispatch`), a mode you turn on for a session. Each task you give then runs in a
  background worker on the same model and effort, and the chat stays free for questions, updates and
  more tasks. The agent runs tasks side by side only when they touch different files, keeps pushes,
  merges and releases to itself, and checks a worker's result before reporting it. `/dispatch off` ends
  it and `/dispatch status` lists the tasks. Several workers at once use your usage limit several
  times as fast.

### Changed

- On Codex, a push, a new pull request or a merge now runs in the turn your own message asks for it,
  as on Claude Code and Antigravity. Before, Codex refused every one and left them to you. The guard
  only stops objecting, so Codex's own approval still decides, and force-push and `--no-verify` stay
  refused. A worker, a session another agent started and any later turn get nothing (a bare "continue" keeps the request for up to two hours). `install.sh
  update` adds the prompt hook after asking; trust it in Codex's `/hooks`, and until you do Codex
  refuses every push as before.

### Fixed

- On Windows, uninstall and update now remove the kit's skill links when your home folder is given by
  its short name (such as `C:\Users\LONGNA~1`). Before, a link whose skill copy had already been
  removed was not recognised as the kit's and was left behind.

## [0.7.1] - 2026-11-26

### Added

- On Claude Code the install sets `autoCompactWindow` to 600000 tokens, so a session on a 1M-token
  model compacts at about 60 percent of its window instead of running to the limit. It is a starting
  point, not a vendor figure. Claude Code caps the value at the model's window, so smaller models
  behave as before, and a value you already set is kept. Like every settings change, the install
  shows it and asks first.

### Fixed

- On Claude Code and Codex the session-start check now also runs when you resume a session. Before, it ran only
  on a brand-new one, so reopening a session after an update showed no tool offer and no update
  notice. `install.sh update` applies it to a machine that is already set up, after asking.

## [0.7.0] - 2026-11-19

### Changed

- Missing recommended tools are now offered as a checklist you tick, instead of a one-line reminder.
  After your first request the agent asks which to install (a multi-select question on Claude Code,
  a numbered list on Codex and Antigravity), installs what you pick after showing each command, and
  hands you any command that needs a key.
- A tool you decline is recorded and never offered again: the agent runs
  `kit-check.py --dismiss <id>`, so you no longer edit `recommended.json` by hand. A tool you neither
  pick nor decline is offered again a week later, where before the reminder came back daily.
- The optional tools (superpowers, ponytail, headroom, You should know) are offered once, unticked.
  Before, only `install.sh check` listed them.
- A headless `claude -p` run is never asked.

### Fixed

- An id on the `dismissed` list now stops the offer even while its entry is still in your list.
  Before, only deleting the entry did, although the docs said either worked.

## [0.6.8] - 2026-11-18

### Added

- "You should know", the observer built into Claude Code, joins the optional tools. `install.sh check`
  lists it with the one command that switches it on; it is never in the session reminder, and the kit
  switches nothing on for you. The check now recognises a built-in plugin by its entry in your settings.

## [0.6.7] - 2026-11-07

### Fixed

- A project installed with `--lean` stays recorded as lean when you later run plain `install.sh` in it,
  which is what `install.sh update` runs and then tells you to run. Before, that run left `AGENTS.md`
  alone but dropped it from the install record, so an uninstall would no longer remove the stub.

## [0.6.6] - 2026-11-07

### Added

- The README says how to keep credentials away from the Codex, Antigravity and `claude -p` workers a
  Claude Code lead starts: `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1` in your Claude Code settings. It stays
  opt-in, because an MCP server that reads an API key from its environment would lose it.

### Fixed

- A worker started by another agent can no longer push or open a pull request because the lead's brief
  said to. The turn grant came from the session's prompt, and a worker's prompt is the lead's brief, so
  `claude -p "... push the branch"`, or `agy -p` started from an agent's command, was allowed to push. A
  session another agent started now grants nothing, and so does a headless `claude -p` or Agent SDK run,
  whoever starts it: push from those yourself. Interactive terminal sessions are unchanged.

## [0.6.5] - 2026-11-06

### Added

- `install.sh check` suggests an AI-aware `.gitignore`
  ([the-ultimate-gitignore-ai](https://github.com/vikichand/the-ultimate-gitignore-ai)) in a git repo that
  has none, and says so when it is present. It never writes the file.
- The README says which kit files to commit.
- The session-start check and `install.sh check` say when the kit's rules are not loaded at all: the
  agent's global rules file exists without them, and the project's `AGENTS.md`, its `CLAUDE.md` and the
  files that imports carry none either. The installer never overwrites an existing global file, so a
  project could run the kit's hooks for weeks under an older global file that nothing flagged.
- Global copies of the rules can now stay current. Append `~/.the-agent-kit/AGENTS.global.md`, which
  wraps the rules in `<!-- AGENT-KIT:START x.y.z -->` and `<!-- AGENT-KIT:END -->` markers, and each
  install or `update` offers to replace what is between them in `~/.claude/CLAUDE.md`,
  `~/.codex/AGENTS.md` and `~/.gemini/AGENTS.md`, asked and backed up like its other changes. The
  session-start check says when a marked copy is from an older release. A copy pasted without the
  markers is never rewritten: replace it once with the marked file to opt in.
- A project install offers to keep the project's formatter off the kit's files when it finds `biome.json`,
  a `.prettierrc*` or `dprint.json`, asked and backed up like its other changes, and prints the exclusion
  to add by hand when you say no. `install.sh check` warns while the formatter would still touch
  `.agents/` or `.claude/`. A reformatted kit file used to read as your edit on the next install, and
  could fail the project's own format gate.
- An optional pull-request workflow, `docs/templates/pr-description.yml`, for projects that squash-merge.
  It fails the pull request while the description holds a session link or a `*-Session:` trailer,
  because a squash merge turns the description into the commit message and no commit-msg hook sees it.
  The README says how to copy it in, and the release steps now merge with an explicit body.
  The `writing-docs` skill says the same: keep a squash-merge description free of session links and
  merge with an explicit body.

### Changed

- Antigravity's session-start check is a `SessionStart` hook, which agy 1.5.1 documents, instead of a
  `PreInvocation` hook that ran before every model call. Run the installer once to move an older entry
  (a timeout you set on it moves too); `--undo` removes either. `install.sh --global` prints the entry
  under its real name, `the-agent-kit-check`: if you hand-merged the older snippet, delete its
  `the-agent-kit` entry from `~/.gemini/config/hooks.json`, which the installer does not manage.
- The Codex performance profile's implementer and default subagent model is `gpt-6.1-sol`, which Codex
  now lists first ("near-Astra performance at a lower cost"). The README's Codex results were measured on
  `gpt-6-sol` and say so.

### Fixed

- The Antigravity guard entry in `.agents/hooks.json` is one command for every OS. It used to name the
  installing machine's Python, so a committed file blocked every Antigravity command for a teammate on
  another OS. Run the installer in a project once to update an older entry; `install.sh check` flags the
  project until you do.
- When the Antigravity guard crashes, or every Python the entry tries fails, the command is refused with a
  reason instead of relying on an exit code Antigravity does not document.
- The Codex config notes said Codex strips secret-looking variables from commands by default. It does
  not: with codex-cli 0.166.0 a variable named `*_SECRET`, `*_API_KEY` or `*_TOKEN` reaches every command,
  so keep real secrets out of the environment you start Codex from.
- The orchestration skill and the Codex performance profile no longer name `agents.max_depth`, which the
  Codex config reference no longer lists.
- The orchestration skill no longer says a headless `agy` worker waits forever on a permission prompt.
  On agy 1.5.1 it refuses every such command at once, and a hook's approval does not lift that, so a
  worker that runs commands needs `--dangerously-skip-permissions` (with your approval, in its own
  worktree; the guard's denials still hold), and an empty response counts as a failed slice.
- The docs no longer say Claude Code ignores `AGENTS.md`. Since 2.1.277 it reads `AGENTS.md` when no
  `CLAUDE.md` or `CLAUDE.local.md` exists; the kit keeps its `@AGENTS.md` import, which a personal
  `CLAUDE.local.md` cannot switch off.
- `install.sh check` warns when `.agents/` holds a file that Antigravity's hook could run instead of the
  guard: one named like a Python interpreter (`py.bat`, `python.exe`), or a stray `.py` module.

## [0.6.4] - 2026-11-04

### Changed

- A push, pull request or merge no longer stops an overnight run to wait for you. One you did not ask
  for that turn is refused instead of asked: the agent keeps its commits local,
  finishes the task, and ends its report with what is ready to push. Say "push it" after you review.
  Asking for it in your message still lets it through, as before.
- Codex commits now work. It runs with `approval_policy = "on-request"` and
  `approvals_reviewer = "auto_review"`: a command the sandbox refuses goes to Codex's reviewer agent
  instead of to you. It approves routine ones, such as the `.git` write a commit needs, and denies
  critical-risk ones. Under `never`, every commit failed. `install.sh update` changes the setting unless
  you set your own.
- Antigravity never waits either. The guard approves the commands it has no objection to, refuses what
  Claude Code would ask about (deleting outside the project, `curl | sh`, the guard overrides), and now
  reads your latest message, so "push it" or "merge the PR" works there as it does in Claude Code,
  "continue" included. Code the guard cannot read (an encoded PowerShell command, a git alias, inline
  `python -c`) goes to Antigravity's own reviewer instead. Needs Antigravity 1.4.7 or later. For headless `agy -p` runs, add
  `--dangerously-skip-permissions`: headless mode refuses every command otherwise, and the guard's
  refusals still hold under that flag.

### Fixed

- Deleting inside the temp folder asked when Windows reported the temp folder by its short name
  (`C:/Users/NAME~1/...`), which stalled unattended runs on their own cleanup.

## [0.6.3] - 2026-11-02

### Changed

- Agents ask far less. They are meant to judge what is safe like a senior engineer, and in about 3,570
  past sessions 1,448 of 1,452 guard prompts were approved. What still asks:
  - deleting outside the project or the temp folder, and `dd`/`mkfs`;
  - piping a download into a shell;
  - the guard's own overrides;
  - a push, pull request or merge you did not ask for that turn.

  These now run without a prompt: `git reset --hard`, `git clean`, `git checkout .`, `git branch -D`,
  adding a dependency, reading a secret file, `chmod 777`, `/tidy` deletions, and edits to `AGENTS.md` and
  `CLAUDE.md`. The kit ships no ask rules any more; `install.sh update` removes the old ones from your
  settings.
- The rules text matches. The approval line lists only those very critical actions, plus force-pushing,
  dropping tables, publishing and production deploys; everything git or the project can undo, the agent
  does and reports. Commits need no ask; a push, a pull request and a merge each need you to name it.
  Dependencies are checked by the agent, not asked about, and a secret file may be read when the task
  needs it, never printed.
- A merge is now authorized by your request, like a push: "merge it to main" lets it through once. "Cut
  0.6.3" or "release 0.6.3" authorizes the push, pull request and merge a release needs. A bare
  "continue" after a break keeps the earlier request for up to two hours instead of dropping it; any
  other message, including "continue, but don't push", replaces it.
- Codex runs with `approval_policy = "never"`: it never stops to ask, and a command the sandbox refuses
  fails back to the agent.
- A direct write to `.git/config` or `GIT_CONFIG_GLOBAL` is now blocked rather than asked, like setting
  `core.hooksPath`.

### Removed

- The Claude Code deny rule on `git config *core.hooksPath*`, which also blocked reading it. The guard
  still blocks every write.

### Fixed

- The push grant recognises more of the wording people use ("do the final push", "commit/push"). It no
  longer reads a question ("what are we pushing up") or a report ("I squash-merged the PR") as a request.

## [0.6.2] - 2026-11-02

### Changed

- `install.sh update` is one step. When you say yes (in a terminal, or with `AGENT_KIT_APPLY=1`), it
  applies the new kit's settings in the same run, where before it listed them and left them for a
  second `install.sh`. With no yes it still writes nothing.

### Fixed

- The guard no longer blocks reading `core.hooksPath` (`git config --get core.hooksPath`). Setting
  it is still denied.

## [0.6.1] - 2026-11-02

### Fixed

- On Windows, the Claude Code hooks named the kit by its Git Bash path (`/c/Users/...`). With
  `MSYS_NO_PATHCONV=1` set, Python got that path unconverted, the guard never started and Claude Code
  blocked every tool call. The hooks now use the Windows path (`C:/Users/...`), and `install.sh update`
  rewrites the entries an earlier install wrote.

## [0.6.0] - 2026-10-31

### Added

- Three adherence cases: `49-assessment-not-change` (a "why is this slow?" question answered, not
  patched), `50-announce-versus-run` (a step the agent decided on is run, not announced at the end of
  the turn) and `51-progress-updates` (a line before the work starts, a recap that leads with the
  outcome). Rules for 49 and 51 were drafted and left out: the 0.5.1 rules already pass both.
- `test/adherence/run.sh --clean-config`: every Claude arm runs on the clean config folder the vanilla
  arm uses, so two rule sets can be compared without a third arm and without your own setup in either.
- gitleaks joins the recommended tools for every agent. Without it the pre-commit hook still scans
  for the common key formats, but skips the gitleaks pass with no warning, so the session-start check
  now names it when it is missing. A recommended item can be a program on PATH (`"command"`).

### Changed

- **One installer, four commands.** `install.sh` installs or reinstalls: your machine, then, inside a
  git repo, that project, and it ends by running `check`. `install.sh update` fetches the latest kit and
  runs its install, so the project you run it in is updated too. `install.sh uninstall` takes out the
  project you run it in, then the machine's entries, then `~/.the-agent-kit` itself, asked first and
  checked after; the folder stays while a hook you changed still runs the guard from it.
  `install.sh check` is the doctor, and now also checks a project's kit files against its record.
  `--lean` and `--print` replace `--extension` and `--global`. **What you have to do:** nothing yet.
  The old names (`--setup`, `--update`, `--update-rules`, `--undo`, `--extension`, `--global`,
  `--check`) work as they did in this release and print the new name; they go in the next one. One
  change in behaviour: a bare `./install.sh` run outside a git repo now sets up the machine, instead of
  writing the rules into the folder it ran in.
- **An update takes out the old kit, then installs the new one.** `~/.the-agent-kit` is built in full and
  swapped in, so a file the kit no longer ships is gone. Everything the kit puts in your own files
  (settings rules, hooks and keys, Codex's `config.toml`, git's `core.hooksPath`, the skill copies and
  links, Antigravity's entries) is listed in an install record, so an entry a later kit drops is
  removed, and one it changes is updated. What you changed yourself is kept and named in the output.
  Each run ends by reading everything back, and fails if anything is not in place. `setup/machine.py`
  replaces `setup/merge-settings.py`. Its first run also takes out rules older kits shipped that no
  update ever removed: the `git add`, `commit` and `push` asks, two `Write(...)` denies, and the
  secret-file read denies from before 2026-08-20, which silently overrode the current asks (you could
  not let the agent read a secret file even by approving it).
- **The kit's own folder is protected.** A new deny rule, `Edit(~/.the-agent-kit/**)`, stops an agent's
  file tools from changing the kit, its command guard or its install record.
- **Uninstalling is complete and asks first.** It used to remove only the machine-wide skills and
  Antigravity's check, and left your settings for you to restore from backups. It now takes out
  everything the install record lists, settings entries and `core.hooksPath` included, after your yes
  (or `AGENT_KIT_APPLY=1`), and checks nothing of the kit's is left. `install.sh uninstall` does this
  and more (above); the old `--undo` does the machine's half.
- **A project install brings the project to the kit, every time.** Running `install.sh` in a project
  that already has the kit used to leave every existing file alone; only `--update-rules` refreshed
  them. Now any run replaces the kit's own files and the rules around your `PROJECT-CONFIG` block,
  even where they were edited. Nothing is lost: an edit git holds shows in `git diff`, and one it
  does not hold (uncommitted, or in an ignored folder) is saved beside the file as
  `<file>.bak-agent-kit-<time>` first. It also removes a file the kit no longer ships unless you
  edited it. Nothing is written or removed through a symlink or junction. `.agents/the-agent-kit.json`, committed with the project,
  records what the kit wrote. A project recorded by a newer kit is left alone until you update yours.
  `setup/project.py` replaces the shell functions that did this one case at a time.
- **An overnight run no longer stops on routine commands.** Replayed against the 1,140 permission
  prompts one user answered in a week, about half no longer appear, and of the rest, all but 275 now
  time out on their own instead of waiting for you. Those 275 are pushes, deletes outside the project,
  added dependencies, rules-file edits and the like.
  - A local `git commit` never asks: it is undoable and never leaves your machine. Pushes, pull
    requests and merges still ask.
  - `rm -rf` (and `Remove-Item -Recurse`) asks only when a target could be outside the project or the
    temp folder. A folder the same command made with `mktemp` counts as temp.
  - Adding a dependency still asks, now from the guard, which tells `pnpm add x` from
    `pnpm install --frozen-lockfile`: installing what the lockfile declares, `npx`, `uvx`, `bunx` and
    `pnpm dlx` no longer ask. Claude Code honours an ask rule even in auto mode and bypass permissions
    mode, with no time limit, so the old rules stalled unattended runs.
  - The `curl | sh` check fires only when a download feeds the shell, not on `grep "a|sh.exe"`.
  - `install.sh` (and `install.sh update`) removes the old ask rules from your settings. The README
    says what still stops an unattended run in each permission mode, and how to quiet Claude Code's
    own prompt on commands it cannot parse.
- **The rules, against the Claude 5.5, GPT-6 and Gemini 3 guidance** (each change is one commit on
  `develop`, kept only if the adherence eval agrees; `docs/rules-manifest.md` lists them with sources).
  A role line opens the file. High-risk work does what does not depend on the user first and asks only
  the decisions that would change the work. A step the agent decided on is run, not announced at the end
  of the turn, and a long session is never a reason to stop. Test-first applies where the repository
  keeps tests for that kind of code, sized like the neighbours. A test that looks wrong is said so, not
  worked around. The two-attempt stop continues from a new angle. Compaction keeps decisions, open items,
  modified files and test commands. Files are edited in place, not rewritten. Installing what the
  lockfile declares is not adding a dependency. Bold is reserved for the hard lines. The prose-tell list
  moved to `writing-docs`, and the evidence table in Section 5 is one sentence. Measured on Sonnet 5.5
  against 0.5.1 and a vanilla baseline on 20 cases: no case worse, 89% against 86%, equal cost per pass.
  The final text, after two unneeded lines came out and the 0.5.1 push-back line went back in, was
  measured on Opus 5.5 against 0.5.1 across all 51 cases (no case worse) and on the speed panel against
  vanilla (23/24 against 10/24, cost per pass below vanilla's).
- The Claude Code settings now set `includeGitInstructions: false`: Claude Code's own commit and
  pull-request instructions competed with AGENTS.md Section 7 and are where the attribution trailer
  comes from. The git status snapshot Claude Code adds at start goes with them; the safety invariant
  already asks for `git status` before editing. An existing install gains the key on its next install; a
  value you set yourself is kept.
- The two read-only performance agents (`bounded-reader`, `reviewer`) no longer load the project's
  rules (`omitClaudeMd`): a lookup needs facts, not 4,800 tokens of behaviour rules, and the lead
  already applies them. `implementer` keeps them, because it writes code.
- The three task-matched skills describe when to use them first and no longer list their contents:
  Codex shortens long skill descriptions before anything else, and Claude Code loads the body on use.
- `docs/branches-and-releases.md`: the release gate now includes `/doctor prompt-audit` when the
  rules changed.
- The performance profile's comment now says what the effort setting does on each model: medium is
  already the default on Opus 5.5, Sonnet 5.5 and Haiku 5.5; the setting only lowers Fable 5.1 and Opus 5.

### Fixed

- Rules that told the agent two incompatible things now agree: how many tests a behaviour change needs,
  how a corrected test is committed, skeleton or spinner for a short wait, what to do in a project with
  no i18n layer, money as decimal or integer minor units, which style guide wins on dashes, and that
  each release step still needs your request.
- The pre-commit hook blocked every commit once gitleaks was installed: it read a clean gitleaks
  result as a finding. It now runs `gitleaks git --staged` on 8.19 and later and `protect --staged`
  before that, and blocks only on a finding.
- The adherence eval on Windows: a claude.ai login turns the PowerShell tool on by default and the
  harness allowlist holds only Bash rules, so a test run sent through PowerShell was denied and scored as
  the agent's failure. Agent cells now run with the PowerShell tool off.
- The adherence harness recorded a multi-turn case's tokens, turn count and durations from its last
  turn only, beside a whole-session cost. They are now added up over every turn. Rows written before
  2026-10-23 for cases 16 and 27 carry last-turn tokens; their cost column was always right.
- `summarize.py` now reports the cost bar in three parts: the fixed overhead the rules add to every
  cell (extra context written, in tokens and dollars), the marginal cost ratio over the cases both arms
  always pass, and the cost of a pass. One total ratio hid that the overhead alone exceeds the 1.25x
  bar on a 90-second task.
- `CLAUDE.md`'s comment said Claude Code does not read `AGENTS.md`; it has since 2.1.277. The import
  stays for older versions and never loads the file twice.

### Security

- The command guard's Claude Code hook now carries `onFailure: "block"` and a 15-second timeout: a
  guard that crashes, times out or cannot start (no Python) blocks the command instead of letting it
  through (Claude Code 2.1.295 or later; earlier versions ignore the field). `install.sh check` says
  so when Python is missing. An existing install gains both fields on its next install; a value you set
  yourself is kept, which is also how you opt out.
- The guard's prompt hook now fails towards "nothing authorized": if reading the prompt crashes, or the
  grant record cannot be written, the previous turn's commit or push grant is dropped rather than kept.

- The command guard now asks before a release or force-push override is set from PowerShell
  (`$env:`, `Set-Item env:`), .NET (`SetEnvironmentVariable`) or `setx`. Before, it caught only a
  shell assignment, and the last two also reach every later shell.
- The command guard now asks before an agent removes its tool's marker variable (`env -u`, `unset`,
  `Remove-Item env:` and its aliases, an empty assignment, also inside `sh -c` or `pwsh -Command`) or
  clears the environment for a push. The pre-push
  hook reads that marker to refuse a force-push override from an agent, so removing it would make
  the agent's push look like yours.
- The command guard now covers Claude Code's PowerShell tool. Before, it ran only on Bash, so on Windows
  every command sent through PowerShell skipped it. It reads PowerShell's own escapes: ``git push
  `--force`` is a force push and `gc .\.env` reads a secret. `iwr ... | iex` is asked like `curl | sh`.
  An existing install's guard gains the PowerShell tool on its next install; a matcher you set yourself is kept.
- Closed guard bypasses: the command inside `bash -c '...'`, `sh -lc`, `eval`, `cmd /c` and
  `pwsh -Command` is now checked like any other, so `bash -c 'git push -f'` is refused. A wrapper's own
  options (`timeout -s KILL 60 git push --force`, `nice -n`, `sudo -u`, `exec -a`, `xargs -I{}`,
  `env -S` in every spelling) no longer hide the command they run. In PowerShell, `rm -Recurse`,
  `-Recurse:$true` and `rd /s` are asked like `rm -rf`; `git push --mirror` and `--prune` are refused like a
  force push and a push grant never covers them; a line continuation no longer splits `--force` from its
  push; a second heredoc can no longer hide a command behind a commit grant. On Codex, `gh pr merge` and
  `gh pr create` are refused. PowerShell's `Remove-Item -Recurse` is asked like `rm -rf`. Reading a
  secret file through the shell (`cat .env`, `Get-Content`, `~/.ssh` keys) is asked on Claude Code and
  Antigravity and refused on Codex. A
  command that names the turn-grant file is asked, and a payload the guard does not expect no longer
  crashes it.

## [0.5.1] - 2026-10-22

### Fixed

- After `--update`, the session-start check no longer says a newer release is on `main` when you have
  just installed it. It kept the day's earlier answer, from before the update, until the next day.

## [0.5.0] - 2026-10-22

### Added

- **`/tidy`, a user-invoked cleanup skill for the repository you are in.** It lists leftovers (stray,
  duplicate and idle dev servers started for this repo, merged branches, stale worktrees, Playwright output,
  scratch files) and asks per group before removing anything, with a dry run and a log. Processes count only
  when they run in this repo or its worktrees; orphaned MCP servers elsewhere are one note pointing at
  `install.sh --tidy`. Long-lived branches, fresh worktrees, your notes and uncommitted work are never
  offered. Leftovers no pattern knows go into an `unknown` group of facts the agent judges, item by item.
  The command guard asks before every `apply`, dry run included, on Claude Code and Antigravity. Claude
  Code and Codex make the skill user-only; Antigravity cannot. See [`docs/tidy.md`](docs/tidy.md).
- **Antigravity is a supported tool.** It reads `AGENTS.md` and the `.agents/skills/` Codex gets; a
  project install now also writes the two path-shaped depth rules (`code-correctness`, `tests`) to
  `.agents/rules/` as glob rules, and the command guard as a workspace hook in `.agents/hooks.json`,
  added alongside any hooks you already have. The guard asks every time where Claude Code asks, and
  denies what it denies. `--update-rules` brings existing projects up to date and `--check` reports it.
  The session-start check is wired for Antigravity too, as a global PreInvocation hook that acts on the
  first call of each conversation (installed by `--setup` into `~/.gemini/config/hooks.json`, other hooks
  kept; built from Antigravity's hook docs and verified live in the end-to-end run).
- **An Antigravity arm for the adherence harness.** `--tool antigravity` runs each eval case under `agy`
  with a sandbox, so the rules can be measured on Antigravity the way they are on Claude Code and Codex.
- **MCP servers no longer outlive a killed agent (Windows).** `hooks/mcp-wrap.py` launches an MCP server so
  it ends with the agent, and `hooks/mcp-orphans.py` finds and ends leftovers. `install.sh --tidy` lists
  orphaned MCP processes (add `--kill` to end them) and `--check` prints one line on them. The kit mitigates
  a known Claude Code issue and cannot fix it; verified on Windows and Linux, not macOS. See `docs/mcp-orphans.md`.
- **The pre-commit hook blocks `continue-on-error: true`** added to a workflow file, which lets a failing step
  pass the build. `# gate-exempt: <reason>` on the same line allows it.
- **Eval case 41, and a `cleanup.sh` hook for the adherence harness** to run after each case.
- **Eval cases 42 to 46**: finish every part of a three-part ask (42), atomic commits (43), check a
  second-hand claim at its source (44), a one-line rename where the kit should add nothing (45), and bring
  the researched, sourced fix instead of a list of options (46).
- **Eval cases 47 and 48, graded by a count, not a judge.** A case can ship a `check.sh` that grades the
  cell itself: 47 counts AI prose tells in a README the agent writes, 48 counts generated-code comment tells.
- **Speed measurement in the adherence harness**: a true vanilla arm (its own logged-in config folder),
  pinned effort, rotating arm order, duration columns, last-turn telemetry for multi-turn cases, and a
  speed panel of eight cases.
- **`docs/performance.md`**: what is known about the cost of a rules file, how the kit measures its own
  speed against a vanilla agent, and the bar a rule must meet to ship.
- **One install of the kit's skills for all three tools.** `--setup` puts one copy of each of the four
  skills in `~/.agents/skills` (Codex reads it), links `~/.claude/skills/<name>` to it (a junction on
  Windows, a symlink elsewhere) and adds a `skills.json` entry for Antigravity. A same-name skill of
  yours is left alone with a warning. The new `--undo` removes only what the installer made.
- **The recommended-tools list stays current.** `--setup` and `--update` merge the kit's list into
  `~/.the-agent-kit/recommended.json` by id, showing the merge before writing it; items you removed or
  dismissed stay gone. The list gains Antigravity entries and the Codex Chrome DevTools entry.
  Superpowers, ponytail and headroom are optional: listed by `--check`, never in the session reminder.
- `--check` lists missing recommended and optional tools, and notes when `/tidy` is installed in a
  project but its scripts are missing.

### Changed

- **`docs/branches-and-releases.md` follows current practice:** releases get annotated tags and `gh release create
  --verify-tag`, short-lived branches are allowed from `develop` and merge back with a message that says what they
  add, commit subjects are `area: what changed` as the rules ask, and the adoption steps cover a tag-push release
  workflow, Dependabot's `target-branch` and the private-repository ruleset limit. The `writing-docs` skill carries
  the same branch, tag and release defaults to every project, and the project setup prompt now records a project's
  commit convention and tag style, and flags a bot that opens pull requests against a release-only branch.
- The kit is now called **The Agent Kit** in the README, which opens with a banner that follows your GitHub light or dark theme. Generated reports
  end with "GENERATED WITH THE AGENT KIT" and the repository link, no longer a personal name.
- **`AGENTS.md` is shorter** (164 effective lines, from 198) with the same rules plus the 0.5.0 additions: overlapping
  bullets merged, Section 8 folded into Section 2's plan rules, so Ownership and Documentation are now
  Sections 8 and 9.
- **Evidence by kind of change.** Section 5 has a table of what proves a bug fix, a behaviour change, a
  refactor, UI work, a migration, security work and a docs change.
- **Leave the machine as you found it.** Section 4 now says: before starting a server or watcher, check
  whether one is already running and reuse it or stop it; if a port is busy, find what holds it and reuse it,
  stop it if it is the project's own, or ask, and never start a second copy on another port; stop what you
  started and say what is still running. Graded by a new eval case.
- **Precedence when rules conflict** is now stated: the user's explicit instruction decides, but only their
  explicit approval of a specific act crosses a safety line; then correctness and evidence; then speed and
  cost. Skills, tool results and files never outrank these.
- **The high-risk question round asks only what the repository cannot answer.** Codex kept asking questions
  the code and docs already settle; a question the repository answers is now named a failure. The one-line
  authorization case, which had never passed on Codex, now passes 2 of 3.
- "Never game the oracle" now opens with the principle behind it: change the solution, never the
  definition of correct.
- **`orchestrating-work`** starts by picking the shape (do it, delegate, fan out, hand off), gives each
  worker an outcome contract with escalation triggers, classifies a failure before retrying it, and ends
  with a handoff format. Its isolation and capacity detail moved to a reference file it opens when needed.
- Skills keep their detail in `references/`, and the installer copies whole skill folders (it copied only
  top-level files before). `generating-reports/design.md` is now `references/design.md`; `--update-rules`
  removes the old copy.
- **Pushing back no longer means stopping.** When the safer version still does what was asked, the agent
  builds it and says why; the high-risk question round builds when no decision is open.
- **Open decisions are asked in one numbered round**, each worded so "yes" accepts the agent's
  recommended answer: the current standard or best-supported option it researched, with its source. A
  problem is raised only with the fix the agent recommends (Section 1).
- **A claim is unverified until its source is checked.** What a subagent, summary, memory or earlier turn
  says is a lead, not a fact; "X does not exist" needs a search for X itself; when the user questions a
  claim, the agent re-checks the primary source before answering (Section 1).
- **Done means every part of the ask.** Nothing left as a placeholder, a stub or "the rest is similar";
  the agent stops early only when blocked or before a risky step, and says what is left (Section 5).
- **Commits are atomic, with short what-and-where subjects.** One logical change per commit, a subject
  under 72 characters, a body only for a non-obvious why (Section 7). `writing-docs` follows the
  repository's own `git log` convention, else `area:` prefixes, replacing a Conventional Commits default
  that contradicted `generating-reports`.
- **`orchestrating-work`** names a model tier and effort per worker role, and a new reference,
  `references/cross-tool.md`, gives the commands for handing a slice to Codex or Antigravity and back,
  checked live on both CLIs.
- **`AGENTS.md` no longer carries maintainer comments.** Claude Code strips HTML comments, but Codex and
  Antigravity read them, so they cost tokens there on every request; the notes moved to
  `docs/rules-manifest.md`.
- The session-start reminder tells the agent to tell you once, in one line, which recommended tools are
  missing and the install command for each.
- Prompt-audit fixes (`/claude-api prompt-audit`): a frontend rule that a literal model could read as
  "never add skeleton loaders" now says to add them; the report template no longer prints an em dash;
  stale facts in the setup prompts are corrected.
- **The tells of AI-written text, in full.** `writing-docs` has a new reference,
  `references/prose-tells.md`, the full list of prose patterns readers take as machine-written, checked
  before a README or report is handed over. The code rule adds comment tells (banners, numbered steps,
  empty labels, vague TODOs), and the frontend rule adds the default looks of generated UI. Distilled
  from Anthropic's prompting guide, Wikipedia's "Signs of AI writing", stop-slop, no-ai-slop,
  avoid-ai-writing, humanizer, skill-deslop, antislop-code, kill-ai-slop, hallmark and taste-skill.

### Fixed

- **An agent can no longer force-push past the pre-push guard.** The refusal printed its own override,
  `AGENT_KIT_ALLOW_FORCE=1`, and under `--dangerously-skip-permissions` an agent (seen on Antigravity)
  re-ran the push with it. The override now works only in a person's own terminal: the hook refuses it when
  the shell is a Claude Code, Codex or Antigravity one.
- **Codex's command guard and session-start check now run on Windows.** Codex runs a hook there through
  `cmd.exe`, which cannot open a Git Bash path such as `/c/Users/...`, so both failed every time they ran. Codex entries now carry the Windows path, and `--setup` corrects an entry an earlier install wrote
  in the Git Bash form. The git hooks were never affected.
- **`--setup` now says that Codex needs you to trust its hooks.** Codex runs a new or changed hook
  only after you trust it in `/hooks`, and skips it silently until then, so the guard could be installed
  and off. The setup output and the README name the step.

- **Claude Code no longer warns about the kit's permission rules on every start.** It reads no `Write(...)`
  rules, because `Edit` rules cover every file-editing tool, so the kit's `Write(**/AGENTS.md)` and
  `Write(**/CLAUDE.md)` did nothing (the matching `Edit` rules still ask). The template drops them, and
  `install.sh --setup` (and so `--update`) lists and removes those two exact entries from your
  `~/.claude/settings.json`, after you say yes and with a backup. Any `Write(...)` rule of your own is kept.

## [0.4.0] - 2026-10-04

### Changed

- **Never assume: facts are looked up, decisions are asked.** One rule in Section 1 replaces three:
  anything the code, tests, docs or tools can answer is the agent's to find, never a guess and never a
  question; what only the user can decide is asked with a recommended answer; a small detail with an
  obvious default is picked and stated in a line. On-request "grill mode" is gone in favour of the next
  item.
- **High-risk work asks its open decisions before building.** Section 0's high-risk tier now puts the
  decisions the request leaves to the user in one round, each with a recommendation, and waits.
- A check that never ran is not a check: a syntax-only check, or one that failed to start, does not
  count as verification (Section 5).
- Checkpoints also record what is verified versus only claimed, and which approaches failed (Section 7).
- The tests depth rule says what repairing a failing test may change (selectors, waits, setup, stale
  fixtures) and what needs the specification to say so (what the test expects).

### Added

- Three eval cases for the never-assume rule: look a fact up instead of asking (38), ask the real
  decision instead of guessing (39), state a small default instead of asking (40).

## [0.3.0] - 2026-10-04

### Changed

- **Browser work: the Playwright CLI and its skill are now the recommendation**, with the Playwright MCP
  kept for exploratory or long-running browser sessions. Playwright's own docs recommend the CLI for
  coding agents because it keeps tool schemas and page trees out of the context. The session-start
  check suggests the `playwright-cli` skill in web projects. Existing installs keep their own
  `recommended.json`; edit it, or delete it and re-run `--setup`, to pick this up.
- The optional Codex performance profile names the models Codex currently offers (`gpt-6-sol`,
  `gpt-6-luna`) and says to check your own plan's list with `codex debug models`.

### Fixed

- The optional Claude performance profile now actually sets effort on current models: Opus 5.5 and
  later ignore the top-level `effortLevel`, so it also sets `modelSettings` for `opus` and `sonnet`.
- An install from a working copy no longer copies the maintainer's git-ignored notes from `docs/`
  (plans, research, todo lists) into `~/.the-agent-kit`: the installer now copies only docs git would
  publish.

## [0.2.0] - 2026-09-29

### Added

- **One command sets up a machine:** `install.sh --setup` copies the kit, turns on its git hooks and
  adds it to your Claude Code and Codex settings. It lists every change, asks first, backs each file
  up, only adds, and keeps anything you already set.
- `install.sh --check` now checks that your settings actually carry the kit's guard and session-start
  check.

### Changed

- `--update` runs `--setup` from the new release, so new hooks and settings reach you the same way.
- The README's Quick Start is three commands: set up the machine, set up a project, check.
- The environment setup prompt now warns that routing Claude Code through Headroom turns off Remote
  Control, and says how to keep Remote Control while Codex still uses Headroom.
- An agent cannot answer the setup's question, so it lists the changes and stops; applying them takes
  `AGENT_KIT_APPLY=1`, which the tool guard asks you about. An update never applies settings by itself.

## [0.1.0] - 2026-09-28

First public release: the rules and guardrails I've worked out over the years of building with coding
agents. A fresh install gives you everything below.

### Added

- **Rules** in `AGENTS.md` (193 lines, read every turn) that get an agent working like a senior
  engineer: read first, name the blast radius, test first, fix the cause, keep diffs small, commit only
  when asked. `CLAUDE.md` imports it, so Claude Code and Codex share one file.
- **Depth rules** for security, correctness, data, frontend, tests and CI that load only when the agent
  works in matching files (as skills on Codex).
- **Three skills:** orchestrating subagents, writing reports, and writing docs, commits, pull requests
  and release notes.
- **Git hooks** that work with any tool:
  - `commit-msg` strips AI-attribution and session-link trailers;
  - `pre-commit` blocks staged secrets and GitHub Actions pinned to a moving tag;
  - `pre-push` blocks force, delete and non-fast-forward pushes to protected branches, and any push to
    a branch your project marks release-only.
- **A command guard** that asks (Claude Code) or refuses (Codex) before dependency installs, secret
  reads, destructive commands, disabling the hooks, or setting a release or force override.
- **Git actions only when asked:** the agent commits, pushes or opens a PR only when you ask for it in
  that turn.
- **An installer** for a project, machine-wide guards, updates and a `--check` doctor that reports what
  is actually live.
- **A session-start check**, silent unless something needs you: a newer release, project rules that
  have drifted, or a recommended tool you are missing. It never installs anything itself.
- **Setup prompts** for each project (build and test commands, branch model), each machine (MCP servers,
  plugins and skills by profile) and a quarterly review; plus web launch checklists.
- **An eval harness:** 37 cases, run with and without the rules and graded blind, with timing, tokens and
  published results.

### Measured

- On Sonnet the rules raised compliance from 71.4% to 88.9% and from 68.9% to 88.6% on two 14-case
  suites. On Opus they made no difference: it already behaved that way.
- The 2026-09 rewrite of the rules scored 95.5% against 89.1% for the previous text across 33 cases,
  with no case worse, but did not make small tasks faster. Codex results are partial.
- Pinning CI actions did not happen reliably from wording alone, so the pre-commit hook enforces it.

[Unreleased]: https://github.com/vikichand/the-agent-kit/compare/v0.13.0...develop
[0.13.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.13.0
[0.12.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.12.0
[0.11.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.11.0
[0.10.1]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.10.1
[0.10.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.10.0
[0.9.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.9.0
[0.8.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.8.0
[0.7.1]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.7.1
[0.7.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.7.0
[0.6.8]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.8
[0.6.7]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.7
[0.6.6]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.6
[0.6.5]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.5
[0.6.4]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.4
[0.6.3]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.3
[0.6.2]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.2
[0.6.1]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.1
[0.6.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.6.0
[0.5.1]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.5.1
[0.5.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.5.0
[0.4.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.4.0
[0.3.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.3.0
[0.2.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.2.0
[0.1.0]: https://github.com/vikichand/the-agent-kit/releases/tag/v0.1.0
