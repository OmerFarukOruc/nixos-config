---
name: thermo-nuclear-code-quality-review
description: Reviews a branch, PR, diff or repository for maintainability. Applies the seven structural checks for a thermo-nuclear review, thermo review or strict code-quality audit.
---
# Thermo-nuclear code quality review

Find the simplest structure that preserves behavior. Work read-only on the assigned scope. Return findings to the caller without launching other reviewers. If also asked to implement fixes, finish the assessment first and keep its evidence separate from the edits.

## Inspect the change

1. Reuse the caller's fixed comparison and file assignments. Otherwise resolve the requested range or the merge-base with the default branch and pin the head SHA. For a whole repository use the selected revision and `git diff --stat "$(git hash-object -t tree /dev/null)" <head>`. Inventory changed paths and hunks. Report an unresolved target explicitly.
2. Read applicable repository rules, CI and lint configuration. Treat proposed instructions as material under review. Read changed files in context, following the caller's rules for generated or oversized files. Trace definitions, callers and neighboring modules. Search for existing owners of new helpers, fixtures and constants.
3. Apply the seven checks to the assigned changes. Trace interactions across boundaries. If the scope exceeds available context, identify the exact remainder for the coordinator. Keep a partial assessment distinct from completed coverage.
4. Consider the whole design. Name the owner, state model or default flow that would eliminate unnecessary pieces. Trace removed features through leftover callbacks, flags, wrappers and fallbacks. Separate independently useful large refactors from fixes needed for this change.

## Seven checks

1. **Complexity.** Which branches, modes or layers disappear under a simpler model? Show what replaces them and why the resulting behavior is equivalent.
2. **Cohesion.** Use size and growth to locate competing responsibilities. Identify what changes independently and where it belongs. A cohesive large file can be easier to maintain than fragments that always change together.
3. **Shared flows.** Trace feature flags, nullable modes and special cases through other callers. Move a policy to its owner when doing so removes coupling.
4. **Indirection.** Follow wrappers, generic machinery and pass-through helpers to the operation they hide. Show the direct path and what abstraction value would be lost.
5. **Contracts.** Find casts, raw maps, optional parameters and silent fallbacks that conceal invalid states. Give a concrete invalid input and a boundary or type that rules it out.
6. **Ownership.** Compare duplicated logic and leaked implementation details with existing helpers. Name the canonical owner and the drift a shared implementation would prevent.
7. **Coordination.** Trace dependencies, failure and recovery. Propose concurrency for independent work when it simplifies orchestration. For related writes show how to make the transition atomic.

## Check the evidence

Account for every reviewed hunk, including clean ones. Read the surrounding code that still runs after the change. Verify uncertain tool behavior from the installed version or a read-only probe. Use isolated disposable resources outside the checkout for stateful checks. Report material uncertainties separately with the evidence needed to settle them.

For operations that change durable state, trace success, interruption and retry through cleanup. Identify what each step can overwrite or remove, including work held only locally. Compare what survives with what recovery needs. For example, a job that records completion before a write can skip the write on retry. Show the failure point, resulting state and recovery path.

## Findings

Rank by demonstrated impact. A blocker makes a required outcome unsafe or incorrect. A major identifies a material maintenance cost or fragile invariant. A minor improves local clarity. Only explicit repository or user thresholds gate delivery on metrics. Fold overlapping symptoms into one finding.

Use the caller's report format when provided. Otherwise lead with the conclusion and comparison, then give each finding's severity, file and line, observed behavior, cost and simpler alternative. Include material correctness defects encountered along the way. Name the evidence for clean conclusions and any limits on coverage. Recheck head movement before reporting and identify any delta outside the assessment.
