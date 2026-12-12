# Current bindings

For Codex, take <model> and <effort> from the matching role under `~/.codex/agents/` and honor explicit selections. Use the client's role defaults and available capacity. Delegate when it improves quality, speed or context. Otherwise implement locally. The coordinator assigns ownership and explicitly authorizes any nesting. Prefer fresh context for writers unless prior decisions help and inheritance is supported.

## Council and spec gate

For reviewer eligibility, independence, count and fallback follow `~/.claude/shared/reviews.md`. Give each reviewer the same evidence independently. Try eligible alternatives if a tool is unavailable. Missing required review blocks delivery.

For an eligible Codex reviewer, use the role's effort and a read-only brief:

    codex-ask --model <model> --effort <effort> --search plain <repo> <brief-file> <out-dir>

Run the `wait-exit` command it prints, again after each exit 124, then read `<out-dir>/answer.md`. `<out-dir>/codex.log` is the full tool transcript; never parse it for the answer.

For an eligible Grok reviewer, supply the selected effort and a read-only tool list:

    grok --prompt-file <brief-file> -m grok-4.7 \
      --reasoning-effort <effort> --tools read_file,list_dir,grep,todo_write,web_search,web_fetch

The `--tools` list leaves Grok no shell, write, edit, or subagent tool, so it cannot change the repo and cannot stall on an approval prompt; `--allow` rules do neither. Give it anything it would otherwise run, such as a diff, as a file. The evidence is in `~/.claude/reference/headless-clis/operational-notes.md`, Grok CLI.

## Writer

For a Codex CLI writer, set effort explicitly. Use `heavy` where installed. Grant Git access only for an assigned commit in the owned worktree.

    heavy codex exec --sandbox workspace-write -m <model> \
      -c model_reasoning_effort="<effort>" -C <worktree> \
      --add-dir <repo>/.git/worktrees/<name> --add-dir <repo>/.git/objects \
      --add-dir <repo>/.git/refs --add-dir <repo>/.git/logs \
      -o <last-message-file> "<prompt>"

- The session id prints in the stdout header as `session id: <uuid>`.
- The four `--add-dir` folders are required: the worktree's own git folder, which `git -C <worktree> rev-parse --path-format=absolute --git-dir` prints, and `objects`, `refs` and `logs` of the main repo's `.git`. The sandbox keeps a git folder read-only and blocks the writer's commit without them, and `--add-dir <repo>/.git` alone still fails on the worktree's `index.lock` (Codex 0.172.0, 2026-12-02).
- Resume with a verdict, from the worktree as cwd:

      heavy codex exec resume <session-id> -m <model> \
        -c model_reasoning_effort="<effort>" -o <last-message-file> "<verdict>"
