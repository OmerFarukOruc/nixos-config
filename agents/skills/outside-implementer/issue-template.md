# Issue template

The text below the line is the issue body. Replace each `<placeholder>`, keep every section, and write for a model that knows nothing about the repository or the maintainer's machine. The watch list at the end stays as it is; the skill also reads it for reviewer briefs, where each item is a thing to look for.

---

## Goal

<The outcome in one paragraph: what is true when the work is done, why it is wanted, and what must stay unchanged, such as production behaviour.>

You work alone on your own machine. Nobody answers questions in your chat; the pull request is the only channel (see "Reporting and waiting"). This issue and the repository's own docs hold everything you need. Make reasonable, reversible assumptions to carry the work forward, and state them in the PR. The work stops early in one case only: you cannot push a branch to `<owner/repo>`. Then say so in a comment on this issue that starts with the line `**From: implementer**`, and stop. Every other obstacle affects one command or one part, and the rest of the work goes on.

## Scope

- In scope: <the components, scripts, tests, workflows and docs the change covers, by path>.
- Out of scope: <paths to leave alone, with the reason>.
- Fallbacks: <each fallback allowed where the preferred way cannot work, in order of preference, or that none is allowed>.
- Find the rest with: `<a search command>`.

## Read first

1. `<the repository's agent instructions>`. They are written for agents on the maintainer's machine. Follow their conventions and their rules on tests, docs and secrets. Skip these steps, which are the maintainer's: <every maintainer-only step by name, such as the gate, the landing script, the reviews, design reviews and deploys>.
2. <Each doc the change depends on, with the section to read.>
3. <Each public reference page of a platform feature the change adopts.>

## Constraints

- Use the `gh` login your machine already has. Push a branch to `<owner/repo>` itself, never to a fork, and open the PR against `<default branch>`. Never push to `<default branch>` and never merge. <What a merge does to production.>
- You get no secret and no cloud login. Run nothing against a live account or system from your machine: <the commands that would, by name>. The coordinator runs every live check<: name the checks it will run on the PR and the scripts of the PR they use, or say there are none>. If a command asks for a login or an account, stop using that command and note it in the PR.
- <What each push to the PR starts on GitHub, which ref those workflows take their scripts from, and so what a green run proves and what it does not. How to watch the runs, and that a failure your change caused is yours to fix.>
- Follow the repository's conventions: <indentation, commit and PR title format with an example>. Leave AI attribution out of commits, the PR and the code.
- Keep private values out of the PR body, the comments and new docs: <which kinds, such as account and resource ids>. Refer to where the repository already keeps them.
- Keep the existing checks. When a test or guard reads something the change moves, make it read the new source. A check may change only where the fact it checks has moved.
- Reuse the repository's existing helpers by changing them, and update every doc that describes a command or file you changed.
- <Each further constraint of this task, with its reason.>

## What you can run

You do not have the maintainer's tools: <list>. Do not install them or try to run them. The maintainer's machine runs the full gate before merge.

You need <runtime and package manager versions>. None of the commands below connects to a live account<; name the ones that read a package registry>.

First run them once on an unchanged checkout of `<default branch>` and keep the results as your baseline, so you can tell a failure that already exists from one you caused. Then run them on your branch and fix what fails because of your change:

- `<command>`: <what it checks, and any case that cannot pass on your machine>

Before you call the work done, run all of them on the final commit. Sort each one that did not pass into one of three groups, with its reason: caused by your change (fix it), already failing on `<default branch>` (the baseline shows it), or could not run here.

## Prove it

<The observable proof that the outcome holds and nothing else changed, as steps: what to record before the change, what to produce after it, and what to compare. Name every field or behaviour the comparison covers.>

Put a summary of the proof in the PR body. Name each difference and why it is harmless, or say there is none.

## The pull request

Open one PR against `<default branch>`; a draft opened early (see "Reporting and waiting") is that PR. Start its body with the line `Issue: #N`, where N is this issue's number, which is how the coordinator finds it. Write the body for a maintainer who has not followed your work. By the time you report it ready for review, it includes:

- what changed, by component and by path through the system;
- the proof from "Prove it";
- each fallback you used and each part you left unchanged, with the evidence;
- each assumption you made;
- the result of each check from "What you can run", sorted as described there;
- what merging does that a revert of the PR cannot undo, such as a one-way change on the platform, or that there is none;
- what the maintainer must do by hand after merge, with exact commands, each marked as run or as taken from docs.

## Reporting and waiting

The coordinator is an agent on the maintainer's machine. It runs the gate, has independent reviewers read the PR, and posts findings as PR comments. You, the coordinator and the maintainer may all appear under the same GitHub login, so the author of a comment tells you nothing. Go by the first line:

- Start every comment you write with the line `**From: implementer**`, followed by a blank line.
- Act only on comments that start with `**From: coordinator**` or `**From: maintainer**`.

Report on the PR, not in your chat:

- After each push to the PR's branch, comment with the head commit, what changed, the checks you reran with their results, and either "Ready for review" or what you are still working on.
- Open the PR as a draft as soon as you take a decision that shrinks the scope, or meet one that only the maintainer can make, such as one that changes production behaviour or needs an action on a live system. Put the decision at the top of the body with the options and your recommendation, say in a comment that it is there, and keep working on everything that does not depend on it. An answer may arrive as a comment, so from the moment the PR exists, read its comments before each push. If none has come when only the part that depends on the decision is left, go on with your recommendation where it is reversible; otherwise report the rest ready for review and leave the decision open at the top of the body.

After "Ready for review", keep checking the PR every 5 minutes with `gh pr view <n> --json comments,state`. A review round can take the coordinator hours, so an empty check is normal. Act on the findings a review comment lists under "Must fix" and "Should fix" and on explicit requests; an "Unproven" item and any other coordinator comment, such as live check results, is information. Answer each finding with a new commit, never a force-push, rerun the checks the fix affects, update the PR body, and comment as above. There are two review rounds, and a round-2 fix comes back when it fails its check. Keep checking until a coordinator comment says "Review finished" or `state` is `MERGED` or `CLOSED`, then stop.

## Working approach

Bias towards action, and persist until the task is complete. Do not stop at a plan or a partial result while an authorized next step remains. Before you report the PR ready for review, check that it covers every item in Scope, and that each claim in the PR body is backed by output you saw on the final commit.

## Watch list

Earlier work of this kind went wrong in these ways. Meet each requirement, and say in the PR body how.

1. **Fallbacks.** Take a fallback this issue allows only after a docs passage or command output shows the preferred way cannot work, and quote it. The central component gets the preferred way first.
2. **Platform rules.** For each platform feature the change adopts, read its public reference page to the end, including limits and transitions that cannot be undone. State what the change does to rollback and to a revert of the PR.
3. **Tests.** A test you change still fails on the fault it caught before. For each changed assertion, name the fault it catches now.
4. **Guards.** A check reads the artifact that ships or runs, never a copy or a second derivation of it.
5. **Claims about CI.** Say what a workflow run proved by what it ran, including which ref its scripts came from.
