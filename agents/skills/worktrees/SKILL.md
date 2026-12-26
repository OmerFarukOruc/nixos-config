---
name: worktrees
description: Creates, finishes, and removes git worktrees with worktrunk (wt) in the one layout every agent uses. Use before editing in a repository, before creating, landing from, abandoning, or removing a worktree, when starting subagents with worktree isolation, and when checking out another revision for a review or a deploy.
---

# Worktrees

Before the first branch or worker assignment, record local refs and tips (`git for-each-ref --format="%(refname) %(objectname)" refs/heads`), linked checkouts (`git worktree list --porcelain`) and known active owners in the task record. Record each new branch’s starting SHA at creation and track its remote destinations. For a hook-created workspace have the worker report its initial branch and `git rev-parse HEAD` before editing. At dispatch apply the sweep protection in Finish. A new name alone proves no ownership.

Give `path-claims` single files; on whole folders it can take more than 95 seconds.

Give each independent editing task a dedicated workspace. Reuse an existing isolated checkout only after checking its owner, branch, base and local changes. Coordinated workers can share it with explicit file ownership. Reserve the main checkout for reading and landing except for documented exceptions below. Every worktree lives at `~/Desktop/workspace/worktrees/<repo>/<branch>`, where each `/` in the branch name becomes `-`: branch `fix/cart-total` of gastrodili sits in `~/Desktop/workspace/worktrees/gastrodili/fix-cart-total`. worktrunk's config (`~/.config/worktrunk/config.toml`, from nixos-config `home-manager/modules/agent-cli.nix`) holds that path, so `wt` puts it there for you.

The `guard-main-edit` hook refuses Edit, Write, and NotebookEdit in Claude Code, and `apply_patch` in Codex, in a main checkout. A repository whose own tooling needs its main checkout opts out with `git config agents.mainCheckoutEdits true`. `git config agents.mainCheckoutEditPaths <folder>/` opts out one folder only; nixos-config's `agents-pull` unit sets it to `agents/`, the folder its `agents/README.md` says to edit in the main checkout. A shell command that writes a file passes the hook, so the rule binds those too.

## Create

1. Check the repository rules and actual default branch. Resolve the remote default with `git ls-remote --symref origin HEAD` when needed. The example assumes `origin/main`. Name the branch `<type>/<slug>` with a Conventional Commit type, such as `fix/cart-total` or `docs/deploy-path`.
2. From the main checkout:

   ```sh
   git fetch origin
   wt switch --create fix/cart-total --base origin/main --no-cd --format=json
   ```

   The JSON's `path` is your worktree. `--base @` starts from the checkout's current commit instead. When the repository has an `.envrc`, the pre-start hook runs `direnv allow` on each tracked `.envrc`, in subfolders too, and loads the devenv shell, so the devenv git hooks exist before the first commit. When that load fails, `wt` exits non-zero and prints no JSON, but the worktree exists at its layout path; fix the error, then run `direnv exec <path> true`. A `wt switch pr:<n>` worktree skips that step, because the pull request's `.envrc` and `devenv.nix` would run before anyone read them: read them, then run `direnv allow <path>`.
3. Work under that path. Each Bash call starts outside it, so begin a command with `cd <path> &&`, and run a repository tool as `cd <path> && direnv exec . <command>`.

Done when `git -C <path> branch --show-current` prints the branch.

A review or a deploy of another revision uses a detached worktree, which has no branch to clean up:

```sh
git worktree add --detach ~/Desktop/workspace/worktrees/<repo>/review-<sha7> <sha>
git worktree remove ~/Desktop/workspace/worktrees/<repo>/review-<sha7>
```

`git worktree add` runs no hook, so direnv blocks the new worktree. When every commit up to `<sha>` is our own, allow its files with `git -C <path> ls-files -z -- .envrc '*/.envrc' | (cd <path> && xargs -0 -r -n 1 direnv allow)`. For someone else's commits read each `.envrc` and `devenv.nix` first, as for a pull request worktree above.

Name a detached worktree `<purpose>-<sha7>`, such as `review-<sha7>` or `deploy-<sha7>`, and remove it when the review or deploy ends.

When dependencies are needed, install them separately in each worktree with the repository command. Never copy or link `node_modules`, `.venv` or `target` across checkouts. Package managers can redirect links into the temporary checkout and break the original when it disappears.

## Finish

Only the coordinator removes a task workspace. First wait for its workers and checks, stop owned services, and verify the branch, clean status (including untracked files), ignored local state and all remaining users of the folder. Preserve anything irreplaceable. `--reap` can stop processes from other sessions in the same directory. Leave borrowed workspaces and pre-existing branches intact.

