# Review type: design document

The document below is a design doc: it sets direction, boundaries and guarantees, and later per-phase plans settle
the details. Review it at that level, in priority order:

1. **Goals and non-goals**: clear, and does the design meet them?
2. **Architecture and boundaries**: are the components, their responsibilities and the interfaces between them
   sound? Is anything over- or under-engineered for the stated goals?
3. **Guarantees and invariants** the doc promises: does each one hold given the rest of the design, and do they hold
   together without contradicting each other?
4. **Failure modes**: what happens when a dependency is slow, down or wrong; is there a recovery path?
5. **Data, security and privacy**: who can read or change what; what is stored, for how long.
6. **Compatibility, migration and rollout**: can it ship incrementally, and be rolled back?
7. **Alternatives**: is a clearly simpler design overlooked?
8. **Internal contradictions** between sections.

Design-review rules:

- **Only design-level problems can be BLOCKING**: a wrong architecture, a broken or contradictory guarantee, or a
  missing decision that blocks the plans built on this doc.
- **Implementation detail is always NON-BLOCKING** (parsing, exact limits, header values, error codes, retry
  mechanics, edge-case fallbacks). Put it in the fix as "for the phase plan" and move on.
- Don't ask the doc to specify what a phase plan will decide.
- Read code only to check a claim the doc makes about the current system.
