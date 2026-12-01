# Review type: implementation plan

The document below is an implementation plan that someone is about to execute in this repository. Check it against
the real code, in priority order:

1. **Correctness against the code**: the files, functions, types, routes and commands it names exist and behave as
   it assumes. A step that would fail, or a change that would break an existing caller, is a finding.
2. **Invariants**: does any step break a rule the repository states (in its CLAUDE.md, AGENTS.md or design docs)
   or that the plan itself states?
3. **Completeness**: missing steps that execution would get stuck on (a migration, a config, a caller to update, a
   test to change).
4. **Order and dependencies**: anything used before it exists, or a rollout order that breaks a running system.
5. **Verification**: would the tests and checks it lists actually catch a broken implementation?
6. **Internal consistency**: two sections that contradict each other.

The plan's level is an implementation plan: details that code review will settle are non-blocking unless the plan
states them wrongly.
