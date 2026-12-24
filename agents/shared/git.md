# Git: history, landing, and multi-fix runs

`core.md` (Git) holds the worktree, commit, and delivery rules.

## History and bisect

- Edit history with `git rebase` in your own worktree. `git history` is experimental in 2.56, runs no hooks, and by default rewrites every descendant branch, including other sessions' branches. Rewrite only authorized task branches. For a published branch verify the expected remote tip and use an explicit lease. Follow any repository prohibition on force pushes. Name the new head in the report.
- On Git 2.56 or newer, run `git bisect run --reset-when-found` so a bisect never leaves the shared checkout in bisect state.
- When two branches hold copies of the same commit under different SHAs, preview their merge with `git merge-tree --write-tree --merge-base=<one of the copies> <branch a> <branch b>`. Without the base, Git can report conflicts that are not real.

## Landing a PR

Before either landing path, apply the pre-landing checks under Finish in the worktrees skill. Protect the exact PR head before squash or automatic branch deletion. On any tip change, keep the refs and lock, reconcile reviews and repeat the checks before retrying.

- `pr-land --help` describes what it waits for, how it merges, and which branches and worktrees it removes. The daily `worktree-sweep.timer` (`wt step prune`) removes older merged local worktrees and branches, and GitHub deletes a merged PR's remote branch in each repository that turns on `delete_branch_on_merge`. Run `git worktree list` first. If a worktree that is not yours has the PR's head branch checked out, ask its owner (the orchestrator in an orchestrated run) before running the command; when nobody can answer, leave that branch alone and report it. Exit 3 means `pr-land` stopped or kept something and printed why (`pr-land --help` lists the causes); settle every exit 3 before you report done, retry a changed head only after reconciling the review and verifying a fresh bundle, and report a cause you cannot settle. Its receipt line says whether this run's own request merged the PR (`pr-land --help`, Receipt). Without `pr-land`, run `gh pr merge <n> --squash --match-head-commit <reviewed-sha>` only where `.github/workflows/merge-controller.yml` does not exist; where it exists, stop and tell Omer, because a direct merge skips the `gate` check and only Omer adds the `automerge` label by hand. If `gh pr merge` exits 1, check MERGED with `gh pr view <n> --json state,mergeCommit` before a rerun. Once the PR is MERGED, remove only its clean worktree. This fallback covers only the local and remote PR head. Require the open PR checks in step 4 of Temporary branches after integration, including all pages of heads and bases. Stop and retain either ref on a match, an incomplete check or a tip outside the merged PR head’s history, even with a bundle. Use the PR’s `mergeCommit` SHA confirmed in the fetched remote base history as `<verified-landed-destination>`. For each remaining local and remote PR tip, check `git merge-base --is-ancestor <tip> <verified-landed-destination>`. On exit 1 require the independent bundle restore in step 2 of Temporary branches after integration for that exact tip, then recheck checksum and bundled head immediately before deletion. Keep the ref on errors or missing evidence. Apply the full procedure separately to local worker refs. For local removal apply the direct ref and workspace checks in the worktrees skill. Delete only a verified tip, with `git update-ref --no-deref -d refs/heads/<branch> <local-sha>` for an unused local branch and `git push --force-with-lease=refs/heads/<branch>:<remote-sha> origin :refs/heads/<branch>` for the remote. Run `git fetch --prune`.
- Resolve a conflict by editing its markers. `git checkout --theirs <file>` or `--ours` replaces the whole file and drops the other side's changes that did not conflict. Afterwards read `git diff origin/main -- <file>`.

## Several issues or findings in one run

Use one dedicated workspace per independent task. Group related findings around the same outcome. Coordinate ownership across workers and serialize conflicting edits. Split independently useful, substantial refactors when they can be checked, reviewed and reversed separately. Deliver the requested result first when possible.

For a campaign, give independent issues focused branches. Verify the combined result, including conflict resolutions. Follow the worktrees skill for temporary branches. Confirm the landed revision and all acceptance evidence before closing an issue.

## Missing files

- Before reporting a file missing, check path variants such as a dropped extension and `git stash list`.
