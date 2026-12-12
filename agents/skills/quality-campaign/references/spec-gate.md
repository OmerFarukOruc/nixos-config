# Spec gate

Check whether the plans can execute together. Look for contradictory completion conditions, missing dependency edges and checks that prove syntax alone.

## 1. Brief

Include the repo, parent, child numbers, snapshot SHA and readiness criteria in the brief. Supply sanitized issue bodies and dependency metadata when reviewers lack tracker access.

The campaign passes only when:

1. Every child issue has one unambiguous implementation contract.
2. Every `Done when:` condition is simultaneously satisfiable.
3. Every prerequisite exists as native dependency metadata; body text is descriptive only.
4. No blocked issue carries the ready label.
5. Every claimed edge is necessary and every necessary edge exists, across write, read, drift, fixture, generated-artifact, public-contract, and persisted-format dependencies.
6. No child knowingly leaves another instance of its parent user story's defect untracked.
7. Every behavioral change has positive and negative proof in its `Behavior:` lines.
8. No acceptance gate rests only on line numbers, grep counts, total test counts, or manual observation where semantic automation is feasible.
9. No issue prescribes a deliberately broken intermediate state.
10. Each operational step names its authority, owner and recovery. Keep secrets out of issues.
11. Persisted formats and public API contracts have explicit compatibility rules.
12. An implementation agent can execute each issue without unstated context.

Record readiness per issue, each finding with severity and correction, and the minimum dependency changes.

## 2. Run

Apply the bindings to the combined plans. Use the criteria directly for self-review.

## 3. Triage

Verify every returned claim against the live issue bodies and code before acting. The gate gets the same skepticism as any other reviewer. Three outcomes, each recorded:

- **Confirmed**: fix the issue body. Use anchored, scripted edits that assert on every replacement, so nothing silently misses.
- **Refuted**: record the disproving evidence. Change nothing.
- **Not adopted**: outside the contract. Record the reason and handle unrelated findings separately.

Encode confirmed edges natively, remove spurious edges and prove the graph is acyclic. Read back the parent, labels and relations. Check minor fixes directly and repeat required review for material revisions or changed risk. Resolve blockers before dispatch.
