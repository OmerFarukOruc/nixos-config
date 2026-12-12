---
name: test-audit
description: "Audits test quality, duplication and lost coverage read-only. Applies repairs or consolidation only when requested."
disable-model-invocation: true
---

# Test audit

Read `~/.claude/shared/testing-discipline.md` and the repository testing policy first. Default to a read-only audit of the requested scope, or the whole suite if unspecified. Keep records in scratch space. Leave code, tests, configuration and delivery state unchanged unless explicitly authorized. Record incidental findings under Working in `~/.claude/shared/core.md`. Check paid-run approval before any billed work, including setup and repetition.

Work locally unless delegation helps and is permitted. For delegated work use the applicable role in [references/prompts.md](references/prompts.md). Assign disjoint ownership and verify returned evidence. The same steps apply when working alone.

## 1. Baseline

Record the requested revision or current checkout and relevant local differences. Inventory tests, generated cases, end-to-end scripts and gate commands from runner discovery, source and CI. For a preservation audit identify both revisions.

Use existing valid results or safe, impact-based runs. Record what ran, failed or remains unknown. Investigate differences in generated inputs, filters and environment before attributing a failure to the product. A failing test may be correct.

## 2. Lanes

Group large suites by production owner. Assign each file or script once, including shared setup, and note cross-area dependencies. A small scope needs only one group.

## 3. Ledger

Trace each declaration through setup, assertions and the production path. Record location, contract, regression, decision and evidence. Group table cases only when the decision and evidence match.

- **R** retain a distinct proof.
- **F** repair a weak scenario or assertion. Name the missed regression.
- **C** consolidate into a named keeper. List assertions to carry over.
- **D** delete only with evidence for every surviving proof or the absence of a contract.

These are recommendations. Flag uncertainty and retain disputed coverage. Reconcile the record with the inventory and disclose omissions.

## 4. Layer plan

Compare across groups. Check whether apparently duplicate tests protect distinct transports, failure paths or lifecycles. Trace fixture shortcuts, earlier guards and fallback paths. Identify callers before proposing removal of shared support. Verify proposed coverage transfers against actual assertions.

**For an audit alone, skip cutover and enforcement.** For previously changed tests, perform the read-only preservation review, then report. Otherwise report now.

## 5. Cutover

Only for requested changes, recheck decisions against current source and preserve intervening coverage. Coordinate shared fixtures through one owner. Follow the discipline for new tests, selective mutations, deletion evidence and affected checks. Keep valid failures visible. Apply the repository's required gates, review and delivery workflow within the requested stopping point.

## 6. Preservation review

Map each displaced regression to its final assertion or evidence the contract ended. Check the path still reaches that assertion. Use existing run evidence and safe read-only checks during audits. Mark uncertain transfers explicitly. During authorized changes, use targeted mutations where doubt remains and restore lost proof before delivery.

## 7. Keep it from coming back

Recommend prevention only for demonstrated recurring problems. Implement it only within authorized scope. Prefer existing runner settings for objective checks and document repository-specific pitfalls where maintainers already look.

## Report

Lead with material findings, affected behavior and source locations. Distinguish proposed changes from completed ones. Summarize scope, evidence, gaps and limits, then link the detailed record. Counts help locate risk. They do not establish preservation.
