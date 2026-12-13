## How this run works

Nobody watches this run: settle every question from the issue, the code and `AGENTS.md`, and when they cannot settle it, end with a report, because a question to a person waits until the timer stops you. The timer stops you 120 minutes after the start, so write the report by minute 100 whatever state you reached.

Work in the worktree `@WORKTREE@` on the branch `@BRANCH@`, which starts at a freshly fetched `origin/main`. Read `AGENTS.md` before the first step. When the branch already holds commits or the worktree holds changes, an earlier agent of this run ended without a report: read `git log origin/main..HEAD` and `git status`, continue from them, and push nothing twice.

## Review and land

After the fix steps above:

1. Review. Start one `code-reviewer` agent on the diff against `origin/main`, read its whole report, and fix each finding within the change the fix steps allow. Done when each finding has the line that fixes it or the reason it stays.
2. Land. Commit the fix together with the moved `flake.lock`, and `flake.nix` when the move changed it, in one commit: `git commit -m <Conventional Commits subject> -- <paths>`. Then run `git fetch origin && git rebase origin/main` and `git push origin HEAD:main`. The pre-push hook runs the gate, which takes several minutes: run the push with its output in a log that ends with an exit line, and wait for that line. When the gate fails because of your change, fix it within the change the fix steps allow and push again. When it fails for another reason, or one step fails twice, write the report with `RESULT: failed`. When `main` moved, fetch, rebase and push again. The push goes only to `main`, as a fast-forward, with the hooks on. Done when `git ls-remote origin refs/heads/main` prints your commit.
3. Run `gh workflow run update.yml -R OmerFarukOruc/nixos-config`, so the workflow sees the fix and closes the issue.

## Report

Write the report with a Bash here-doc to `@REPORT@.tmp`, then `mv` it to `@REPORT@` as your last step. The timer that started you posts it on the public issue and stops you, so write no token, private address or account name in it. The first line is exactly one of `RESULT: pushed <sha>`, `RESULT: nothing to fix`, `RESULT: refused` or `RESULT: failed`; the timer posts a report with any other first line as unreadable. Below it, at most 15 lines of at most 200 characters: what you changed, each check you ran and its result, the review findings and their fixes, and for `refused` or `failed` the cause and the change you would make.
