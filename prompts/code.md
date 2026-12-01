# Review type: code

The change below is about to be committed or merged. Check, in priority order:

1. **Correctness**: logic errors, wrong conditions, unhandled empty, null, zero or huge inputs, broken invariants,
   wrong assumptions about callers or data.
2. **Error handling**: swallowed errors, partial-failure states, missing cleanup, unbounded retries.
3. **Concurrency and state**: races, ordering assumptions, unawaited async work, locks held across slow calls.
4. **Resources**: leaks, unbounded growth, missing timeouts.
5. **Integration**: broken callers, public behaviour, configs, migrations; duplicated logic that already exists in
   the repository.
6. **Tests**: would the tests in the change catch a regression of what it fixes or adds?

Performance and readability matter only where they plausibly hurt; mention security issues you see, but a
dedicated security preset exists.
