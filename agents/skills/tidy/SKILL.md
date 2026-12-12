---
name: tidy
description: Cleans up changed code without changing behavior. Use for tidy, simplification, post-implementation cleanup or pre-PR polish.
---

# Tidy

Improve reuse, simplicity, efficiency and the design of the affected subsystem while preserving behavior.

## Phase 0: Gather The Diff

Run `git diff @{upstream}...HEAD` (or `git diff main...HEAD` / `git diff HEAD~1` if there is no upstream) to get the unified diff under review. If there are uncommitted changes, or the range diff is empty, also run `git diff HEAD` and include the working-tree changes in scope. The review often runs before the commit.

If a PR number, branch name, file path, or focus was passed as an argument, review that target instead. Treat this diff as the review scope.

## Phase 1: Review

Run the four passes locally. Delegate selected angles when that improves quality, speed or context within available capacity. Supply the diff command, changed files and angle.

Trace causes into related code. For each finding record:

- `file`
- `line`
- `summary`
- `cost`: what is duplicated, wasted, or harder to maintain

### Reuse

Flag new code that re-implements something the codebase already has. Search shared/utility modules and files adjacent to the change, and name the existing helper to call instead.

### Simplification

Flag unnecessary complexity the diff adds: redundant or derivable state, copy-paste with slight variation, deep nesting, or dead code left behind. Name the simpler form that does the same job.

### Efficiency

Flag wasted work the diff introduces: redundant computation or repeated I/O, independent operations run sequentially, blocking work added to startup or hot paths.

Check whether long-lived closures retain large values they no longer need. Name the retained data and a cheaper alternative.

### Altitude

Check that each change is implemented at the right depth, not as a fragile bandaid. Special cases layered on shared infrastructure are a sign the fix is not deep enough. Prefer generalizing the underlying mechanism over adding special cases.

## Phase 2: Apply The Fixes

Deduplicate by mechanism. Fix confirmed causes in scope. Keep independently useful substantial refactors separate and prioritize the requested outcome.

Exclude behavior changes and false positives. Record meaningful unrelated defects separately after checking for duplicates in an owned tracker, or keep a local record.

## Phase 3: Verify And Report

Follow `~/.claude/shared/testing-discipline.md` for affected behavior and regression risks. Apply `~/.claude/shared/reviews.md` to the resulting change. Cleanup passes do not replace required independent review.

Summarize the result, material exclusions and verification evidence. Respect the surrounding task’s delivery boundary.
