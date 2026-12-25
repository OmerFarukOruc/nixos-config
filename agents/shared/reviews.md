# Reviews, audits, and closing work

## Review risk and routing

The coordinator chooses the review for the whole landing change, including tests, configuration, generated output and integration. Apply explicit user and repository requirements. A repository's own review rule replaces the reviewer counts, models, efforts and rounds on this page, Dudu's turn included. Judge the consequences of a mistake, uncertainty, reach and recovery cost.

- **Small** work with understood effects and easy reversal gets a self-review.
- **Consequential** work gets one independent reviewer. Examples include changes to shared behavior, delivery gates or contracts with other systems.
- **Critical** work gets two independent reviewers. Examples include changes that could expose secrets, lose durable data or break recovery across a fleet.

Use the higher level when material uncertainty remains. File size, line counts, duplication and complexity measurements guide inspection. Only an explicit user or repository threshold makes a metric a gate.

Start each independent reviewer fresh, with the same fixed target, intended behavior, applicable constraints and scope. A reviewer must run a model line no implementer used: another family, or another line of the same family, such as Sonnet for work Opus wrote. Prefer another family when one has quota. For code reviews include the body of `~/.claude/agents/code-reviewer.md` and this procedure in every brief, or give accessible paths. When one reviewer covers a whole large branch, say in the brief that it is the only reader and covers the full range, because that procedure otherwise lets it return only `TOO LARGE` with a list of slices. When a reviewer lacks a required capability, supply a fixed snapshot and run the missing checks separately. For native Codex reviews select the code reviewer role for consequential work and the critical reviewer role for critical work. For a Codex CLI review use `gpt-6.3-astra` at low effort, as Omer chose, at every risk level. For Gemini reviews default to Neon High. Helium XHigh is also eligible. For other CLI reviews aim for high effort on consequential changes and extra high on critical ones. Use the closest supported level within the limits in `core.md`. Another version, effort or client of the same model line does not qualify. Critical reviewers must also run different model lines from each other, and at least one comes from a family outside every implementer's. Keep their work separate until both have reported. The coordinator assigns all passes and slices. Reviewers perform only their assignment.

Prefer families outside **all** contributing families. If necessary, map each contribution and the integration work to the model lines that implemented it. Split by contribution, even within a file. Include who authored the glue, resolved conflicts or changed behavior at the boundaries. Review the combined behavior explicitly. Each part, including integration, retains the full review count for the change. Exclude every model line that implemented that part, count only distinct eligible model lines per part, and keep the outside-family reviewer for a critical part. When attribution is unclear, count all possible contributors. A file split alone proves no independence.

A consequential or critical change in a pull request in Dudu's owner list, with no part written by an OpenAI-family model, gets Dudu as its first independent reviewer through the `dudu-review` skill, which holds the owner list and says when to ask.

Try other eligible models or providers within the authorized limits when a reviewer is unavailable. Record the target, scope, implementing model lines, reviewer model lines and report for each part. Missing required coverage blocks delivery. Report the gap and failed attempts. A launch, transcript match or partial report cannot fill it.

## Verification

Start applicable gates and independent reviews on the final candidate together where practical. Keep mandatory checks. For mechanical changes, record the producing command, paths and comparison that shows equivalent behavior. Inspect any difference it cannot explain. Equivalence informs risk and saves manual inspection of proven repetition without waiving required review.

Check each finding against the source or a run. Record the fix and evidence or the reason for rejecting it. Compare revisions with `git range-diff <base>..<reviewed> <base>..<final>` and inspect changed or added commits with `git show <sha>`. For working trees compare the snapshots directly. Sort each confirmed finding as minor or serious. A serious finding could cause the harm that set the change's risk level, such as a wrong install, lost data, a broken gate or a check that passes falsely, or its fix changes the design or scope. Fix minor findings, verify each fix yourself with a run or a read, and deliver without another review round. Send only the fixes of serious findings to one more independent review, scoped to the fix commits and the code they touch, with fresh eligible reviewers at the change's risk level. A round that finds only minor problems ends the reviews. Include any new implementers in the model-line map.

