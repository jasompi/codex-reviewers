# Changelog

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
