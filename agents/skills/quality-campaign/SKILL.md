---
name: quality-campaign
description: Create a verified GitHub issue campaign or implement and land its slices.
disable-model-invocation: true
---

# Quality campaign

Choose the requested stage. For an end-to-end request continue from creation through delivery.

- **create** audits the repository, verifies findings, publishes the authorized issue campaign and checks its plans. Read [references/create.md](references/create.md) and [references/spec-gate.md](references/spec-gate.md).
- **orchestrate**: execute a published campaign. One owner per slice in its own worktree, reviewed slice by slice, merged into an integration branch, landed on the default branch. Read [references/orchestrate.md](references/orchestrate.md).

Route a parent issue reference to orchestration and a new campaign to creation. Honor explicit stopping points. A plan or audit alone does not authorize campaign publication or implementation.

Roles. Every reference uses these exact words:

- **council**: reviewers contributing to the repository audit.
- **writer**: the coordinator or a delegated implementer.
- **spec gate**: readiness check across the published plans.
- **slice**: one coherent subissue with a named owner.
- **verdict file**: the written record that authorizes a scope exception or carries review findings back to a writer.

Read [references/bindings.md](references/bindings.md) before assigning roles. Apply `~/.claude/shared/reviews.md` to the audit, plans, slices and combined change.

## Invariants, both routes

- Audit every progress claim against a tool result from this session. Say what is not yet verified.
- Check every external CLI's flags with `--help` before its first use in the session. The bindings file may lag reality.
- Severity and acceptance come from reproduced evidence, never from which model reported a finding.
- Use `~/.claude/shared/testing-discipline.md` for coverage and verification. Include the pointer in writer briefs.
- Apply the necessity test to every finding before it becomes work. Rejecting a finding with a recorded reason is a normal outcome.
- Follow repository delivery rules within authorization. Seek permission for material consequences outside it.
- Report milestones with the parent link when published. Keep private evidence local. Record confirmed meaningful unrelated findings separately in an existing administered tracker after checking duplicates, or retain a local record. Keep them out of implementation.
