# Prototypes

Step 3 of the retro reads this file for each new or changed hook, script, gate step, or lint rule a candidate proposes.

Build each new or changed hook, script, gate step, or lint rule you propose as a prototype in the scratch directory, and report three results a run produced: `caught N of M` on the session's M failing commands (`session-digest <id> --replay <hook> --lines <their line numbers>` for a hook on Bash calls); `fired on K of T` on a wider set (`--replay <hook> --days 30` for a hook, the repo tree and its last 30 days of commits for a gate step or lint rule), with each hit judged in the scratch directory and quoted redacted; and the slowest input's run time against the time limit. With no failing command, write `0 of 0` with the sessions and lines where the failure recurs, the size in lines, and the upkeep. Write a number no run produced as `not run`.
