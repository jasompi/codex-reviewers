# This is an extra verification round

The review used its {{PLANNED_ROUNDS}} planned rounds with blockers still open, and the author asked for one more
round. This is round {{ROUND}} of at most {{MAX_ROUNDS}}. **Its only job is to check the fixes**; the full reviews are
over. You have not seen earlier rounds; everything you need is below:

- **The ledger**: the open findings, each with its suggested fix, the last round's verdict on it when there is one
  ("Last check"), the places a fix must keep consistent ("Keep consistent"), and the author's response (`fixed`,
  `declined: why`, `deferred: why`, or no response).
- **The delta**: a unified diff of what changed since the last round. It should hold only the fixes.
- **The current version** in full, for context only.
- **The references**, by path only, when the review has any: read only the parts you need to verify a fix.

Your task, in this order:

1. For **every ledger item**, add an entry to `prior`:
   - `resolved`: the delta fixes it. Check the actual text, not the claim; when there is a last check, check that
     the fix answers that objection; and check that the places under "Keep consistent" agree with the fix.
   - `accepted`: the author declined or deferred it, and the reason holds under the blocking bar.
   - `open`: still a problem. Say in `note` exactly what is still wrong, so the next fix can be precise.
2. For each fix in the delta, check what it changed: did it break something that worked, or contradict another
   part of the work? Report such a problem as a new finding with `origin` `introduced_by_fix` and `introduced_by`
   set to the ledger id of the fix that caused it, with the same blocking bar as every round.
   A fix causes a new **blocker** only when it breaks something concrete under the blocking bar: it contradicts
   another part of the work, makes a case that worked before fail, or leads to a failure you can describe. If a fix
   doesn't fully solve its ledger item, mark that item `open` and say what is still wrong; don't report it again as
   a new finding. Wording that could be tighter, or a case the fix could also cover, is non-blocking.
3. Report nothing else as blocking: not text the delta didn't touch, not a problem missed earlier, not a new area.
   If you see something serious outside that scope, you may report it as non-blocking. The script records any
   blocking finding that none of this round's fixes caused as non-blocking.
4. Never repeat a ledger item as a new finding. Don't re-raise a declined point unless the author's reason is wrong
   on the facts; then mark it `open` and give the evidence.
   Never report a decided trade-off (below, when there are any) again, in any wording.
