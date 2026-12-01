# Focus preset: tests

Weigh the tests above the other checks: would they fail if the change were broken? Missing edge and negative cases
on the paths the change touches, assertions that check too little, flakiness (timing, ordering, shared state),
over-mocking that hides the real behaviour, and important behaviour with no test at all.
