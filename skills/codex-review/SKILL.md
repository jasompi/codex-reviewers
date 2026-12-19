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
  fixes and what they changed. A **full round** (round 3 by default) also re-reviews the whole current version, to
  catch what round 1 missed. In past reviews about half of those misses were conformance to a parent document or to
  existing code.
- **`--passes 2` (opt-in)** runs round 1 as two independent passes at once: *contracts* checks the work against the
  `--ref` documents, the repo's rules and the existing code it touches; *logic* checks its own state, ordering,
  failure paths and contradictions. It then drops the full round 3, since the second pass has taken that second
  look. In an A/B replay it found 5 of 9 blockers that past round 1s had missed (one pass: 3), at the same wall time
  but 1.6–2.3× round 1's tokens. Suggest it for a high-stakes design doc or plan; don't use it by default.
- One blocking bar for every round: a concrete failure in normal use, or a broken stated invariant. A fix causes a
  new blocker only when it breaks something concrete; an incomplete fix keeps its own item open instead.
- **Disagreements go to the user, once.** A blocker that keeps coming back is usually a design trade-off, not a
  bug. The script flags it as `DISPUTED`; the user decides, and `decide` makes the decision final for Codex.
- **Fix rules (yours).** These matter as much as the prompts:
  1. Spell every fix out completely. A vague fix ("add a guard", "handle the race") is what the next round probes.
  2. **Prefer cutting scope, stating a limit, or deferring to implementation over adding a new mechanism.** Each new
     mechanism is new surface for the next round.
  3. **Keep every fix consistent.** Most blockers a fix causes are "the new X contradicts §Y". Before `again`:
     - check every place a finding lists under "Keep consistent", and edit the ones inside the target under review;
     - search the target (grep) for the terms each fix changes (names, states, rules, numbers) and reconcile every
       hit;
     - re-read the whole plan or diff once for contradictions your edits introduced.
  4. **The loop edits only the target**, never a `--ref` document or another file. If the thing that is wrong is
     another file, leave the finding open and ask the user whether to decline it or to correct that file as a
     separate change with its own review. A decline then carries the user's reason.

## 1. Pick the type and scope

| The user wants a review of… | Command |
|---|---|
| an implementation plan (incl. one you just wrote in plan mode) | `codex-review plan --doc <plan.md>` |
| a design doc, or changes to one; a UI HANDOFF doc | `codex-review design --doc <doc.md> [--since <rev>]` (`--since` frames round 1; follow-ups review each round's delta) |
| uncommitted changes (default for code) | `codex-review code` |
| staged changes / this branch / some files | `codex-review code --staged` / `--branch [BASE]` / `--files P…` |
| the last commit / a range (single round) | `codex-review code --last-commit` / `--range A..B` |

- **Run it from the project's root.** A plan outside the repo (e.g. in `~/.claude/plans`) is reviewed against the
  repo you run it from: its rules, and the files the plan names.
- **Pass what the work must agree with as `--ref`**: the parent design, the spec, the design a plan carries out.
  Round 1 checks the target against them; follow-ups get their paths to verify fixes.
- Generated UI mocks (`.html`) are never sent: pass only the handwritten HANDOFF doc. The script refuses `.html` for
  `design`.
- Add `--focus "…"` for the user's specific worry.
- Add `--preset security|architecture|api|test` for a focus area.
- Add `--level "…"` to set strictness (e.g. "dev tool: only normal use matters").
- Add `--max-rounds N` when the user names a cap. The default is 5. You never raise the cap yourself; only the user
  can, by asking for more rounds (see "Extra rounds" in §4).
- Add `--passes 2` when the user asks for it, or agrees to it for a high-stakes doc (the default is 1). With two
  passes, `--budget` is the contracts pass's (default 6) and the logic pass gets a third of it.
- Add `--full-rounds LIST` only when asked. The default is `1,3` with one pass and `1` with two; `--full-rounds 1`
  means no extra full round.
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
- `DISPUTED`;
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
3. `DISPUTED` is not `none`: a blocker stayed open through two checks, or Codex rejected your decline. **Don't
   argue another round.** Ask the user (AskUserQuestion), putting both positions from the report's "Disputed"
   section side by side: Codex's objection and last check, and the author's position with your evidence. Then:
   - **the user accepts the trade-off**: run `codex-review decide <REVIEW_ID> <ID> --reason "<their reason>"`.
     The finding stops blocking, no Codex round runs, and every later round is told the decision is final and
     never to raise it again in any wording. Don't send it in the response file. Also run `decide` when the cap
     was reached: it can turn the verdict into `APPROVE` without another round;
   - **the user sides with Codex**: fix exactly what the last check says, and go on to step 5.
4. `CHAIN` is not `none`: a blocker came from a fix (`R4-1<-R1-1`, or longer). **The chain rule:** don't patch the
   newest symptom. Rework that area at its root, so the rule is stated once, in one place, and the other sections
   refer to it. Say that you did, then go on to step 5 with the rounds that are left. Stop for the user only when the
   only fix is a scope cut, since scope cuts are the user's call.
5. Otherwise:
   - fold the fixes in, following the fix rules;
   - write a response file with one line per open finding:
     ```
     R1-2: fixed: <one line: what changed and where>
     R1-3: declined: <why it doesn't meet the blocking bar, or why it's out of scope>
     R1-4: deferred: <where it will be handled, e.g. the phase plan>
     ```
   - with `--passes 2`, a problem both round-1 passes reported under two IDs is fixed once and answered for both
     (`R1-5: fixed: same change as R1-2`);
   - run `codex-review again <REVIEW_ID> --response <file>`. Put the response file in the scratchpad, not the repo.
     In plan mode, where only the plan file may be edited, put the response lines in the plan's `## Plan reviews`
     section and pass the plan itself as `--response`: the script strips that section from what it sends.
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
4. The cap check still comes first: if it ends with exit 5 again, stop and report as in step 2. If `CHAIN` is not
   `none` and rounds the user authorised are left, apply the dispute and chain rules (§4 steps 3–4) before the
   next one.

## 5. Report

For each round, report the verdict, the number of new blockers, the tokens and the time. Say when it was an extra
round, and, with two passes, which pass found each round-1 blocker. At the end, report the final verdict, the open
IDs and the non-blocking (deferred) findings. `codex-review status <ID>` prints the per-round table and totals, and
warns when the target changed after the reviewed snapshot. For plans, add these to the plan's `## Plan reviews`
section (the script strips that section from what it sends), only when you are authorised to edit the plan.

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
