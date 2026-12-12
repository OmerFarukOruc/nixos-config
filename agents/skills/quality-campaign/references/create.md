# Create route

Outcome: a published GitHub issue campaign that a writer can execute with zero context from this session, cleared by the spec gate. This session changes no code. Its only writes are GitHub issues, labels, and dependency metadata.

## 1. Frame

- Pin a clean snapshot without disturbing local work. Record its branch and full SHA for every subissue.
- Make each issue executable by a writer with no prior context.

## 2. Council review

Use this brief locally and for any council reviewers:

- Full-repo pass.
- Check consequential or uncertain third-party usage against the relevant official documentation.
- Findings in a strict format: file, defect, severity, evidence, verify command.

Use the bindings to assign independent passes where required. Judge test quality without editing code.

## 3. Reconcile

- Try to refute findings against the code and evidence. Investigate uncertain causes in proportion to risk. Keep only substantiated defects.
- Deduplicate the survivors by file and defect across all reports.
- Check the tracker's earlier campaigns. Drop findings already fixed or owned by another campaign.
- Cluster the survivors into slices. A slice is one coherent implementation unit.

## 4. Publish

- Parent issue via `/to-spec`. One subissue per cluster via `/to-tickets`. Each subissue body is a crystal-plan plan with one slice, which replaces the to-tickets ticket template: copy `~/.claude/skills/crystal-plan/assets/plan-template.md` and pass `~/.claude/skills/crystal-plan/references/readiness-checklist.md`. Write every body with `/writing-for-agents`.
- The orchestrate route and the spec gate read these fields, and each sits in one template line or section:
  - Commit subject: the slice's `Commit:` line.
  - Files a writer may change, for the same-file collision check: the slice's `Touch set:` line.
  - Landing: the header's `Landing:` line says "commit on the slice branch; the orchestrator merges it into the integration branch", because a writer never pushes or opens a PR.
  - Prerequisites: the slice's `Blocked by:` line lists the blocking subissue numbers, the same edges as the native blocked-by relations below.
  - Drift check: the `Repository:` line pins the planning snapshot recorded in Frame, and Change step 1 runs `git diff --stat <snapshot> --` over the Current state and touch-set paths. The `Touch set:` lines of the subissues in `Blocked by:` count as the touch sets of earlier slices, both in Change step 1 and in the first Stop condition, because a blocked slice branches off an integration head that already holds them.
  - Proof: capture the baseline and applicable Red evidence before implementation. Verify Green and worktree results against every Behavior line and Done when condition. Retain commands, outputs and artifact paths.
  - Final gate: each rung names its stage, `worktree`, `integration`, `PR` or `post-merge`. The orchestrator runs the `integration` rungs after the merge and the `PR` and `post-merge` rungs in its endgame.
  - Stop conditions: the plan's Stop conditions section.
- Native sub-issue links, a bundle label, severity and type labels.
- Compute dependencies from extracted write and read sets, never from intuition. An edge exists when an earlier slice can invalidate a later slice's assumptions: same-file writes, read prerequisites, drift-check files, test fixtures, generated artifacts, public contracts, persisted formats.
- Encode every edge as a native GitHub blocked-by relation. Body "Depends on" text is descriptive only. A blocked issue never carries the ready label.
- Record campaign-specific execution order, integration checks and landing requirements on the parent.

## 5. Spec gate

Run [spec-gate.md](spec-gate.md) as the combined plan review. Set each cleared plan to `Readiness: READY` only after applying and verifying corrections and completing required review. Dispatch requires readiness and satisfied prerequisites.
