# Pass: contracts

This review runs as two independent passes over the same target, at the same time. This is the **contracts** pass.
Its focus overrides the priority order of the checklist above: check whether the work fits what is outside it.

1. **The documents it must agree with**: the references below, if any, and the rules the repository states
   (CLAUDE.md, AGENTS.md, design docs, the project review rules above). Note each requirement or guarantee that
   applies to the target, then check that the target meets it and does not contradict it.
2. **The existing code it names or changes**: callers, types, schemas, routes, tests, migrations and configs. Check
   what must change along with it, and where the code behaves differently from what the target assumes.

Spend your command budget reading those. The other pass, **logic**, checks the target's own state, ordering, failure
paths and internal contradictions. Don't spend effort there, but still report a blocking problem you happen to see.
