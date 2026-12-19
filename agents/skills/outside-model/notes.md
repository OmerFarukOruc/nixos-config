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
