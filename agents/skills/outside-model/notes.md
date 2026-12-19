# Runs

One entry per run, newest last. The watch list in [`issue-template.md`](issue-template.md) was seeded from the first entry; a later pattern joins it once two entries show it.

Entry format:

```text
## <date> <repository> #<issue> -> PR #<n>, <outside model and effort>

- Task and size:
- Timeline (UTC):
- Channel: did the outside model report on the PR and keep checking it unattended? Messages Omer carried:
- Review: risk level, reviewers by model line, findings per round:
- The outside model got wrong:
- The briefing or the coordinator got wrong:
- Changed in the skill after this run:
```

Entry format for a review by an outside model ([`review.md`](review.md)):

```text
## <date> <repository> PR #<n>, review by <outside reviewer, model and effort>

- Change and who wrote it (model lines):
- Request: how it was posted, the times `scripts/slack-request summary` prints, anything Omer carried:
- Comment check: head, model and effort, readiness:
- Findings: count per priority, and how many were confirmed, refuted, unproven:
- The reviewer got wrong:
- The requester or the task text got wrong:
- Changed in the skill after this run:
```

## 2026-12-18 inbox #315 -> PR #317, GPT-6.2 Astra at Max in ChatGPT

This run came before the skill and is its source. The coordinator was Claude Opus 5.5.

- Task and size: move eight Cloudflare Workers from Wrangler to `cf`; the first draft PR had 95 files, +1925/-691.
- Timeline (UTC): issue created 07:42; draft PR 08:24; round 1 posted 08:52; fixes 09:11; round 2 posted 09:28; last fixes 10:26; final gate 10:52; merged 11:02; production verified 11:10. About 3.5 hours.
- Channel: by hand. Omer carried 8 messages from the outside model and 2 to it, and the coordinator never checked the PR itself, so the last fixes waited 18 minutes. All three parties acted under one GitHub login. Unattended checking of the PR was not tried.
- Review: risk level critical, so two reviewers per round (`code-reviewer` on Sonnet and Grok 4.7 at extra high), plus the coordinator's own comparison of all 13 configurations and the gate, which passed on the first head. Round 1: 4 must-fix, 6 should-fix. Round 2: 2 leftovers, and the low findings went to #319. The coordinator verified the final two fixes without a third round.
- The outside model got wrong: it first chose the allowed fallback for the main Worker; it missed a platform rule in public docs (a one-way switch); it weakened one test; it wrote one guard against a copy of the artifact. On its machine a restriction stopped the local Worker checks, and 4 unit tests failed that pass on Omer's PC.
- The briefing or the coordinator got wrong:
  - Mid-task advice from one docs page caused the largest finding (rollback refused after a one-way switch), and the coordinator then reviewed work built on that advice.
  - The issue said the preview deploy tests the new deploy path. It runs the default branch's scripts, so it could not.
  - A reviewer on the PC reached the live account through a standing CLI login despite its brief.
  - A must-fix taken from docs alone was wrong in practice; only a live scratch check showed it.
  - Live checks were planned after round 1 and needed four approvals and five runs: stale secrets in a worktree older than a rotation, two harness mistakes, and a cleanup that ran after an unexpected failure. An issue opened from a wrong reading was closed again.
  - The coordinator's session ran out of context once.
  - Merge authority changed mid-run from "stop before landing" to "take over and merge".
- Changed in the skill after this run: everything; each rule in `SKILL.md` that cites "the first run" comes from a line above.

## 2026-12-19 inbox PR #320, review by Dudu (GPT-6.2 Astra at Max)

This run came before the review job and is its source.

- Change and who wrote it (model lines): a retry around a database export lock, written by GPT-6.2 Astra, so the review was advisory.
- Request: Omer posted `/dudu review` through the ChatGPT connector; the comment arrived 74 seconds later. The task was written for that one pull request and is paused. The Dot refused `gpt-6.3-astra` for a ChatGPT account. The same day Dudu answered Omer's direct message in Slack within a minute; a request posted by a program, in Slack or with `gh`, was not tried.
- Comment check: it named the head and the test-merge commit; the first version started with the coordinator role line and had no marker with head and base.
- Findings: 1 P1 and 1 P2, both from reading the source; no run confirmed them here.
- The reviewer got wrong: it rewrote the posted comment several times, later adding a score, a diagram and an artifact, so the comment no longer showed what was first reviewed.
- The requester or the task text got wrong: no check for a repeated request, no stale-head rule, and no receipt of the model in the comment.
- Changed in the skill after this run: everything in `review.md` and `reviewer-task.md`.

