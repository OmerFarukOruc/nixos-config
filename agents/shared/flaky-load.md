# Reproduce a flaky test under load

Follow [testing discipline](testing-discipline.md) for paid-run approval, scratch state, resource ownership and fresh execution. Keep a read-only investigation within its authorized scope.

1. Capture the original failure signature, command, seed, order, preceding tests, worker count and environment. Replay that order with result caches off. Compare with the case alone to isolate leaked state.
2. Recreate representative gate load. Vary one condition at a time. Start concurrent copies only with independent resources and within host limits. Respect serial suites and gate locks. A new port collision is a separate finding unless it matches the failure under investigation.
3. If CPU contention is plausible, use bounded local load within available capacity. Check `nproc` and host quotas. Start load only once workers are running. Have one script wait for copies and stop its own load processes by verified PID on exit, error or interruption.
4. Link the failure to an observed mechanism. For example, trace a status update that precedes the write the assertion reads. Repeatedly compare conditions with and without the suspected trigger. Fix the wait, shared resource or producer when changes are authorized.
5. Repeat the original failing conditions on the fix. Choose repetition from the observed frequency, variability and consequence. Record attempts and failures before and after, order, copies, load and logs. Concurrent copies can fail together. A single green retry proves little. Reopen diagnosis on recurrence and report an unreproduced failure or uncertain cause as unconfirmed.

Quarantine only temporarily when authorized and necessary. Record the reason, exactly which behavior loses coverage, remaining checks and a concrete exit condition for re-enabling the test. Keep the skip visible in results and retain a way to run the case. Retries and longer sleeps do not establish a cause.
