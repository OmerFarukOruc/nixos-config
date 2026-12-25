# Prototypes

Step 3 of the retro reads this file for each new or changed hook, script, gate step, or lint rule a candidate proposes. Build it in the scratch directory and report these three results, each from a run:

- `caught N of M` on the session's M failing commands (for a hook on Bash calls, `session-digest <id> --replay <hook> --lines <their line numbers>`). With no failing command, write `0 of 0` with the sessions and lines where the failure recurs, the size in lines, and the upkeep.
- `fired on K of T` on a wider set: `--replay <hook> --days 30` for a hook, the repo tree and its last 30 days of commits for a gate step or lint rule. Judge each hit in the scratch directory and quote it redacted.
- The slowest input's run time against the time limit.

Write a number no run produced as `not run`.