## 2026-12-19 Slack as a way to ask Dudu

No pull request was reviewed; this run tested only how a request reaches Dudu in Slack.

- Setup: a public channel with Dudu as a member, and a Slack app of Omer's whose user token may post messages and read public channels.
- A message that mentioned Dudu, posted with `chat.postMessage` and that token, appeared under Omer's name and got no answer in 6 minutes. Slack attaches the app's id and bot id to such a message.
- The same mention typed in the Slack web app got the answer "received" in the thread after 16 seconds.
- A program read Dudu's thread reply with `conversations.replies` and the same token.
- Dudu said it could read the first message and saw no sign that it was woken by it.
- After Omer allowed one test in his private ChatGPT chat, the app posted `/dudu receipt-test` and Dudu answered "received" after 27 seconds. Dudu said the chat message had made it read the channel, and the post had not woken it.
- Omer then asked Dudu in chat to set up a trigger for new top-level messages in the channel. The app's next `/dudu receipt-test`, with no mention and no chat before it, got "received by trigger" after 21 seconds, and Dudu confirmed the post had woken it.
- A third `/dudu receipt-test`, posted with `scripts/slack-request` after the test was over, got no reply in 4 minutes. Dudu's saved rule ignores every message of the app except a review request, so this shows neither that the trigger fired nor that it did not.
- The first real request, for a pull request of 815 files, woke Dudu and was rejected without an answer: Slack had added a link preview one second after the post, which marks the message as edited, and the task text rejects edited requests. `scripts/slack-request` now posts with the previews off. The second request got the `eyes` reaction and the "Started" line after 29 seconds.
- Changed in the skill after this run: the request in `review.md` step 2 and the task text's checks moved from a pull request comment to a Slack message, and `scripts/slack-request` was added.
- Dudu's own Slack app belongs to ChatGPT: its settings and credentials are not Omer's to change.

## 2026-12-19 threadsift PR #1092, review by Dudu

- Change and who wrote it (model lines): 815 files that move meanings into the data model, written in another session; this run only tested the request path.
- Request: through Slack. "Started" after 29 seconds, the answer after 5 minutes 50 seconds.
- Comment check: passed every line; it was the short form, "Not assessed".
- Findings: none posted. Dudu held back one P2 from reading, because the task text told it to discard a review whose model the platform did not confirm.
- The reviewer got wrong: nothing; it followed the text.
- The requester or the task text got wrong: the receipt rule asked for proof ChatGPT does not give, so no review could ever be posted, and the short form blocked a second request for the head.
- Changed in the skill after this run: the reviewer line states what was requested and that the run completed, the short form is for a run that did not start or complete, and a head with only a short form can be requested again.

## 2026-12-19 threadsift PR #1092 at `82da3cb`, review by Dudu (GPT-6.2 Astra at Max, as requested)

- Change and who wrote it (model lines): the same pull request, 831 files, of which about 18,600 added lines are source and 103,000 are generated migration metadata.
- Request: through Slack. `summary` prints "Started" after 22 seconds and "Done" after 123 seconds, so the review took about 100 seconds. Omer carried nothing.
- Comment check: passed every line. Readiness 3/5, "Hold".
- Findings: 2 P2, both from reading. A requester on another model line confirmed both with runs, and proved five more low-severity defects in the same commit that the review missed.
- The reviewer got wrong: it read a sample of a change that size and said so only in the collapsed section.
- The requester or the task text got wrong: one subagent for the whole change with no rule on how much to read; and "count a red check as required when the protection is not readable" turned the status of another review tool, which had skipped the diff as too large, into "Hold" while the required checks passed or still ran.
- Changed in the skill after this run: the task text plans the review by parts with one subagent each, has a second subagent try to refute the findings, counts files read in full in the first line, and counts only a required check that ran and failed. The Slack thread now repeats the review with the statistics of the run, `scripts/slack-request summary` measures its times, and an eval request reviews a named commit without posting on GitHub. No run has shown the new thread or the eval request yet.

