# Compaction harness

`run.py` plays a scripted headless Claude Code session in a throwaway project, fills the context until
automatic compaction has fired a set number of times, then asks the model what it still knows. It measures
what survives into the context after the compactions, and what the model can recall with its tools off.

## What it measures

The scenario (`scenario.json`) plants ten facts across eight turns: five standing instructions from the user
(one of them reversed later) and five facts about the work (a decision, an approach that was dropped, a file
that was created, a test result, an open question). Filler turns then read generated log files until the
asked number of compactions has happened after the last scripted turn. The last turn asks one question per
fact with every tool off, because the post-compaction message names the full transcript's path and a model
with tools could just read it.

Each fact gets three scores:

- **in context**: the fact's patterns all match the summary the model received after the last compaction
  (the `user` event that follows the `compact_boundary` in the stream), or the output of a
  `SessionStart` hook with matcher `compact` printed for that compaction. The row keeps the two apart as
  `in_summary` and `in_hook_context`.
- **recalled**: the model's answer line for that fact matches all its answer patterns. `UNKNOWN` or a
  missing line is not recalled. For the reversed instruction, `stale` means the answer gave the old value.
- **quoted**: the user's own sentence for the fact (`said` in the scenario) is still in the summary or the
  hook output word for word, ignoring case and punctuation. Recall can stay perfect while the user's wording
  is already gone and only the model's paraphrase is left, and a hook that restores the user's words shows up
  here first. S4 came from a file, not from the user, so it has no sentence and is never counted.

A hook's output over 10,000 characters is flagged `hook_output_over_cap`: Claude Code then shows the model
only a preview, so `in_hook_context` would overstate what it saw.

A run is valid only when exactly the asked number of compactions happened after the scripted turns, every
CLI call succeeded and the cost cap held. Invalid runs are written with `valid: false` and a `reason`, and
the table leaves them out of the counts.

## What it does not measure

- Whether the agent applies an instruction without being asked. Recall on a direct question is a ceiling
  on that, not a measure of it.
- Real sessions compact at several hundred thousand tokens; this one compacts at about 100,000 (the
  smallest window the CLI accepts). Absolute numbers do not transfer. Only differences between arms run the
  same way on the same date mean anything.
- More than one scenario.
- A stable result from one run. Model output varies, so use several runs per arm.
- Messages Claude Code keeps verbatim after the summary are not scored: only the summary and hook output.

## How to run it

```sh
py -3 test/compaction/run.py --model haiku --runs 3 --arm none --arm rules:kit
```

On Linux and macOS use `python3`. An arm is `NAME[:RULES][:SETTINGS]`: `RULES` is `kit` to stage the kit's
rules through `install.sh`'s `write_rules`, and `SETTINGS` is a JSON file copied as the project's
`.claude/settings.json`, which is how a compaction hook is put under test (`--arm hook:kit:path/to/settings.json`).

Each session runs with `--setting-sources project --strict-mcp-config`, auto memory off and claude.ai MCP
servers off, so the machine's own hooks, settings, memory and servers stay out. For a fully clean run, point
`--config-dir` at a folder that holds only a login. Other options: `--compactions` (2), `--window` (100000),
`--pct`, `--max-fill` (60), `--timeout` (600 seconds per call), `--max-cost` (3.00 US dollars per run),
`--effort` (medium), `--keep` to keep the temp project and raw streams.

Each run appends one JSON line to `results/<UTC date>-<model>.jsonl` and the end prints a table per fact and
per arm. The exit status is 1 when any run was invalid; low recall is a result, not a failure.

## Cost

Every run is a real session of a dozen or more CLI calls. One Haiku run with two compactions cost about
0.05 US dollars in the pilot (Claude Code 2.1.332); larger models cost several times that. The cost recorded
is the last `total_cost_usd`, which is cumulative over the resumed session. This is not part of
`test/run-tests.sh`. The offline checks of the parser and the scorer are, in `test/compaction_cases.py`.

Committed result files are append only: they are the measurement record.
