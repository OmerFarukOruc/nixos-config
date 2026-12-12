---
name: no-comments
description: Audit comments and simplify code while preserving useful explanations.
disable-model-invocation: true
---
<!-- Adapted from cursor/plugins pstack/skills/no-comments/SKILL.md at bf0c7cd80abdbf7fe47b634978a7d1b4071f71a7. Copyright (c) 2026 Lauren Tan. MIT License: https://github.com/cursor/plugins/blob/bf0c7cd80abdbf7fe47b634978a7d1b4071f71a7/pstack/LICENSE -->
# No comments

1. Use the requested files, folder or diff. With no scope use tracked files from `git ls-files`. For an audit or review, stop after reporting. For cleanup, apply the supported changes below.
2. Use the `comment-sicko` agent when a fresh read adds value and delegation is permitted. Supply the scope and a scratch report path. Otherwise apply `~/.claude/agents/comment-sicko.md` directly. If the role is unavailable, a permitted general reviewer can read that same file. If the rules are unavailable, report the missing source before editing.
3. Compare the records with the source, including embedded languages and directives. Resolve omissions and unsupported judgments using Evidence and Verdicts in that file. Account for each scoped block once. Keep unresolved content intact and report what would settle it.
4. Apply supported deletions and rewrites. Move documentation together with its references. For a refactor, verify callers and preserve the constraint before trimming the explanation. Use the codebase-design skill for interface changes. Separate substantial independently useful refactors and leave unrelated changes outside the cleanup.
5. Inspect the final diff for lost rationale, changed directives and stale references. Verify affected behavior and run mandatory gates. Report verdict counts, material changes, documentation destinations, evidence and unresolved items.
