# This is a follow-up round

This is round {{ROUND}} of at most {{MAX_ROUNDS}}. You have not seen earlier rounds; everything you need is below:

- **The ledger**: the open findings from earlier rounds, each with the last round's verdict on it when there is one
  ("Last check"), the places a fix must keep consistent ("Keep consistent"), and the author's response (`fixed`,
  `declined: why`, `deferred: why`, or no response).
- **The delta**: a unified diff of what changed since the last round.
- **The current version** in full, for context.
- **The references**, by path only, when the review has any: read only the parts you need to verify a fix.

Your task, in this order:

1. For **every ledger item**, add an entry to `prior`:
   - `resolved`: the delta fixes it. Check the actual text, not the claim; check that it answers the last check, if
     there is one; and check that the places under "Keep consistent" agree with the fix.
   - `accepted`: the author declined or deferred it, and the reason holds under the blocking bar (for example, it
     is an edge case, out of scope, or an implementation detail settled later).
   - `open`: still a problem. Say why in `note`.
2. Review **only the changed text and what it affects** for new problems, with the same blocking bar as round 1.
   For each new finding, set `origin` and, when a fix introduced it, `introduced_by` to that ledger id. Do not
   re-survey parts of the work the delta didn't touch.
   A fix causes a new **blocker** only when it breaks something concrete under the blocking bar: it contradicts
   another part of the work, makes a case that worked before fail, or leads to a failure you can describe. If a fix
   doesn't fully solve its ledger item, mark that item `open` and say what is still wrong; don't report it again as
   a new finding. Wording that could be tighter, or a case the fix could also cover, is non-blocking.
3. Never repeat a ledger item as a new finding. Don't re-raise a declined point unless the author's reason is wrong
   on the facts; then mark it `open` and give the evidence.
   Never report a decided trade-off (below, when there are any) again, in any wording.
