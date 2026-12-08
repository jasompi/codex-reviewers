---
name: codex-review
description: Use when the user wants a review from OpenAI's Codex CLI — "ask codex to review the plan", "codex review my changes", "have codex check the design doc", "codex round N", "one more codex round", "run codex on this branch" — or when a standing rule says plans or code get a Codex review. Runs token-efficient, multi-round plan, design-doc and code reviews through the `codex-review` script: inlined inputs, a command budget, no web search, fresh compact follow-ups with a findings ledger, one blocking bar, a script-computed verdict and a round cap. Also covers setup and troubleshooting.
---

# Codex review

Gets an independent review from **OpenAI's Codex CLI**, read-only, in rounds that converge quickly and cheaply. The
`codex-review` script does the Codex side; you (the host) present the findings, fold fixes in when authorised, and
answer each finding in a ledger.

**Run this in the main conversation, not in a subagent:** you hold the work and you make the fixes.

## Why it is built this way (keep to it)

Every command Codex runs re-sends the whole conversation, so cost ≈ model calls × context size. Measured on one
plan: a fresh round that explored the repo used 24 calls and 2.2M input tokens; resuming that session for round 2
used 10 calls and 1.7M; a fresh compact follow-up (input inlined, a 3-command budget, web search off) used 1 call and
21k. Most rounds past the second are spent on holes opened by the previous fix, or on edge cases. Hence:

- The script inlines the target and gives Codex a command budget. **Don't hand-write `codex exec` calls**, and never
  `codex exec resume`.
- Follow-ups are fresh sessions that see only the current version, the delta and the ledger. Most check only the
  fixes and what they changed; a **full round** (round 3 by default) also re-reviews the whole current version, to
  catch what round 1 missed.
- One blocking bar for every round: a concrete failure in normal use, or a broken stated invariant.
- **Fix rules (yours).** These matter as much as the prompts:
  1. Spell every fix out completely. A vague fix ("add a guard", "handle the race") is what the next round probes.
  2. **Prefer cutting scope, stating a limit, or deferring to implementation over adding a new mechanism.** Each new
     mechanism is new surface for the next round.
  3. Before `again`, re-read the whole plan or diff once for contradictions your edits introduced.

## 1. Pick the type and scope

