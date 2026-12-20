# Task text changes

One entry per change to [`reviewer-task.md`](reviewer-task.md) or to the loop in [`SKILL.md`](SKILL.md), newest last, with the `scripts/dudu-review stats` rows behind it. The runs before the ledger existed, and what each changed, are in `git show 7ee5280:agents/skills/outside-model/notes.md`.

Entry format:

```text
## <date> <first 12 characters of the task text's SHA-256 after the reload>: <what changed>

- Pattern, and the pull requests that showed it:
- Stats row before:
- Change:
- Stats row after, once 2 or more reviews ran on the new text:
```

## 2026-12-19 f590bd7c16c2: one command, a fix review, and five replies in Slack

- Pattern, and the pull requests that showed it: an adversarial review of the MVP after threadsift #1092 and statuslantern #1217. The requester ran five manual steps and, in both reviews, never posted the coordinator comment of step 5; the threadsift thread held 67 replies; the eval request cannot work with a reviewer that remembers; the score followed mechanically from the counts; the CI rule came from one false "Hold"; no rule said when a fix push earns another review.
- Stats row before: none; the ledger starts with this change.
- Change: the review job moved from `outside-model` to this skill. `scripts/dudu-review` replaces `slack-request` and the manual steps: it pins the head, refuses locally, reuses a review or an open request, posts, waits on fixed time limits (5 min to "Started", 90 min to "Done") instead of reply counts, checks the "Done:" sender, the comment and the marker, posts the coordinator comment from an outcomes file, enforces the round rules (report first, a fixed P0 or P1, at most 3 reviews), fills and reloads the task text, and keeps the ledger. The task text drops the eval request, the score and caps table, merge risk, the CI reading, the test merge, the loading status, the per-area and per-finding replies, the "Run:" reply and the media paragraph; it adds the fix review, marker v2 with verdict and counts, "Refused:" for a declined request and one closing "Done:" for every accepted run.
- Reloads: f18f3cac9fd9 first, then f590bd7c16c2 after a review of the skill the same day split the P levels into bullets and replaced "nobody waits on a clock" with the requester's 90-minute wait. No review ran on the first text.
- Stats row after: open.

## 2026-12-20 d4c03e39350b: Dudu takes the review requests Omer types in Slack

- Pattern, and the pull requests that showed it: none; Omer asked for it after typing `/dudu review` for statuslantern #1209 in the Slack app. That message had no app or bot and a labelled link (`<url|label>`), so Dudu ignored it and the script did not see it.
- Stats row before: none; the ledger holds no report yet.
- Change: line 1 also accepts a message from the request user with neither an app nor a bot, and rejects one with only one of the two; line 2 accepts a labelled link; line 3 accepts a link to one of the pull request's tabs. The script's request scan matches the same messages, comparing links lowercased and without scheme, `www` or a tab suffix. Dudu refused the first reload because its standing rule allowed no change to the sender check; Omer changed the standing rule, which still requires the request app and bot for a reload, and the second reload loaded the text.
- Stats row after, once 2 or more reviews ran on the new text: open.
