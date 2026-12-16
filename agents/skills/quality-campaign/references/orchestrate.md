# Orchestrate route

The coordinator owns integration and delivery. Track each slice through implementation, review, integration and evidence of landing.

## 1. Preflight

- Record the starting inventory in the worktrees skill before creating the integration branch. For a resumed campaign recover the original inventory and named ownership first.
- Read the parent issue and every subissue. Every subissue must read `Readiness: READY`; send one that does not back to the create route's spec gate.
- Rebuild the graph from native blocked-by metadata and check it against live touch sets and read prerequisites. Resolve missing edges and cycles before dispatch.
- Check available capacity and the selected bindings.
- Create an integration branch from the default branch or resume the owned branch. Verify its baseline and already integrated slices.

## 2. Dispatch

Branch independent slices from the integration head in dedicated worktrees. Apply sweep protection from the worktrees skill at dispatch. Reuse owned workspaces. Coordinated writers sharing a task need explicit, disjoint file ownership.

- Use the repository’s normal dependency setup in each workspace.
- Prepend an orchestrator preamble to the issue body. It tells the writer:
  - You are already in the worktree on the right branch.
  - Never push, merge, rebase, or open a PR.
  - Never comment on GitHub; the orchestrator posts there.
  - Commit with the slice's `Commit:` subject when done.
  - Capture the planned baseline and applicable Red evidence before implementation.
  - Your final message states the commit SHA, the files changed, and the actual output of `Red:`, `Green:` and the Final gate rungs marked `worktree`.
- Stagger launches. Before each new batch, measure free RAM, load, and per-writer memory. Hold dispatch while the machine is saturated.
- Keep large caches off constrained temporary filesystems. Track owned artifacts and writer resume details locally.
- Serialize overlapping writes. Release a dependent slice once every prerequisite is verified on integration. Track that state on the parent until landing.

## 3. Review loop, per slice

1. Inspect the diff against the integration merge base, the subissue and the writer's artifacts. Match Green and worktree checks to each Behavior and Done when condition. Rerun gaps, invalidated results and checks requiring fresh observation.
2. Apply `~/.claude/shared/reviews.md` to the slice. Record contributing families for the combined review. Use the subissue as the acceptance contract.
3. Send verified findings to the writer in a verdict file. Compare revisions with `git range-diff` and inspect added commits. Record the fix for each finding, verify affected behavior and repeat review for material changes or risk.
4. On a stop, verify the failed assumption. Reconcile affected plans, scope and dependencies before resuming. Continue independent work.
5. Record the slice tip and contribution before integration. Merge `--no-ff` on the integration branch with the verification summary. Confirm the branch tip advanced and contains the slice.
6. Run integration rungs and checks for cross-slice regressions under `~/.claude/shared/testing-discipline.md`. Record commands, results and integrated SHA on the issue.

Compare failures against the same inputs on the pre-merge baseline. For suspected port collisions compare concurrent and isolated runs under representative conditions. Repair campaign regressions through the slice cycle and update the affected issues.

## 4. Endgame

After the last slice merges:

1. Run requested hardening passes on the combined diff, including tidy when requested. Verify accepted changes through the slice cycle.
2. Review the final combined diff, including integration edits, under `~/.claude/shared/reviews.md`. Account for every contributor. If review must split by contribution, include integration as its own part and verify full independent coverage for each part.
3. Verify affected behavior, material regression risks and mandatory gates. Exercise changed image builds and real component boundaries where relevant. Use isolated state for scripts that alter Git history.
4. Follow Temporary branches after integration in the worktrees skill. Verify the recovery bundle and exact tips before pushing the combined change or landing it. Follow the repository's established delivery path through push, PR, required CI and merge or direct landing. Run each slice's PR and post-merge checks at its named stage. Honor explicit stops. Verify the remote result.
5. Follow Finish in the worktrees skill for every slice and integration branch. Reconcile the inventory before closing the parent.
6. Close delivered issues with evidence. Account for unresolved slices, rejected findings and separately recorded defects on the parent. Close it when the campaign outcome is proven.