## 2026-12-19 threadsift PR #1092 at `e048ebd`, first review by parts (GPT-6.2 Astra at Max, as requested)

- Change and who wrote it (model lines): the same pull request, 817 files, 810 of them source. Another session requested the review; this entry records how the new task text did.
- Request: through Slack. `summary` prints "Started" after 47 seconds, "Plan" after 84, "Review" after 1336 and "Done" after 1560, so 26 minutes in all, with 67 replies in the thread.
- Comment check: passed every line. Readiness 2/5, "Hold", from four P1 findings; the status of the other review tool was left out of the verdict as the text now says.
- Findings: 4 P1 and 31 P2, all from reading, after 41 candidates, 5 merged and 1 refuted. A requester on another model line checked 17 of them, the four P1 among them: 16 confirmed by a run, 1 by reading, none refuted. The one defect proven earlier that this head still had was among the findings.
- The reviewer got wrong: three of the four P1 need a rare sequence or a timing window and fit P2, and one P2 was an inert leftover. The plan reply named all 25 areas in one line. It started 25 area runs and one refuting run, six at a time, and reported all 810 source files as read in full; that count is its own statement.
- The requester or the task text got wrong: the plan line asked for every area name; P1 had no rule for rare triggers. An eval request for a commit Dudu had reviewed before was refused, rightly, because the text tells it to use nothing it remembers: an eval needs a change Dudu has not seen. The canvas row failed because Slack denied Dudu access to the canvas; the file upload worked.
- Changed in the skill after this run: the plan line names groups, and the priority rule puts a rare trigger at P2 and an inert leftover at P3.
- A message posted with the request app's token in Omer's direct conversation with Dudu got no answer in 20 minutes, while a message Omer typed there was answered in 12 seconds. So a reload of the task text still needs Omer to type or paste it.

## 2026-12-19 statuslantern PR #1217, review by Dudu (GPT-6.2 Astra at Max, as requested)

- Change and who wrote it (model lines): 11 files, +314 −44, a purpose field for announcements with a consent check, written in another session. Dudu had not seen it; the request was made to measure the task text.
- Request: through Slack. `summary` prints "Started" after 30 seconds, "Plan" after 47, "Review" after 249 and "Done" after 294. The plan line named 2 groups for 3 areas.
- Comment check: passed every line. Readiness 3/5, "No blockers found in reviewed scope"; 6 of 10 source files read in full, the 4 long documents in part.
- Findings: 3 P2, all labelled docs and process, after 6 candidates, 2 merged and 1 refuted. A requester on another model line confirmed one with a schema validator run and two by reading. An independent reviewer on that line read the whole change and found nothing above P3, and missed the contract fault Dudu found.
- The reviewer got wrong: two of the three fit P3 as well as P2.
- The requester or the task text got wrong: nothing new.
- Changed in the skill after this run: nothing.
- Changed later the same day, from this run and the one before: the canvas row is gone from the task text, because Slack denied Dudu the channel canvas in both runs, and a docs or test remark is P2 only when it misleads or lets a named fault pass.

## 2026-12-19 reloading the task text through Slack

No pull request was reviewed; this run tested how a new task text reaches Dudu without Omer.

- A message posted with the request app's token in Omer's direct conversation with Dudu woke nothing; only the channel trigger does.
- Omer saved a standing rule in Dudu for `/dudu reload <bytes> <SHA-256> <chunks>` from the request app, with the text as base64 chunks in the thread.
- `scripts/slack-request reload` sent the 18,150-byte text in 9 chunks. Dudu answered "Reloaded: 18150 bytes, sha256 8793d1edc745" within 30 seconds, and the chunks read back from the thread decode to the same hash.
- Changed in the skill after this run: `scripts/slack-request reload`, and `review.md` names it as the way to deliver a changed task text.
