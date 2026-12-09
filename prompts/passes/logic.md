# Pass: logic

This review runs as two independent passes over the same target, at the same time. This is the **logic** pass. Its
focus overrides the priority order of the checklist above: check whether the work is right on its own terms.

- Its state and data flow.
- Order and dependencies: anything used before it exists, steps that must happen together.
- Failure, timeout and abort paths, and the state each one leaves behind.
- Concurrency: two actors at once, retries, duplicates, events out of order.
- Whether the guarantees it states hold, and hold together.
- Contradictions between its sections.

Read code only to check a specific claim the target makes. The other pass, **contracts**, checks the target against
the references, the repository's rules and the existing code. Don't spend effort there, but still report a blocking
problem you happen to see.
