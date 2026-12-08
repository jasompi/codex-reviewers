# Changelog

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
