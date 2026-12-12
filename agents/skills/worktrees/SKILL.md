---
name: worktrees
description: Creates, finishes, and removes git worktrees with worktrunk (wt) in the one layout every agent uses. Use before editing in a repository, before creating, landing from, abandoning, or removing a worktree, when starting subagents with worktree isolation, and when checking out another revision for a review or a deploy.
---

# Worktrees

Every editing task runs in its own worktree, and the main checkout is for reading and landing. Every worktree lives at `~/Desktop/workspace/worktrees/<repo>/<branch>`, where each `/` in the branch name becomes `-`: branch `fix/cart-total` of gastrodili sits in `~/Desktop/workspace/worktrees/gastrodili/fix-cart-total`. worktrunk's config (`~/.config/worktrunk/config.toml`, from nixos-config `home-manager/modules/agent-cli.nix`) holds that path, so `wt` puts it there for you.

The `guard-main-edit` hook refuses Edit, Write, and NotebookEdit in Claude Code, and `apply_patch` in Codex, in a main checkout. A repository whose own tooling needs its main checkout opts out with `git config agents.mainCheckoutEdits true`. `git config agents.mainCheckoutEditPaths <folder>/` opts out one folder only; nixos-config's `agents-pull` unit sets it to `agents/`, the folder its `agents/README.md` says to edit in the main checkout. A shell command that writes a file passes the hook, so the rule binds those too.

## Create

1. Name the branch `<type>/<slug>` with a Conventional Commit type, such as `fix/cart-total` or `docs/deploy-path`.
2. From the main checkout:

   ```sh
   git fetch origin
   wt switch --create fix/cart-total --base origin/main --no-cd --format=json
   ```

   The JSON's `path` is your worktree. `--base @` starts from the checkout's current commit instead. When the repository has an `.envrc`, the pre-start hook runs `direnv allow` and loads the devenv shell, so the devenv git hooks exist before the first commit. When that load fails, `wt` exits non-zero and prints no JSON, but the worktree exists at its layout path; fix the error, then run `direnv exec <path> true`. A `wt switch pr:<n>` worktree skips that step, because the pull request's `.envrc` and `devenv.nix` would run before anyone read them: read them, then run `direnv allow <path>`.
3. Work under that path. Each Bash call starts outside it, so begin a command with `cd <path> &&`, and run a repository tool as `cd <path> && direnv exec . <command>`.

Done when `git -C <path> branch --show-current` prints the branch.

A review or a deploy of another revision uses a detached worktree, which has no branch to clean up:

```sh
git worktree add --detach ~/Desktop/workspace/worktrees/<repo>/review-<sha7> <sha>
git worktree remove ~/Desktop/workspace/worktrees/<repo>/review-<sha7>
```

Name a detached worktree `<purpose>-<sha7>`, such as `review-<sha7>` or `deploy-<sha7>`, and remove it when the review or deploy ends.

Every worktree, detached or not, gets its own dependency install from the repository's install command, such as `pnpm install --frozen-lockfile --prefer-offline`. Never link or copy `node_modules`, `.venv`, or `target` from another checkout. With pnpm 12.24.0 on 2026-12-09, `pnpm exec` in a review worktree whose `node_modules` was a symlink to the reviewed worktree's pointed every package link of the reviewed worktree into the review worktree, and removing the review worktree broke the reviewed one in the middle of its test run.

## Finish

Land the change the way the repository's rules say. `pr-land <n>` removes the worktree and its branch once the PR merges. When the change goes straight to the default branch, as in nixos-config, remove the worktree yourself once the push is on the remote:

```sh
wt -C <main checkout> remove --reap --foreground <branch>
```

