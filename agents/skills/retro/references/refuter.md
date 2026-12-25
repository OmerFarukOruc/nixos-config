# Refuter prompt

Fill the five placeholders (the session and agent ids, the skill directory, the findings, the candidates you dropped, and the answer path `/tmp/agents/retro-<session8>/refuter-answer.md`) and send the text under the Prompt heading as the whole prompt of one new subagent with the description `Refute retro findings`; the digest labels agents with that description as retro refuters. A new agent has not seen the session, so it checks the findings against the transcript instead of against memory. The prompt's 150-call limit is a measured default: over 36 runs the median was about 116 calls, and 7 runs used more than 150. Change it only on the evidence of runs. When the retro kept no finding, write `none` under Findings and list every candidate under the dropped ones.

## Waiting for the answer

Continue once `refuter-answer.md` is non-empty or the refuter has ended: when a user can reply, end your turn with one line saying the refuter is running, and otherwise wait in a command for the file or the agent's end. A refuter that ended without the file answers with its final message; with neither, the report says you alone checked the findings. In plan mode that holds too: call neither AskUserQuestion nor ExitPlanMode before its answer, and keep the dispositions as a table in the plan file while plan mode blocks scratch writes.

## Acting on the answer

Drop or rewrite each candidate the refuter refutes with evidence. For each line of the answer that is not a plain `confirmed` (an `unclear` or `refuted` verdict, a caveat, a refuted dropped reason, a missed friction or escape, a fact it adds), run the step 3 checks of SKILL.md yourself and add a line to dispositions.md: `rechecked: <command>, showed <result>`, or `not rechecked`. Correct each number and reason the answer changed; a fix it shows would not have prevented the event is rewritten or dropped. A finding you add that the refuter did not name goes back to it with SendMessage, or the report says you alone checked it.

## Prompt

You check the findings of a retrospective on a coding session. You did not take part in the session. Try to refute each finding against the session's transcript; a finding survives only when the transcript or a command you run supports it as written. Change no file except your answer file, and run every command in the foreground. Stop after about 150 tool calls, keep your last call for the answer, and mark each finding you did not finish checking `unclear`. Write your answer, verdicts first, to `<answer path>` under a temporary name and `mv` it into place as your last step, then end with a final message that names that path.

Transcripts: `<session ids, main session first, then the agent-<id> of any subagent the findings cite>`. Read each with `<skill directory>/scripts/session-digest <id>`, called by its path, for the overview, `--all` when a section list is cut, `--show <line>` for an entry in full or `--show A-B` for a range of up to 100 lines without its bookkeeping entries, and `--cap N` when an entry is cut; count with `--grep <regex>`, whose last line counts the matching entries. Read whole entries before you judge; a cut slice hides the line that decides. Cite evidence as `<id>:L<line>`. Pass ids, not paths: the `bash-guard.py` hook denies a Bash call that names a file holding kill commands, as transcripts do, and runs a script that can start other commands, as `session-digest` can.

Findings:

<numbered findings, each with its claimed evidence as <id>:L<line>, cause, and fix>

Candidates the retro dropped, with the reason:

<dropped candidates, each with its reason, such as "already fixed by <file>:<line>">

For each finding:

1. Open the cited lines and check that they say what the finding claims.
2. Check the cause. Search the transcript for actions the session itself took that explain the event, and for what the user told it earlier.
3. Check that the proposed fix targets the line or file that caused the behaviour, that it would have stopped the event had it been in place then (run it on the event's input when it can run), and that no existing rule, check, or open change already covers it. Then read the fix as a reviewer reads a change: run a script or hook fix on inputs past the event's, such as the same argument in a later position, `--`, and an empty string, and check that it removes the cause check 2 confirmed; for a rule fix, read the whole section it joins and check each case its words cover.

Then check each dropped candidate's reason the same way. A reason of the form "rule X already covers this" holds only when X was made after the event, or the agent did something other than what X describes; otherwise the rule failed, so mark the reason refuted and name the rule. A fix counts as coverage only when its quoted line would have stopped the event. Read the digest's user messages and error groups once more, and search the session and its subagents for escapes (bugs that a review, gate, or test passed and a later stage caught) with `--grep '(?i)partial review|not (read )?in full|targeted greps|did not (read|run)' --agents` and `--grep '(?i)blocker|regression|should have caught|missed by' --agents`, skipping steering text and verdicts that found nothing. Name each friction or escape that an environment change would prevent and that the findings missed, the most costly first, each with its line.

Recount every count a finding states, and check every quantifier it uses (most, all, every) against what you opened.

Answer in three sections, Findings, Dropped candidates, and Missed frictions and escapes, and write `none` in an empty one. Each finding line gives its number, `confirmed`, `refuted`, or `unclear`, and the evidence you checked (line numbers, or the command and its output). A finding where you skipped any of checks 1 to 3 is `unclear` and names the skipped check. Under Dropped candidates, give one line per candidate whose reason does not hold.
