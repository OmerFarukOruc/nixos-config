<!-- Copy this file, replace every <angle-bracket> cell outside the stop report block, and delete this comment. The finished plan passes every row of references/readiness-checklist.md. -->

# <Imperative title: what is true after this lands>

Readiness: <READY | DRAFT | BLOCKED with reason>
Revision: 1
Repository: <owner/repo> at `<full SHA>` on `<branch>`; local changes: <none | paths>
Landing: <repository delivery path, verification and any explicit stopping point>

## Outcome

<The failure or cost today. The behavior after the change. The behavior that stays unchanged.>

Bounds: <who uses it, who operates it, which processes write the same state at once, how much failure is acceptable>

## Sources

- <name> <version>, <URL>, <section> (official | community): <the fact this plan uses>
- <repo URL>@<tag> `<path::symbol>`: <behavior read from the source>
- <or: in-repo only: paths, with the imports checked>

## Current state

- `<path/file.ext::symbol>`: <its role>; <the one fact the plan relies on, true at the SHA above>.
- Convention: `<path/exemplar.ext::symbol>`: <what to copy from it>.
- Document: `<docs/file.md>`, heading `<heading>`: <the rule or sentence the change must obey or update>.
- Terms: <project word> means <definition the executor needs>.

## Decisions

- <One settled interface, default, error, ordering, or state owner, with the reason that prevents the likely wrong build.>
- Out of scope: <path or behavior left alone, and why>.

## Commands

| Purpose | Command (from `<config file>`) | Expected (copied from a run at the pinned SHA) |
| --- | --- | --- |
| Install | `<the install command a fresh worktree needs>` | exit 0 |
| Tests | `<cmd>` | <selected behavior and pass condition> |
| Gate | `<cmd>` | exit 0 |

## Slices

### 1. <Observable increment>

Blocked by: <none | slice n>
Commit: `<Conventional Commits subject>`
Operator: <none | activation step, owner and rollback>
Touch set: `<path>`, `<path>`
Interface: <none | produces `<signature>` | consumes `<signature>` from slice n>
Behavior:

- <An input and its output, a boundary, a failure, or an invariant. Each line can fail.>

Red: <caller command, working directory, observed baseline or NOT RUN / BLOCKED RUN with reason. Name any coverage gap, owner test and expected failure.>
Change:

1. Run the Install command, then `git diff --stat <pinned SHA> -- <every Current state and touch-set path>` and `git status --short -- <the same paths>`; they print no path outside the touch sets of earlier slices in this plan. <For a file another in-flight branch edits: `grep -n '<symbol>' <path>` prints the symbol.>
2. <Run the baseline. Extend existing coverage first where useful. For each new behavioral test observe the intended failure before implementation when possible, or explain the constraint and first runnable check.>
3. <Edit at `<path::symbol>`; what replaces what. Name the exemplar to copy.>

   ```<lang>
   <TARGET, as the readiness checklist defines it. Omit this fence when the edit has an exemplar.>
   ```

4. <Run Green and affected checks. Name the expected results and evidence paths.>
5. Commit the touch set with the Commit subject; `git status --short -- <touch set>` prints nothing.

Green: `<cmd>` prints <expected output, including the test names or output lines that prove each Behavior line>
Done when: <observable condition>

## Final gate

<Order checks and review per planning-guide.md, Verification design. Name required commands, pass conditions, artifacts, delivery boundaries and any manual check with owner and setup.>

## Stop conditions

- The drift check in Change step 1 prints a path outside the touch sets of earlier slices, or its `grep` prints nothing.
- A change needs a path outside every touch set.
- The Red run in Change step 2 prints other output than the Red line.
- Two sections of this plan disagree, such as a Behavior line and a Change step.
- A failed check invalidates the contract or requires authority outside the task.
- <This plan's own risk: the assumption that, if false, makes the plan wrong.>

Pause the affected step, reconcile the discrepancy and resume when resolved. Continue independent work. For an unresolved blocker report:

```text
Stop: <the stop condition, quoted>
Expected: <the plan text the run tested>
Found: <what the run or the code shows>
Evidence: <the command and its output>
```

## Residual

<P3 findings accepted without an edit, one line each with the row they fail. Otherwise "none".>

## Open decisions

<Each missing decision, options, evidence, recommendation and owner. For blocked checks include the probe and error or governing rule, effect on readiness and recovery. Otherwise "none".>
