# Changelog

## 0.5.0

The two latest plan reviews ran out of rounds without an `APPROVE`. In one, each fix caused the next blocker
(`R5-1<-R4-1<-R1-1`). In the other, one design objection stayed open for six rounds while the author kept changing
the approach.

- **Disputes go to the user.** A blocker still open after two checks, or whose decline Codex rejected, is listed as
  `DISPUTED` with both positions (Codex's objection and last check; the author's response). New
  `codex-review decide ID FINDING --reason TEXT` records the user's decision to accept the trade-off with no Codex
  run: the finding stops blocking, and every later round gets it under "Decided trade-offs", never to be raised
  again in any wording. `status` shows `DISPUTED` and `TRADEOFFS`.
- **A stricter bar for fix-caused blockers.** Follow-up, full and extra rounds now say that a fix causes a new
  blocker only when it breaks something concrete. An incomplete fix keeps its own item open, and looser wording is
  non-blocking.
- **`CHAIN` fires on the first fix-caused blocker** (`R4-1<-R1-1`), with the whole ancestry, one round earlier than
  before. Ledger items a fix caused reach Codex with a "Fix history" line asking for a root fix or a scope cut
  rather than another patch.
- The full round 3 stays as it is.

## 0.4.0

From the saved state of 100 reviews: 38% of blockers came after round 1. 51 were missed by round 1 (45 of them found
only by the full round 3), and 41 were caused by fixes.

- **Plan reviews get the repo.** A plan outside any git repo (Claude Code's `~/.claude/plans`) is now reviewed
  against the repo you run the script from. Before this, every such review ran without the repo's project rules,
  with the wrong repository root, and with no list of the files the plan names. `--since` refuses a document outside
  the repo under review.
- **`related` on every finding** names the other places a correct fix must keep consistent ("Keep consistent" in the
  report and the ledger). Follow-up and extra rounds check those places, and now get the `--ref` paths (not inlined)
  to verify them.
- **`--passes 2` (opt-in)** runs round 1 as two independent passes at once: *contracts* checks the refs, the repo's
  rules and the existing code; *logic* checks the work's own logic, with a third of the budget and no refs. Findings
  are tagged by pass, usage is summed, `status` shows `full (2 passes)`, and the default full rounds become `1`. An
  A/B replay found 5 of 9 past round-1 misses (one pass: 3) at the same wall time and 1.6–2.3× round 1's tokens, so
  the default stays one pass.
- **Limits at the end.** The command budget and the non-blocking cap moved from `_common.md` to `_limits.md`,
  appended last, so the stable instructions are identical in every round and can be cached.
- `CODEX_REVIEW_TIMEOUT` is checked before any Codex run (exit 2).
- **Skill:**
  - fix rules: check the "Keep consistent" places, grep for the terms a fix changes, and edit only the target;
  - one `CHAIN` rule for normal and extra rounds: rework the root and continue;
  - pass parent documents as `--ref`, and run from the project's root;
  - in plan mode, the plan's `## Plan reviews` section can hold the response lines.

## 0.3.0

- Extra rounds: `codex-review again ID --response FILE --extra-rounds N` raises the round cap by N, for when the
  user asks for another round after the cap with blockers still open. It is refused for `--last-commit` and
  `--range` reviews, and the new cap is saved only if the round succeeds. A round past the original cap is an extra
  round. It verifies each open finding's fix and what the fix changed, with the follow-up budget, and is never a
  full round. A new blocker that none of its fixes caused is recorded as non-blocking ("outside the extra round's
  scope"). The report, `NEXT_ROUND` (`extra`) and `status` mark extra rounds. At the cap, the script and the skill
  say how to ask for one; the skill never extends the cap on its own.
- The ledger keeps Codex's last note on each finding, and follow-ups see it ("Last check, round N (open): …"), so
  a fix is checked against the objection it answers.
- `--help` prints the whole header, including the exit codes.

## 0.2.0

- Reasoning effort now defaults to the one set in Codex (`model_reasoning_effort` in `~/.codex/config.toml`)
  instead of forcing `medium`. `--effort` still overrides it.
- The round cap now defaults to 5 (was 3). `--max-rounds N` still overrides it.
- Full rounds: `--full-rounds LIST` (default `1,3`) names the rounds that re-review the whole target with round 1's
  budget, besides checking fixes. They see the open ledger and a list of settled findings so they don't repeat
  them. The report marks full rounds, a new `NEXT_ROUND` line says what the next round will be, and `status` has a
  `kind` column. Reviews started before this keep round 1 as their only full round.

## 0.1.0

- First version: `codex-review plan|design|code|again|status`, the `codex-review` skill and the
  `/codex-reviewers:codex-review` command.
- Token levers: inlined targets, a command budget, web search off, fresh compact follow-ups (never `resume`),
  strict JSON output, medium effort, per-round token and time reporting.
- Round levers: one blocking bar for every round, a ledger whose `fixed` claims stay open until verified, a
  script-computed verdict, `CHAIN` detection, a round cap (default 3).