Before delivery, reconcile head movement, confirm coverage of the final candidate and rerun affected checks and mandatory gates as required. Keep valid cached results where inputs match unless a fresh observation is needed. Stop once the requested behavior and material regression risks have evidence and required reviews and gates are complete. Apply the same criteria to campaigns and planned units.

## Reviews and audits

Keep the reviewed state read-only. Audit test quality against `~/.claude/shared/testing-discipline.md`. Separate confirmed unrelated findings from the verdict and follow the shared reporting rules for incidental findings during audits.

- Pin the merge-base and head SHAs for a branch review. Read assigned files in full, generated files as diffs and oversized or `by hunks:` files by widened hunks and relevant uses. Account for mechanically proven repetitions under Verification. Recheck the target before reporting.
- For a plan, spec, report or PR body, compare names, dates and numbers throughout. Quote contradictions with locations. Reproduce material numbers from their sources. Check filters, aggregation and units, such as step versus job time or pooled versus per-run rates.
- For a repository audit without an explicit revision, run `git fetch` and pin `git rev-parse origin/<default-branch>`. Report that SHA. If the checkout differs, use `git archive <sha> | tar -x -C <scratch-folder>` and build there when inspecting compiled classes. Measure partial document coverage with `wc -c` on the ranges and whole file.
- Prove dependencies from compiled classes or syntax trees, such as `jdeps -verbose:class -filter:none` or Python `ast`. Check class files separately for annotation arguments that `jdeps` misses. Where only text search is available, explain its limits. Keep the command and output path beside each claim. Exclude unproven claims from the verdict and name the check that would settle them.
- For a coupling audit of a repository by Suh's Axiomatic Design, follow the steps of `~/.claude/reference/axiomatic-design-audit-prompt.md` yourself. When Omer wants the audit from a chat model, give him that file's text in a `paste` block with the repository link filled in.
- When a plan or handoff supplies a patch that deletes Python tests or dead code from a list, check the patch with `removed-defs <base> <head> --ids <file>`. Compare its lists with the plan and read the entries under `read these`. This covers the deleted hunks. The command shows what the diff removes. It does not show that a removal is safe or that no helper is left unused, so the cover check and the unused-name check stay. Read every other diff in full.
- When a change skips, carries over, or removes a check, its review names the failure that check caught and what catches that failure now. A docs-only skip that removes master's re-run of the tests must say which check still catches a file missing from the path list.
- When a change adds a step or a check to an unattended path (a timer, a bot's commit, a hook that runs on such a commit, agents left running while Omer is away), its review names what happens when that step fails and who sees the failure. Before leaving agents running on devbox while Omer is away, read `~/.claude/reference/unattended-agents.md` for each known failure point and what handles it.
- When a change hardens one copy of a repeated pattern, search for the other copies. An unhardened copy is a finding in the same review.
- Confirm a check-then-act race across two connections or transactions as a bug only when a feasible interleaving produces an invalid state or unintended side effect and no structural guard prevents it. Treat idempotence as counterevidence only when it prevents that specific outcome. Without a demonstrated invalid outcome, report the unresolved concern as a design smell.

## Closing issues

- Close an issue or a planned unit as covered only when the run, or the file and line, shows every clause of its end state. A residual that the evidence itself names keeps it open.
- When a PR fixes part of an issue's checklist, rewrite the issue body to hold only the open items, each restated with its current state, and one line naming the PR that fixed the rest.

## Benchmarks and measured optimizations

- Before a benchmark that uses a solver or a browser, confirm their actual settings. An altered harness cannot establish production behavior. Use an existing environment or clean up generated state. A redirect, login page, or unavailable service is not UI evidence.
- When reporting a measured optimization, separate automated runtime from operator time, break it down per phase, and disclose any regression.
