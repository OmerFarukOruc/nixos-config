# Revise a plan

Read this after a plan-review REVISE or an executor's stop on one of the plan's Stop
conditions. An executor's stop arrives as the plan's stop report (Stop, Expected, Found,
Evidence); treat it as one finding.

1. Read every finding, the current plan, and the code at the plan's SHA. For each
   finding, name in one sentence the assumption that failed, or reject it with the
   evidence. A P3 finding you accept without an edit goes under `## Residual`.
2. Keep the plan's title and its document. Increment Revision. Keep every settled
   decision the findings leave intact; Omer's approach stays unless a finding shows it
   cannot work.
3. Settle each new decision from repository evidence and narrowly targeted research,
   then change every slice, Behavior line, Red, Green, touch set, and Final gate step it
   touches. Recheck affected observations and label predicted outputs as expected.
4. Record the revised SHA and recheck facts whose files changed.
5. Add a `## Revision history` line at the end of the plan: the revision, the date as
   `DD-MM-YYYY`, as Linear and handoff prose use, the decision that changed, and the
   finding it answers. Earlier revision lines stay.
6. Run the readiness checks on every slice the revision touched, plus the Drift, Pasted
   text, Secrets, and Length and format rows on the whole plan. Return to step 4 of
   the skill for review and delivery.

When the approach itself is replaced, set Readiness to SUPERSEDED, point at the
replacement document in the first line, and start the replacement at Revision 1.

An executor's stop that names a drift between the plan and the code is a plan defect
until the code shows otherwise: fix the fact line, the decision, or the touch set, and
say which in the revision line.