Protect active and unresolved task worktrees from the daily sweep with `git worktree lock --reason "<owner and retirement condition>" <path>` before they can qualify. A branch alone can be pruned. Keep its locked checkout while protection is needed. For a retained task ref without a checkout, attach a dedicated locked worktree with `git worktree add --lock --reason "<reason>" <path> <branch>` if safe. Check `wt step prune --dry-run --min-age 0s --format json` and apply the durable bundle and independent restore in step 2 below if protection is uncertain. Record locks and release only your own with `git worktree unlock <path>` immediately before coordinated removal. Never rely on the sweep as proof of delivery.

For a combined delivery complete steps 1–2 below before push or landing. Include the reviewed PR head even for a single-branch squash. Require exclusive ownership through landing as in Local removal checks. If ownership is uncertain, stop before landing and report the conflict. Require the reviewed PR head to equal both the remote and local tips. On any mismatch, failed check or missing recovery evidence, keep the lock and refs and stop before landing. Recheck the bundle checksum and listed head immediately before invoking a command that can delete the ref. Release your PR worktree lock immediately before invoking the landing command. Restore protection if landing stops and the workspace remains. Land the change the way the repository's rules say. `pr-land <n>` removes the worktree and its branch once the PR merges. When the change goes straight to the default branch, as in nixos-config, verify the exact push with `git ls-remote origin refs/heads/<dest>` and remove only the owned checkout:

```sh
wt -C <main checkout> remove --reap --foreground --no-delete-branch <branch>
```

For a redundant temporary ref reachable from that verified push, use steps 4–5 below. The pre-remove hook runs `devenv down` where applicable. Check for leftover processes after removal. Keep any branch Worktrunk leaves until delivery and preservation are confirmed. Follow the steps below for temporary branches feeding an integration branch.

Done when `git worktree list` no longer shows the path, the folder is gone, and any branch intended for removal is gone.

### Temporary branches after integration

Only the coordinator retires local branches created for this task. Keep borrowed, pre-existing, shared or active branches and any branch still used by a worktree or PR. Leave remote refs to the repository's delivery process.

1. Record each branch's owner, purpose, full ref, base and exact tip SHAs before integration. List its changes, including tests. Capture the combined tip too.
2. Save the integration and worker tips in a private, durable, self-contained bundle outside scratch and every checkout before landing or cleanup can remove them. From a complete clone run `git bundle create <new-file> refs/heads/<branch> ...` with each full ref. Require `git bundle verify <new-file>` success and `git bundle list-heads <new-file>` to show every recorded ref and SHA. Restore all listed tips into a new empty bare repository with no alternates. Use `git init --bare <empty>`, then `git -C <empty> fetch --no-tags <absolute-bundle> 'refs/heads/*:refs/heads/*'`. Compare every restored ref and SHA to the record and run `git -C <empty> fsck --full`. Record the path and bundle checksum. Repeat for changed candidates. Stop on any failure.
3. Verify the remote destination with `git ls-remote origin refs/heads/<dest>` and confirm the landed commit in the fetched history. Record both revisions and check and review results. Trace each change through integration to delivery. Check `git merge-base --is-ancestor <tip> <landed>` where history survives. Across rewrites compare base-to-tip changes with delivered code and tests. Explain how replacements cover superseded work. Keep the branch if any evidence or unique contribution is unresolved.
4. Show exact refs, expected SHAs and rollback before removal. Check all open PR heads and bases with the host's API, including every page. Keep the branch on a match, failed lookup or incomplete result. For any tip outside verified destination history require the successful independent restore in step 2 and recheck the durable bundle checksum and exact head immediately before removal. Apply Local removal checks immediately before deleting a verified local ref from the main checkout with `git update-ref --no-deref -d refs/heads/<branch> <recorded-sha>`. Stop on failure. Never retry with a new tip.
5. Read back each ref with `git show-ref --exists refs/heads/<branch>` (0 present, 2 absent, 1 lookup error). If removal must be undone, use `git fetch --no-tags <bundle> refs/heads/<branch>:refs/heads/<fresh>` into a new name and verify its tip. Never reset a moved branch.

### Local removal checks

Require exclusive ownership through deletion. Hand off with workers and coordinate a pause on checkouts and writes to this branch with other sessions. If exclusivity cannot be established, keep it. Git's expected SHA guards against a moved tip but cannot atomically exclude a new checkout.

Require an existing ref at the recorded tip and `git symbolic-ref -q refs/heads/<branch>` to exit 1 (direct ref). Check `git worktree list --porcelain` and `git -C <path> status` in each checkout. Keep the ref if checked out, in use by a paused rebase or bisect, or if use is uncertain.

### Final inventory

Before declaring the campaign complete, repeat the starting inventory and check remote task refs against their destinations. Reconcile changes with current owners and the task record, including branches already removed by landing. Record delivery or supersession, recovery and disposition for every task branch. For each retained branch name its owner, purpose, exact reason and checkable retirement condition. Resolve unexplained task refs or report the blocker and leave the campaign open. Leave unrelated changes alone.

