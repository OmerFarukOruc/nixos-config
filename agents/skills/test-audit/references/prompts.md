# Subagent prompts

Give each worker the relevant role below, repository, scope, revisions, assigned files, evidence location, allowed commands and limits. Include the shared instructions in each assignment. Use separate scratch outputs and check them against source before accepting conclusions.

Read `~/.claude/shared/testing-discipline.md` and the repository testing policy. Respect paid-run limits. Work read-only except for a specifically authorized lane writer. Keep reports in the assigned scratch location. Do not delegate further without explicit authorization. Return evidence paths, unresolved checks and their blockers.

## Ledger agent

Trace each assigned test through setup and production code. Compare runner discovery with declarations, including loops and table cases. Record location, name, contract, regression, R/F/C/D recommendation, target assertion and evidence. Identify missing cases and uncertainties. Account for every assigned declaration.

## Layer plan agent

Check the ledger against source and actual callers. Compare boundaries and name the keeper for each proposed transfer. Record distinct risks, assertions to carry, remaining proof for deletions and consumers of shared support. Return corrections separately.

## Lane writer

Use only for requested edits. Supply the owned workspace, allowed paths, plan and stopping point. Reconcile the plan with current code. Preserve affected coverage across files. Record intended failures and passing runs for new behavior where possible, selective mutation evidence and each displaced proof. Run affected checks. Report changes, results and work outside ownership to the coordinator. Leave delivery to the coordinator.

## Preservation reviewer

Compare old and final assertions at the supplied revisions. Follow moved tests by behavior and inspect earlier guards. For each displaced regression, cite the final proof, justified retirement, confirmed gap or uncertainty. Explain what evidence would settle disputed cases. Leave code and project state unchanged.
