# Readiness checks

Each row is the one statement of a rule the finished plan meets. The planner writes to
these rows while filling the template, then reads the plan as the executor will, cold,
and checks every row.

| Check | Pass when | Plan section |
| --- | --- | --- |
| Contract gap | Every interface, default, error, ordering, state owner, and compatibility choice the change needs is written down, and the Bounds line names the users, operators, concurrent writers, and how much failure is acceptable | Outcome, Decisions |
| Zero-context | Every decision, fact line, convention, command, `path::symbol`, and exemplar the planner used is in the plan; every edit and test names `path::symbol`, never "the relevant module". Implementation code left for the executor is not a gap | whole plan |
| TARGET | Each TARGET names a decision-sensitive construct, where it goes and what it replaces. Other edits name the symbol, exemplar and differences | Slices |
| Pasted text | Validate changed text with its parser or relevant check after related edits. Include required repository gates at their normal stage | Slices |
| Commands | Name setup, command source, working directory and expected result. Turn watch mode off and detect empty selections. Separate observations from predictions. Source any timeout or retry policy. Put commands containing pipes below the table in a fence | Commands, Slices |
| Proof shape | Map each Behavior to a caller run or test under `~/.claude/shared/testing-discipline.md`. Red records an observed baseline, NOT RUN with reason and first executable step, or BLOCKED RUN with probe or rule under Open decisions. For each new behavioral test specify the intended failure before implementation where possible and the passing result after. Green names the observable result. Include the evidence location and required review under `~/.claude/shared/reviews.md` | Slices, Final gate |
| Proof aim | Isolate the intended guard with controls where another mechanism could explain the result. A controlled double proves local behavior only. Integration claims exercise the real boundary | Slices |
| Slow proof | Identify costly checks, useful focused diagnostics and exact exclusions for unrelated changes in comparisons | Slices, Final gate |
| Baseline | A failure that exists before the change stays in the plan as baseline evidence, with the comparison that shows no regression | Commands, Final gate |
| Unfalsifiable criterion | Every Behavior line names an observable result that can fail; none names an implementation. A check that is not a test, such as a lint rule, a script, or a search, reports differently, in its output or its exit status, when the property it proves is absent, and the plan names which of the two it reads, because output or status it gives either way, such as silence with exit 0, proves nothing | Slices |
| Coverage | Every requirement in Outcome has at least one Behavior line, and every slice serves a requirement; no requirement or Behavior line rests on a vague word such as fast, robust, or clean | Outcome, Slices |
| Touch set | Every path the slice forces (test, fixture, lockfile, generated file, routed document) is in its touch set | Slices |
| Callers | For deleted, renamed or changed signatures, name the caller search and account for affected and unaffected paths. Batch wide migrations by contract | Current state, Slices |
| Slice independence | Each slice ships alone with CI green; each blockedBy edge names code the slice consumes or a file, fixture, or generated artifact both slices write; a producer slice and its consumer both write the exact signature: names, types, serialized fields, defaults, and error behavior | Slices |
| Boilerplate STOP | At least one stop condition names this plan's own risk, and the section keeps the template's stop report shape | Stop conditions |
| Placeholders | No `{{ }}`, angle-bracket cell outside the stop report shape or a pattern that Terms defines, such as `/<locale>/`, TBD, "handle edge cases", "similar to slice 2", or "as discussed"; no pointer at a conversation, an audit, or an un-inlined document; a Decision two slices share is written in both | whole plan |
| Secrets | Identifiers and credential types only (`order_id`, `*_hash`, "the API key in the `SERVICE_API_KEY` secret"); no secret value, token, or personal record; no tracker id in text the executor pastes into the repository | whole plan |
| Drift | The header names the full SHA and branch; every fact line is true at that SHA; the first Change step of each slice runs `git diff --stat <SHA> --` and `git status --short --` on every Current state and touch-set path, except a file that another in-flight branch edits, whose fact line gets a `grep` for its symbol instead; a document citation names path and heading, and a line only when that line is what changes | header, Current state |
| Sources | Every third-party surface has an official source with version and section, or the plan says `in-repo only` with the imports checked; every external fact in Decisions cites a Sources line; a surface with none is in Open decisions | Sources, Decisions |
| Judgment steps | Every step is an imperative, positive action, with a prohibition only as a guardrail paired with the action to take; every check is a command with its expected output; no step asks the executor to decide whether it succeeded or what to do next | Slices, Final gate |
| Manual check | A check no command can run names its owner, setup, exact actions, and pass condition, and stays NOT PROVEN until that owner observes it | Final gate |
| Out-of-scope creep | No step touches a path or behavior listed under Out of scope | Decisions, Slices |
| Operator steps | Every deployment or production activation carries an Operator line naming the step and its rollback | Slices |
| Length and format | Use plain Markdown and concise steps. Keep necessary evidence and omit whole code bodies and long excerpts | whole plan |

Grade each failed row with the severity and the class that the plan-review skill's
`findings.md` defines under Severity and Class (`~/.claude/skills/plan-review/findings.md`),
so the author and reviewers use one scale. Resolve substantive findings and record
accepted P3 findings under Residual. Use DRAFT during revision, BLOCKED for a
missing decision or unavailable required review, and READY when the checklist
and applicable review pass. READY concerns the plan alone.
