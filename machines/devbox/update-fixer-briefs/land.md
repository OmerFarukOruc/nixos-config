## How this run works

Nobody watches this run: settle every question from the issue, the code and `AGENTS.md`, and when they cannot settle it, end with a report, because a question to a person waits until the timer stops you. The timer stops you at @STOP_AT@, so write the report by @REPORT_BY@ whatever state you reached. `date` prints the current time.

Work in the worktree `@WORKTREE@` on the branch `@BRANCH@`, which starts at a freshly fetched `origin/main`. Read `AGENTS.md` before the first step. When the branch already holds commits or the worktree holds changes, an earlier agent of this run ended without a report: read `git log origin/main..HEAD` and `git status`, and continue from them.

## Review and commit

After the fix steps above:

1. Review. Start one `code-reviewer` agent with `model: opus` and `effort: medium` on the diff against `origin/main`, read its whole report, and fix each finding within the change the fix steps allow. When the review cannot run or ends without a report, write the report with `RESULT: failed`. Done when each finding has the line that fixes it or the reason it stays.
2. Commit. Commit the fix together with the moved `flake.lock`, and `flake.nix` when the move changed it, in one commit: `git commit -m <Conventional Commits subject> -- <paths>`. A later change goes into the same commit with `git commit --amend --no-edit -- <paths>`. Done when `git rev-list --count origin/main..HEAD` prints 1 and `git status --short` prints nothing.
3. Check. Run `devenv test`, which runs the pre-push checks without a push and can take 40 minutes: put its output in a log that ends with an exit line, and wait for that line. When a check fails because of your change, fix it within the change the fix steps allow, amend the commit and run it again. When it fails for another reason, or one step fails twice, write the report with `RESULT: failed`. Done when the exit line says 0.

Push nothing and start no workflow. Once you report `RESULT: ready`, the timer that started you stops you, checks that your commit changes only what the fix steps allow, pushes it to `main` and starts the `update` workflow. It pushes nothing when the commit changes any other file, when the branch holds more than one commit or when the worktree holds changes that are not committed.

## Report

Write the report with a Bash here-doc to `@REPORT@.tmp`, then `mv` it to `@REPORT@` as your last step. The timer that started you posts it on the public issue and stops you, so write no token, private address or account name in it. The first line is exactly one of `RESULT: ready`, `RESULT: nothing to fix`, `RESULT: refused` or `RESULT: failed`; the timer posts a report with any other first line as unreadable. Below it, at most 15 lines of at most 200 characters: what you changed, each check you ran and its result, the review findings and their fixes, and for `refused` or `failed` the cause and the change you would make.

Before the `mv`, end every Monitor and background task you started, and start none afterwards: while one runs, the timer counts you as working, cannot stop you and does not push your commit.
