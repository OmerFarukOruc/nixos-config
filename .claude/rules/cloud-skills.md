# Omer's skills in a cloud session

This applies in a cloud container, where `~/.claude/shared` does not exist.

- The skills linked in nixos-config's `.claude/skills` name files as they sit on Omer's PCs. Read `~/.claude/<path>` for `shared/`, `reference/` and `skills/` from `agents/<path>` in the nixos-config clone, and `~/.claude/agents/` from `agents/claude/agents/`.
- The session's own instructions and the rules of the repository you change win over those files, also on delivery, approvals and reviewers. When a step needs a command this container lacks, such as `sandbox-run`, `linctl` or `codex-ask`, use its equivalent here and say in the result which step you could not do.
- A linked skill with `disable-model-invocation: true` in its `SKILL.md` is missing from your skill list and starts only when Omer types its name with a slash. When he names one without it, ask him to write it mid-sentence with a space on both sides, such as "please run /plan-review on this plan", because the Skill tool refuses it otherwise.
- When he asks for a skill in `agents/skills/` that is not linked, check its `SKILL.md` and tell him what it needs that this container lacks. For `tidy`, use `/simplify`.