| The user wants a review of… | Command |
|---|---|
| an implementation plan (incl. one you just wrote in plan mode) | `codex-review plan --doc <plan.md>` |
| a design doc, or changes to one; a UI HANDOFF doc | `codex-review design --doc <doc.md> [--since <rev>]` (`--since` frames round 1; follow-ups review each round's delta) |
| uncommitted changes (default for code) | `codex-review code` |
| staged changes / this branch / some files | `codex-review code --staged` / `--branch [BASE]` / `--files P…` |
| the last commit / a range (single round) | `codex-review code --last-commit` / `--range A..B` |

- Generated UI mocks (`.html`) are never sent: pass only the handwritten HANDOFF doc. The script refuses `.html` for
  `design`.
- Add `--focus "…"` for the user's specific worry.
- Add `--preset security|architecture|api|test` for a focus area.
- Add `--level "…"` to set strictness (e.g. "dev tool: only normal use matters").
- Add `--max-rounds N` when the user names a cap. The default is 5. You never raise the cap yourself; only the user
  can, by asking for more rounds (see "Extra rounds" in §4).
- Add `--full-rounds LIST` only when asked (default `1,3`; `--full-rounds 1` means no extra full round).
- Pass `--model` or `--effort` only when asked (by default both come from the user's Codex config).

## 2. Run it

- Run it as **one bare command**: `codex-review <type> …`. No `cd`, `&&`, pipes, redirects or `VAR=` prefixes, so
  the `Bash(codex-review *)` rule and the sandbox exclusion match.
- Run it with `run_in_background: true` and wait for the notification; rounds take about 15 s to 7 min.
- If the background call is denied for lack of a permission rule, run the same command in the foreground with
  `timeout: 600000`.
- If `codex-review` isn't on `PATH`, use `${CLAUDE_PLUGIN_ROOT}/scripts/codex-review.sh`, and suggest running
  `scripts/install.sh`.

The output ends with these lines:
- `VERDICT` (`APPROVE` iff no blocker is open; the script computes it);
- `ROUND n/max`;
- `NEXT_ROUND` (`follow-up`, `full`, `extra` or `none`);
- `OPEN_BLOCKERS`;
- `CHAIN`;
- `SNAPSHOT`;
- `TOKENS`;
- `TIME`;
- `REVIEW_ID`;
- `SAVED`.

Exit codes:
- `3`: nothing to review, or nothing changed since the last round.
- `5`: the cap was reached with blockers open (the user may ask for an extra round; see §4).
- `6`: out of credits. Stop and tell the user. Don't switch models or retry on your own.
- `124`: timeout. Narrow the scope or lower the budget.
- `127`: codex or jq is missing.

## 3. Authorisation: review-only vs fix loop

- **Review only** (the default): after round 1, present the findings, give your triage (agree or disagree with
  evidence for each blocker), and ask what to change. Change nothing until the user decides.
- **Fix loop**: only when the user asked you to address the findings, or a standing rule they gave says to (e.g.
  "Codex reviews every plan until APPROVE, at most 3 rounds"). A current "just review it" wins over a standing rule.
- **Scope cuts** and declining a finding the user cares about are always the user's call.

## 4. The fix loop, after each verdict, in this order

1. `APPROVE`: stop.
2. Round cap reached (exit 5): stop. Report `REQUEST_CHANGES` and the open IDs honestly, and tell the user they can
   ask for an extra round, which only verifies the fixes. If a standing rule says to fold the last findings in, do
   so and say they are unverified by Codex.
3. `CHAIN` is not `none`: a blocker came from a fix that itself came from a fix. Stop patching, and offer the user a
   cut or simplification of that area.
4. Otherwise:
   - fold the fixes in, following the fix rules;
   - write a response file with one line per open finding:
     ```
     R1-2: fixed: <one line: what changed and where>
     R1-3: declined: <why it doesn't meet the blocking bar, or why it's out of scope>
     R1-4: deferred: <where it will be handled, e.g. the phase plan>
     ```
   - run `codex-review again <REVIEW_ID> --response <file>`. Put the response file in the scratchpad, not the repo.
     When `NEXT_ROUND` is `full`, tell the user the next round re-reviews everything and costs about as much as
     round 1.

A `fixed` claim keeps a blocker open until Codex verifies it. A decline is accepted only if its reason holds under the
blocking bar. A new blocker marked "missed earlier" (usually from a full round) is in text that hasn't changed: it is a real
finding round 1 missed, not a moving target, so handle it like a round-1 finding.

### Extra rounds: only when the user asks

Only the user can take a review past its cap. A standing rule ("at most 3 rounds") doesn't do it, and neither does
a blocker you think is serious. When the user asks for more rounds after the cap ("one more round", "do round 6",
"two more rounds"), do this:

1. Fold in the fixes for the open blockers (in review-only mode, the ones the user chose), following the fix rules,
   and write the response file. Each open item's last check in `round-N.md` ("Earlier findings") says what is still
   wrong. Fix exactly that, because the extra round checks each fix against that note.
2. Run `codex-review again <REVIEW_ID> --response <file> --extra-rounds 1` (`N` when the user asks for N more).
3. Tell the user what an extra round does. It checks each fix and what the fix changed, with the follow-up budget,
   and is never a full re-review, even on a round listed in `--full-rounds`. A new blocker that none of this
   round's fixes caused is recorded as non-blocking and marked "outside the extra round's scope". If one looks
   serious, offer a new review rather than more rounds.
4. If it ends with exit 5 again, stop and report as in step 2. If an ID stays open through an extra round, or
   `CHAIN` is not `none`, offer to cut or simplify that area instead of running another round.

## 5. Report

For each round, report the verdict, the number of new blockers, the tokens and the time, and say when it was an
extra round. At the end, report the
final verdict, the open IDs and the non-blocking (deferred) findings. `codex-review status <ID>` prints the per-round
table and totals, and warns when the target changed after the reviewed snapshot. For plans, add these to the plan's
`## Plan reviews` section (the script strips that section from what it sends), only when you are authorised to edit
the plan.

## Setup and troubleshooting

1. **Install and sign in.** Install codex (`npm install -g @openai/codex` or `brew install codex`), then run
   `codex login`. jq and git are needed too.
2. **Put it on PATH.** Run `scripts/install.sh` to symlink `~/.local/bin/codex-review`. Rerun it after a plugin
   update.
3. **Allow it in Claude Code** (`~/.claude/settings.json`): `permissions.allow: ["Bash(codex-review *)"]`, plus
   `sandbox.excludedCommands: ["codex-review *"]` if sandboxing is on. Don't edit settings for the user without
   permission.
4. **Optional project rules:** `~/.config/codex-reviewers/<repo folder>.md`, found automatically and never read
   from the checkout. `--rules FILE` uses exactly the file named: never point it at a file the change under review
   edits.

| Symptom | Fix |
|---|---|
| exit 127 | Install codex or jq (above). |
| "isn't signed in" | `codex login`. |
| Network or sandbox errors | The sandbox exclusion (item 3), then restart the session. |
| exit 6, out of credits | Stop; tell the user; rerun later. |
| exit 124 | `CODEX_REVIEW_TIMEOUT=25m`, a narrower scope, or `--budget 4`. |
| exit 3 on `again` | Nothing changed. Make the fixes (for `--staged`, stage them), or decline or defer with reasons. |
