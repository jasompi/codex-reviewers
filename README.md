# codex-reviewers

A Claude Code plugin for **multi-round, read-only reviews from OpenAI's Codex CLI** of implementation plans, design
docs and code. It is built to reach a verdict in few rounds and few tokens.

Its sibling, [antigravity-reviewers](https://github.com/jasompi/antigravity-reviewers), gets second opinions from
Google's Antigravity CLI. This plugin focuses on the review loop: review, fix, verify, until APPROVE or a round cap.

## Why it spends few tokens

Every command Codex runs inside a turn re-sends the whole conversation, so a review costs roughly *model calls ×
context size*. Measured on one plan review (Codex CLI 0.172, `gpt-6.2-sol`):

| Round | How | Model calls | Input tokens | Time |
|---|---|---|---|---|
| 1 | fresh; Codex explores the repo itself; high effort | 24 | 2.23M (2.10M cached) | 6.5 min |
| 2 | `codex exec resume` of round 1 | 10 | 1.72M (first call missed the cache) | 3.5 min |
| 3 | fresh and compact: input inlined, a 3-command budget, web search off | **1** | **21k** | < 1 min |

The plugin's own code review then ran through it: 3 rounds, one model call each, reading 42k, 51k and 48k input
tokens (142k in total) in 4 min 9 s. Open blockers went 12 → 3 → 2, and round 3's `CHAIN` flagged a fix-on-fix chain,
which was cut instead of patched. Earlier hand-run Codex reviews typically took 5–12 rounds.

Resuming a session carries every earlier tool output into each new call, so it costs *more* than a fresh, compact
follow-up. And across about 60 late-round findings in earlier reviews:
- about 45% were holes opened by the previous round's fix;
- about 30% were narrower edge cases;
- about 15% were missed in round 1;
- about 7% were contradictions left by partial edits.

So the plugin:

1. **Inlines the target and caps exploration.** The plan, design doc or diff goes into the prompt, with the files it
   names listed. Codex may run at most 6 shell commands in a full round and 3 in other follow-ups (`--budget`).
   Web search is off (`-c web_search="disabled"`). A plan outside any repo (Claude Code keeps plans in
   `~/.claude/plans`) is reviewed against the repo you run the script from, so Codex gets that repo's rules and the
   files the plan names. The stable instructions come first and the round's limits last, so every round of a
   review shares a cacheable prefix.
2. **Runs fresh, compact follow-ups, never `resume`.** Round N sees only:
   - the current version (minus a `## Plan reviews` section);
   - a `diff -u` delta since the last round;
   - a ledger of open findings, each with the last round's verdict on it, the places a fix must keep consistent,
     and the author's response (`fixed` / `declined: why` / `deferred: why`);
   - the paths of the `--ref` documents, to read only where a fix needs checking.

   It verifies each ledger item, and reviews only the changed text and what that text affects. The exception is
   a **full round** (`--full-rounds`, default rounds 1 and 3): it also re-reviews the whole current version with
   round 1's budget, to catch what round 1 missed once the first fixes have settled. It is told which findings are
   already settled, so it doesn't raise them again, and it keeps the same blocking bar. A full round costs about
   as much as round 1. `--full-rounds 1` turns the extra full round off.
3. **Has one blocking bar in every round.** BLOCKING needs a concrete failure in normal use, or a broken stated
   requirement or invariant, at medium or higher confidence, inside the scope. Everything else is non-blocking (at
   most 3 per round) and goes on a deferred list. Design-doc reviews never block on implementation detail.
4. **Computes the verdict in the script.** Codex answers in a strict JSON schema (`--output-schema`). The script
   assigns stable IDs, keeps a `fixed` claim open until Codex verifies it, and says APPROVE only when no blocker is
   open. Each finding names the other places a correct fix must keep consistent (`related`, shown as "Keep
   consistent"), because most blockers a fix causes are "the new X contradicts §Y". A blocker that a fix caused is
   reported as a `CHAIN` (`R4-1<-R1-1`), the signal to rework that area at its root instead of patching again. A
   blocker still open after two checks is reported as `DISPUTED`, with both positions, so you can decide:
   `decide` records your decision to accept the trade-off, and later rounds never raise it again.
5. **Caps rounds** (`--max-rounds`, default 5) and reports the last verdict honestly (exit 5). Only you can go past
   the cap: `again … --extra-rounds N`. A round past the cap is an **extra round**. It checks only each open
   finding's fix, against the last round's note on it, and what the fix changed, with the follow-up budget, and it
   is never a full round. A new blocker that none of its fixes caused is recorded as non-blocking, so extra rounds
   converge instead of opening new fronts.
6. **Uses your Codex model and reasoning effort** (`~/.codex/config.toml`) unless `--model` or `--effort` is given.
7. **Measures every round:** input, cached, output and reasoning tokens, the model-call count and the wall time,
   per round and in total (`codex-review status`).
8. **Offers a two-pass round 1** (`--passes 2`, opt-in). Two independent passes run at once:
   - *contracts* checks the work against the `--ref` documents, the repo's rules and the existing code it touches;
   - *logic* checks its own state, ordering, failure paths and contradictions, with a third of the budget and no
     references.

   The full round 3 is then dropped. In an A/B replay of three past reviews, two passes found 5 of 9 blockers that
   the original round 1s had missed until a later full round (one pass: 3), at the same wall time, but they cost
   1.6–2.3× round 1's uncached tokens. That is why one pass stays the default.

The skill also tells Claude how to fix:
- spell every fix out completely;
- prefer cutting scope or stating a limit over adding a mechanism;
- check every "Keep consistent" place and grep for the terms a fix changes;
- edit only the target, leaving a fault in another file to the user;
- re-read for contradictions before the next round.

## Requirements

- [Codex CLI](https://github.com/openai/codex), signed in (`codex login`).
- `git`, `jq`, bash 3.2 or newer (macOS's stock bash works).

## Install

```
/plugin marketplace add jasompi/codex-reviewers        # or a local clone's path
/plugin install codex-reviewers@codex-reviewers
```

Then put the script on `PATH` and check the setup. The command changes nothing but a symlink, and prints the
settings to add:

```bash
/path/to/codex-reviewers/scripts/install.sh
```

In `~/.claude/settings.json` (merge with what's there):

```json
{
  "permissions": { "allow": ["Bash(codex-review *)"] },
  "sandbox": { "excludedCommands": ["codex-review *"] }
}
```

The sandbox entry is needed only when Claude Code sandboxing is on, since Codex calls OpenAI's servers. Both entries
match only the bare command, run without `cd`, `&&`, pipes or redirects. The skill runs it that way.

## Use

In Claude Code, ask in words ("ask codex to review the plan", "codex review my changes", "have codex check the
design doc"), or use `/codex-reviewers:codex-review [plan|design|code] …`. Run the script from the project's root.
By hand:

```bash
codex-review plan   --doc PLAN.md
codex-review plan   --doc PLAN.md --ref docs/design/thing.md --passes 2   # two passes for a high-stakes plan
codex-review design --doc docs/design/thing.md --since main     # round 1 frames the doc's changes since main
codex-review code                                               # uncommitted changes (default)
codex-review code --branch main --preset security
codex-review again <REVIEW_ID> --response responses.txt         # the next round
codex-review again <REVIEW_ID> --response r.txt --extra-rounds 1 # one verify-only round past the cap
codex-review status [<REVIEW_ID>]                               # per-round tokens and time; no ID lists reviews
codex-review decide <REVIEW_ID> R1-1 --reason "..."             # the user accepts a disputed finding as a trade-off
```

The response file has one line per open finding:

```
R1-2: fixed: moved the lock before the read in sync.ts
R1-3: declined: needs two simultaneous failures; non-blocking under the bar
R1-4: deferred: exact retry limits belong to the phase plan
```

Options: `--focus TEXT`, `--preset security|architecture|api|test`, `--level TEXT` (e.g. "dev tool: normal use
only"), `--rules FILE`, `--max-rounds N`, `--passes 1|2` (default 1), `--full-rounds LIST` (default `1,3`
with one pass and `1` with two; round 1 is always full), `--budget N` (with two passes, the contracts pass's; logic
gets a third), `--model M`, `--effort minimal|low|medium|high|xhigh`.
`--last-commit` and `--range` are fixed targets, so their reviews are single-round; use `--branch` to iterate.

Project review rules can live in `~/.config/codex-reviewers/<repo folder name>.md`. The automatic lookup never
reads the checkout under review, so a change can't loosen the rules that judge it. `--rules FILE` uses exactly the
file you name, wherever it is; don't point it at a file the change under review edits.

Environment: `CODEX_REVIEW_DIR` (state, default `$TMPDIR/codex-reviews`), `CODEX_REVIEW_TIMEOUT` (default `15m`),
`CODEX_REVIEW_FOLLOWUP_BUDGET` (default 3), `CODEX_REVIEW_INLINE_LIMIT` (default 150000 bytes),
`CODEX_REVIEW_RULES_DIR`, `CODEX_BIN`.

Exit codes:

| Code | Meaning |
|---|---|
| 0 | ok |
| 2 | usage |
| 3 | nothing to review, or nothing changed since the last round |
| 5 | the round cap was reached with blockers open (`again … --extra-rounds 1` adds a verify-only round) |
| 6 | out of credits or a usage limit |
| 124 | timeout |
| 127 | codex or jq is missing |
| 1 | another Codex failure |

A failed round never changes the saved state.

## What it never does

- It never writes to your repository. Codex runs with `--sandbox read-only`. Snapshots are text captured with
  `git -c diff.autoRefreshIndex=false`, so not even the index is refreshed.
- It never sends a generated `.html` mock to a design review.
- The skill never edits your work unless you asked for fixes.

## Tests

```bash
tests/lint.sh        # syntax, shellcheck (if installed), strict-schema check
tests/run-tests.sh   # against tests/mock-codex; no network
```

## License

MIT
