# Testing discipline

Read the repository's testing policy first. It governs project details and may tighten the paid-run rule below. Use this guide for test plans, implementation, audits and reviews. Apply it over conflicting skill defaults. Audits and reviews report findings without changing the project unless changes were requested.

## Choose the verification

Identify the outcome the user or caller needs and the material regressions the change could introduce. Match each to the cheapest convincing observation. A local fix may need one real invocation. For a workflow across processes, storage or services, follow it end to end. Stop once the outcome, risks, requested checks and mandatory gates are covered.

## Large tests on a live service that bills by use need approval

Before a large test against a live service that bills by use, such as a cloud database, a queue, or a paid API, present Omer with its cases, estimated billed usage, estimated cost, and cleanup plan.
Wait for his explicit yes, unless the whole run stays within a limit he has set for that service.
Include setup, staging, index maintenance, replacement, cleanup, and failure or retry paths in the usage estimate; mark assumptions and unknowns.
A bulk import, a restore rehearsal, a large fixture, and a load test are large, even on disposable resources or within an included allowance, and so is a test above the threshold the project's testing policy names.
If the usage cannot be bounded, keep the run local until the estimate is ready for approval.
Approval to implement a change or run its tests does not authorize these remote runs.
Approval covers only the described cases and budget; seek a new yes before expanding either.
Use the local vendor runtime for development and regression checks while approval is pending.
The project's own testing policy names the unit to estimate, such as rows written on Cloudflare D1, the flag that caps it, and any threshold.

## The end-to-end scenario

Enter through the actual client, launcher or network namespace the claim depends on. Choose conditions that expose the risk, such as existing state, partial writes, concurrent clients or realistic input size. Check the resulting state through the consumer. A successful start proves startup alone.

## The artifact

Keep a redacted rerun command, revision or diff, environment, inputs, expected outcome and captured result together. Save the relevant log, response, state or screenshot where the reader can inspect it. Confirm the intended cases actually ran. A filter can select nothing and exit successfully.

Trust a valid cached result when its inputs and environment still match. For fresh observations such as reproductions, timing, mutations and live state, bypass result caches at every layer. For example, pair Turbo's `--force` with Go's `-count=1` and check the log for replay markers. Use single-run mode.

## Running end-to-end tests

Select by impact across callers and files. Include consumers of shared fixtures, generated inputs, config and dynamic lookups. Expand to the full suite when the impact is broad or uncertain. Keep required gates and explicit checks. After edits, repeat affected checks on the final version. Schedule expensive proof after review fixes, or after deployment when the claim requires it.

## Probes that start a process

Give each run a unique scratch directory. Track owned processes, including detached servers, by PID and verify ownership before stopping them. On Linux check the working directory or a run-specific environment marker without dumping the environment. Clean up on success, error, SIGINT and SIGTERM. When changing cleanup, interrupt a run and verify its processes and listeners are gone.

## Isolated tests

Add worthwhile coverage autonomously within scope. Prefer extending an existing case. Use an isolated test when it catches a distinct local regression reliably, such as a boundary value or a hard-to-trigger failure. Respect explicit limits on adding tests.

## Bug fixes

Reproduce the defect through the real caller and repeat the same action on the fix. Find why existing coverage missed it. Repair the scenario or assertion that should have caught it, or add a focused regression case when it earns its place. Retain both observations.

## The single test

Name the requirement and the regression the assertion catches. For each new behavioral test, run it before implementation when possible. See the intended failure after setup, then see it pass on the change. For a missing entry point, expose just enough to reach the assertion. A build or fixture error counts only if it is the defect. If a before-run is impossible, explain why and record the strongest available control.

Use distinguishable inputs to expose swapped fields and check relevant limits on both sides. If a fallback could produce the same result, distinguish paths with an observable signal or a control run with the feature disabled. Narrow the claim if the paths remain indistinguishable.

## One owner per contract

Find the closest existing assertion. Extend its table or fixture first. Keep case inputs and expected values together. A second layer earns coverage for a distinct risk such as serialization, ordering or lifecycle. Compare regressions across files before calling anything redundant.

## Prohibited test kinds

Repair these when they affect the work. Apply the evidence rule below before removing coverage.

