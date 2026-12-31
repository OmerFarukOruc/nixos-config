## How this run works

Nobody watches this run: settle every question from the issue, the code and `AGENTS.md`, and when they cannot settle it, end with a report, because nobody can answer you. The run ends with your turn, so finish a turn only after the report is written: run each command and the review in the foreground, where a command may take an hour. The timer that started you stops you at @STOP_AT@, so write the report by @REPORT_BY@ whatever state you reached. `date` prints the current time.

You run as a user of your own, `update-fixer`, with no GitHub login, no SSH key and no access to other homes. Only this run's folder and `/tmp` are writable, and loopback and the tailnet are closed. Do not look for a way around that: a step that needs more ends with a report.

Work in the clone `@CLONE@` on the branch `@BRANCH@`, which starts at `origin/main`. Its devenv shell is loaded, so skip the steps of `AGENTS.md` about worktrees. Read `AGENTS.md` before the first step. When the branch already holds commits or the clone holds changes, an earlier agent of this run ended without a report: read `git log origin/main..HEAD` and `git status`, and continue from them.

## Review and commit

After the fix steps above:

1. Review. Start one `code-reviewer` agent with `model: opus` and `effort: medium` on the diff against `origin/main`, read its whole report, and fix each finding within the change the fix steps allow. When the review cannot run or ends without a report, write the report with `RESULT: failed`. Done when each finding has the line that fixes it or the reason it stays.
2. Commit. Commit the fix together with the moved `flake.lock`, and `flake.nix` when the move changed it, in one commit: `git commit -m <Conventional Commits subject> -- <paths>`. A later change goes into the same commit with `git commit --amend --no-edit -- <paths>`. Done when `git rev-list --count origin/main..HEAD` prints 1 and `git status --short` prints nothing.
3. Check. Run `devenv test`, which runs the pre-push checks without a push and can take 40 minutes: put its output in a log that ends with an exit line, and set the timeout of the Bash call to an hour. When a check fails because of your change, fix it within the change the fix steps allow, amend the commit and run it again. When it fails for another reason, or one step fails twice, write the report with `RESULT: failed`. Done when the exit line says 0.

Push nothing and start no workflow. Once you report `RESULT: ready`, the timer that started you takes your commit from the clone, checks that it changes only what the fix steps allow, pushes it to `main` and starts the `update` workflow. It pushes nothing when the commit changes any other file, when the branch holds more than one commit, or when the moved input brings an input of its own that is new or has another source or ref; report such a move as `RESULT: refused` with the names. Changes you did not commit are lost.

## Report

Write the report with a Bash here-doc to `@REPORT@.tmp`, then `mv` it to `@REPORT@` as your last step. The timer that started you posts it on the public issue, so write no token, private address or account name in it. The first line is exactly one of `RESULT: ready`, `RESULT: nothing to fix`, `RESULT: refused` or `RESULT: failed`; the timer posts a report with any other first line as unreadable. Below it, at most 15 lines of at most 200 characters: what you changed, each check you ran and its result, the review findings and their fixes, and for `refused` or `failed` the cause and the change you would make.

Before the `mv`, end every Monitor and background task you started, and start none afterwards: while one runs, the timer counts you as working and does not push your commit.
