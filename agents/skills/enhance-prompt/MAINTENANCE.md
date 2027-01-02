# Maintaining enhance-prompt

For whoever edits `SKILL.md` in this folder. The skill itself does not load this file.

- A new rule lands with one of two proofs. The first is a case in `agents/claude/mods/enhance/evals/cases/` that fails without the rule and passes with it, taken from a live run where the skill wrote a worse prompt. The second is a section of a guide page the skill reads, named in the commit message, with a case that shows the behaviour. The commit message names the run or the section, so a later reader can tell which rules still earn their lines.
- Before a skill edit is pushed, run the eval on the edited skill and on the skill at `origin/main` (`agents/claude/mods/enhance/evals/README.md`), and compare them with `run.py compare`. A grader that passed before and fails after is a regression to fix or to explain in the commit message. One pass is one sample of each case, so rerun a case whose result flips before you act on it.
- After each edit, read `SKILL.md` again from the top and remove each line no rule needs any more. Claude Code's plain `/doctor` checks the setup, such as unused skills and plugins, the size of the instruction files and slow hooks. `/doctor prompt-audit` (2.1.283 or later) audits `CLAUDE.md` files, skills and other configuration for outdated or conflicting instructions.
- A fact about a model, such as its default effort or which pages report a refusal, goes stale with each release. Point the skill at the page that holds the fact instead of copying the fact into `SKILL.md`.