## Stop without landing

Keep active workspaces while reviews or checks are running. Apply the ownership and process checks in Finish before any cleanup. When a task ends before merge, including an open PR awaiting approval, preserve the work on a branch. Never create archive tags.

1. Check the branch with `git -C <path> branch --show-current` and the changes with `git -C <path> status --short`. Commit the task's changes by path. If the commit fails or the worktree still has changes, follow Keep.
2. Record the SHA from `git -C <path> rev-parse HEAD`. Confirm `git rev-parse refs/heads/<branch>` matches it before removal. If the branch needs local protection from the sweep, follow Keep. Otherwise release your own lock and remove only the worktree with `wt -C <main checkout> remove --reap --foreground --no-delete-branch <branch>`. Check that `git worktree list` no longer shows its path or another checkout of that branch.
3. Keep the local branch unless this task created it and `git ls-remote --exit-code origin refs/heads/<branch>` from the main checkout returns the recorded SHA for that exact ref. A missing branch, different SHA or failed lookup means keep it. A local tracking ref can be stale.
4. On an exact match, repeat Local removal checks for the local ref. Run `git update-ref --no-deref -d refs/heads/<branch> <recorded-sha>` from the main checkout. If the local tip moved, this command fails and the branch stays. Never retry deletion with the new tip.
5. Verify the retained local or remote branch and report where the work remains and why.

To resume, run `git fetch origin` for a remote branch, then `wt switch <branch> --no-cd` for either kind.

## Keep

Maintain the sweep protection in Finish for owned workspaces. Keep the workspace if ownership or recovery is unclear, state cannot be reproduced, a conflict remains, or a failed commit or local changes prevent clean removal. Record the path, reason and next action.

## Subagents

The coordinator records ownership before dispatch. Workers leave shared workspaces in place. Apply Finish, Stop without landing or Keep only to workspaces created for this task. Claude Code's `WorktreeCreate` hook, which nixos-config's `programs.worktrunk.claudeCodeIntegration` installs, makes the worktree of an `isolation: "worktree"` agent with `wt switch --create <name>`, so it starts from the default branch, not from your commit, on a branch named after the agent. A name whose local branch already exists gets that branch's worktree, made if it has none, so the agent starts on that branch's commits; a branch that exists only on the remote still gets a new branch from the default branch. When the agent finishes, Claude Code keeps that worktree and its branch, with or without changes, does not run the `WorktreeRemove` hook, and names the path as `worktreePath:` in the Agent result. Before the dispatch, save `git branch --list` and `git worktree list` from the main checkout, so you can tell an agent's new branch from one that already existed. After it, for each agent worktree, take the first case that fits:

- Earlier work, when the branch is on the list you saved before the dispatch: leave the branch, because its commits predate the agent. When the list also showed a worktree for it, leave that worktree too, because it may be another session's. When it had none, release only your own lock and remove only the worktree the hook made, once `git -C <path> status --short` prints nothing: `wt -C <main checkout> remove --reap --foreground --no-delete-branch <branch>`. Name the branch in your report.
- No changes: require clean status, a successful `git -C <path> log --oneline <default branch>..HEAD` with no output and the exact starting tip recorded at creation. Keep the branch if any check fails, the record is missing or the tip moved. Apply Finish to the owned checkout with `--no-delete-branch`, then use the PR, local removal and readback checks in Temporary branches after integration with that original tip.
- Changes: land them through Finish, or use Stop without landing or Keep.

The `WorktreeRemove` hook runs only for the session's own worktree (`claude --worktree`), when Omer picks remove at exit or `ExitWorktree` discards it; it runs `wt remove --force` on that worktree, which removes it with any uncommitted changes and deletes the branch only when the default branch holds it. The sweep removes a forgotten agent worktree a day later only when its branch is already in the default branch.

## devenv in a worktree

- A process with `ports.<name>.allocate` takes the next free port, so `devenv up` runs in several worktrees at once.
- `.devenv/` belongs to each worktree, so the first `direnv exec` in a new one evaluates the shell again.
- After a removal, the worktree's `.devenv/gc` roots point at nothing, and Nix garbage collection drops them.

## Sweep

`worktree-sweep.timer` runs `wt step prune` once a day in each repository under `~/Desktop/workspace`. It removes each worktree and branch that is merged into the default branch, clean, and older than a day, which includes a detached worktree whose commit is in the default branch and a local branch without a worktree, and lists the worktrees it kept in `/tmp/agents/worktree-sweep/report.md`. Unmerged and dirty worktrees stay for their owner, so the sweep does not replace Finish. A failed run prints a `worktree-sweep:` line at each shell start until a run succeeds.