- **Tautologies and platform checks** pass by construction or exercise only the framework. Derive expectations independently from a requirement, worked example or separate artifact.
- **Change detectors** pin private structure, SQL text, log wording or call order without a consumer requirement. Check the promised outcome. A call count matters when the contract itself promises exactly one delivery.
- **Weak or missing assertions** accept a wrong result. Check the promised values or error, beyond a status, count or capability flag when it promises more.
- **Misaimed negatives** pass at an earlier guard or before work starts. Satisfy earlier guards and observe the relevant in-progress or completed state before asserting absence.
- **Fabricated scenarios** assume the producer emitted an impossible receipt or state. Trace the actual producer before claiming the workflow works.
- **Tombstones, duplicates and metric-only tests** lack a distinct regression. A retired endpoint required to return 410 still has a consumer contract.

## Contracts that stay

Keep independent API, protocol, storage, migration, security, default and generated-output contracts. For example, compare tables created by migrations with the separately maintained backup list. Copying that list into the expected value loses the independence. Read files when consumers depend on their contents. Use lint for source conventions.

For races, observe overlap at a blocking point such as a lock held by another process. Starting requests together alone cannot establish overlap.

## Cross the real boundary

Prefer real dependencies. Controlled clocks, stubs or fakes can isolate local decisions such as handling a timeout. State what the double controls. To claim integration, exercise the actual dependency and observe its effect. A vendor emulator proves only the behavior exercised there. If access is missing, keep useful local coverage and identify the unconfirmed integration and blocker.

For offline claims, isolate the network, control inherited proxy and credential settings and verify the recorder detects a positive control on each relevant transport. For time buckets, use a unique key and freeze time or start in a fresh window that covers the run.

## Unlanded code runs on scratch state

Redirect HOME, XDG directories and app state to disposable locations, including through launchers. Keep live databases and user configuration untouched. Follow repository procedures for authorized proof requiring a real host.

## Wait for the state the assertion reads

Await the actual event or poll the resulting state with a deadline and report the last observation on timeout. A fixed delay belongs where delay is the input, such as a timeout scenario.

## A test owns its resources

Use per-run directories, databases, queues and locks. Let listeners bind port 0 and read the assigned port, or pass a bound socket. Picking a free port before binding leaves a race. Isolate fixed names in separate namespaces or instances. Respect documented serial constraints. For isolation fixes, compare concurrent copies and confirm each ran its intended cases.

## Changing and deleting existing tests

Follow affected coverage across files, including paths a simplified fixture bypasses. Make cheap adjacent improvements when useful. Keep unrelated cleanup separate.

- Retain, repair, consolidate or remove based on the regression each assertion catches. Before dropping any proof, record the surviving assertion and evidence it catches each displaced regression, or show why the contract no longer applies. Keep uncertain coverage. When the repository's testing policy sets a budget and names what the suite must cover, that policy decides instead: delete coverage outside it without a record for each test, and name the deleted areas in the pull request. Check remaining users before retiring orphaned support.
- Use a **caught mutation** selectively when existing proof is uncertain, especially across layers or guards. In an authorized isolated copy, introduce a realistic regression, observe the named assertion fail after setup, restore the exact original bytes and verify a passing rerun. If it survives, check reachability and competing guards before diagnosing a gap.
- Investigate failures before changing expectations. Preserve valid assertions against product bugs. For a suspected flake, follow [flaky-load.md](flaky-load.md) for reproduction, causal evidence, confirmation and temporary quarantine.

## Report format

Lead with the observed outcome and remaining risk. Give the key evidence and a path to reproducible details. Keep before/after results, displaced coverage, relevant controls, flaky-run counts and limitations in that record. State what a blocked check leaves unconfirmed and why.

## Enforcement

Use metrics to locate risk. Only explicit user or repository thresholds gate delivery. Add enforcement for a concrete recurring problem with a reliable objective check, such as a runner's built-in ban on focused tests. Leave judgment about coverage to review.

## Example

A controlled timeout followed by a successful response can prove the client returns the retried value. To claim recovery after a database restart, interrupt a real connection, observe the failed attempt, restart the database and verify the client returns the expected row.