Stop each server or watcher you started there before the removal. The pre-remove hook runs `devenv down` for a running `devenv up`, and `--reap` stops the processes still running in the folder. `--reap` finds them with `lsof` and gives it 5 seconds. On nixos-desktop `lsof` took 0.3 s to 24 s in 15 runs, because it stats every open file of every process, so `--reap` often reports `No processes to reap` and leaves them running. Without `-D`, `wt` deletes the branch only when its changes are in the default branch, so a branch it keeps is unlanded work: go back and land it. A fix branch you merged into a receiving branch (an integration branch or a PR's branch) is the exception, as `~/.claude/shared/git.md` (Several issues or findings in one run) says: remove it right after the `git merge` succeeds, before the receiving branch is rebased, squash-merged, or deleted, with `wt -C <main checkout> remove --reap --foreground -D <fix branch>`. When the cleanup comes after the receiving branch landed, `wt list --branches` shows `⊂` for a fix branch the default branch holds, and `wt remove` without `-D` deletes it.

Done when `git worktree list` no longer shows the path, the folder is gone, and `git branch --list <branch>` prints nothing.

## Stop without landing

When a task ends before merge, including an open PR awaiting approval, preserve the work on a branch. Never create archive tags.

1. Check the branch with `git -C <path> branch --show-current` and the changes with `git -C <path> status --short`. Commit the task's changes by path. If the commit fails or the worktree still has changes, follow Keep.
2. Record the SHA from `git -C <path> rev-parse HEAD`. Remove only the worktree with `wt -C <main checkout> remove --reap --foreground --no-delete-branch <branch>`. Check that `git worktree list` no longer shows its path or another checkout of that branch.
3. Keep the local branch unless this task created it and `git ls-remote --exit-code origin refs/heads/<branch>` from the main checkout returns the recorded SHA for that exact ref. A missing branch, different SHA or failed lookup means keep it. A local tracking ref can be stale.
4. On an exact match, run `git update-ref -d refs/heads/<branch> <recorded-sha>` from the main checkout. If the local tip moved, this command fails and the branch stays. Never retry deletion with the new tip.
5. Verify the retained local or remote branch and report where the work remains and why.

To resume, run `git fetch origin` for a remote branch, then `wt switch <branch> --no-cd` for either kind.

## Keep

Keep a worktree only while Omer must decide about it, while a conflict waits for its owner, or when a failed commit or remaining changes prevent clean removal. The final message names its path and the reason, and the run's `TASKS.md` gets an open line for it.

## Subagents

The session that starts subagents removes every worktree they made before its final report. Claude Code's `WorktreeCreate` hook, which nixos-config's `programs.worktrunk.claudeCodeIntegration` installs, makes the worktree of an `isolation: "worktree"` agent with `wt switch --create <name>`, so it starts from the default branch, not from your commit, on a branch named after the agent. A name whose local branch already exists gets that branch's worktree, made if it has none, so the agent starts on that branch's commits; a branch that exists only on the remote still gets a new branch from the default branch. When the agent finishes, Claude Code keeps that worktree and its branch, with or without changes, does not run the `WorktreeRemove` hook, and names the path as `worktreePath:` in the Agent result. Before the dispatch, save `git branch --list` and `git worktree list` from the main checkout, so you can tell an agent's new branch from one that already existed. After it, for each agent worktree, take the first case that fits:

- Earlier work, when the branch is on the list you saved before the dispatch: leave the branch, because its commits predate the agent. When the list also showed a worktree for it, leave that worktree too, because it may be another session's. When it had none, remove only the worktree the hook made, once `git -C <path> status --short` prints nothing: `wt -C <main checkout> remove --reap --foreground --no-delete-branch <branch>`. Name the branch in your report.
- No changes, when `git -C <path> status --short` and `git -C <path> log --oneline <default branch>..HEAD` print nothing: `wt -C <main checkout> remove --reap --foreground -D <branch>`.
- Changes: land them through Finish, or use Stop without landing or Keep.

The `WorktreeRemove` hook runs only for the session's own worktree (`claude --worktree`), when Omer picks remove at exit or `ExitWorktree` discards it; it runs `wt remove --force` on that worktree, which removes it with any uncommitted changes and deletes the branch only when the default branch holds it. The sweep removes a forgotten agent worktree a day later only when its branch is already in the default branch.

## devenv in a worktree

- A process with `ports.<name>.allocate` takes the next free port, so `devenv up` runs in several worktrees at once.
- `.devenv/` belongs to each worktree, so the first `direnv exec` in a new one evaluates the shell again.
- After a removal, the worktree's `.devenv/gc` roots point at nothing, and Nix garbage collection drops them.

## Sweep

`worktree-sweep.timer` runs `wt step prune` once a day in each repository under `~/Desktop/workspace`. It removes each worktree and branch that is merged into the default branch, clean, and older than a day, which includes a detached worktree whose commit is in the default branch and a local branch without a worktree, and lists the worktrees it kept in `/tmp/agents/worktree-sweep/report.md`. Unmerged and dirty worktrees stay for their owner, so the sweep does not replace Finish. A failed run prints a `worktree-sweep:` line at each shell start until a run succeeds.
