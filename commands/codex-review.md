---
description: Run a token-efficient Codex review — plan, design doc, or code — in rounds until APPROVE or the cap
argument-hint: "[plan|design|code] [doc or scope...] [--preset security|architecture|api|test] [--max-rounds N] [focus...]"
---

Run a Codex review with the `codex-review` skill.

Arguments: `$ARGUMENTS`

1. Type: if the first word is `plan`, `design` or `code`, use it. Otherwise infer it: an implementation plan file →
   `plan`; a design doc or HANDOFF doc → `design`; anything else (changes, a branch, files) → `code`.
2. Scope: read the rest as the document path (`--doc`, plus `--since REV` for "the changes to the design doc"), or a
   code scope (`--uncommitted` by default, `--staged`, `--branch [BASE]`, `--files …`, `--last-commit`,
   `--range A..B`). Keep any `--preset`, `--max-rounds`, `--full-rounds`, `--level`, `--model` or `--effort`
   given. Pass the remaining words as `--focus`.
3. Follow the `codex-review` skill: run the script as one bare command in the background, present the verdict with
   your triage, and run the fix loop only if the user asked for fixes. Otherwise ask what to change.
