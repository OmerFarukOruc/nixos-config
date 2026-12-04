# Night file

- Session: <session id>
- Host: <hostname>
- Folder: <absolute path of the night folder>
- Repository: <absolute path of the main checkout>: <path of its docs/agents/away.md, or none>
- Left: <UTC, RFC 3339>
- Return: <UTC, RFC 3339>
- Cap: 3
- Goal: unarmed
- Finished: no
- Updated: <UTC, RFC 3339>

Write one Repository line for each repository the queue touches. `Cap` is the number of landings this host's sessions share; it is lower than 3 only when the user split the 3 with another host.

## Queue

States: `open`, `done`, `killed`, `waiting`, `unfinished`.

| # | Item | Done when | Kill when | State |
| --- | --- | --- | --- | --- |
| 1 | <item> | <check> | <for an experiment, its measure and the result that kills it; else none> | open |

## Answers

- <question asked before the user left>: <their answer>

## Rules

SESSION, FOLDER and CAP below are the header's `Session`, `Folder` and `Cap`.

- Work the Queue in order and nothing outside it. A change no item asks for stays out.
- Before you start an item and before you take a slot, check that `FOLDER/returned` does not exist. When it exists, the user is back: start nothing, take no slot, mark each remaining item `unfinished` and finish.
- An item that needs the user becomes `waiting`: write its prepared step under Needs you and take the next item.
- An item that changes files gets its own branch, so one wrong assumption stays in one change.
- Mark an item `done` only after its Done when check ran and passed, and record the command and its result.
- While an item waits for an event, such as a CI run or a deploy, wait with a command that ends on that event instead of ending the turn.
- At most CAP changes land in one night across this host's sessions, so the user's review stays short. Before a landing, take a slot: run `(set -o noclobber; echo "SESSION item N" > "FOLDER/landed-1")`; when it fails because the file exists, try `landed-2`, and so on up to `landed-CAP`, and stop at the first that succeeds. When none succeeds, leave the change open. When your landing then fails and the change is not on the default branch, delete your own slot file and record the change under Open changes.
- A landed change records the checks that ran. With a profile, it also records the profile's measure, after the profile's proof that this commit is deployed, and the profile's limits bind every item. A red gate, a failed or waiting deploy, a rollback or too little traffic is recorded as that, with the commit.
- An experiment ends as a change, or, when its Kill when result shows, as one line under Killed.
- After each item, bring its Queue state, the Report and `Updated` up to date, so a paused session leaves a true file.
- At the Return time, bring the item in progress to its next safe point, start no new item, and mark each remaining one `unfinished`.
- To finish, fill the Report, set `Finished` to the current UTC time, and print the Report whole in the conversation. Then mark the goal achieved when the caller has a tool for that (Codex: `update_goal`), and stop.

## Report

### Needs you

- <item #>: <the prepared step, command or question>

### Landed

- <item #>: <commit or merged PR>, slot <n>; checks: <command and result>; measure: <value against baseline, or why there is none>

### Open changes

- <item #>: <branch or PR>; checks: <command and result>; why it did not land

### Done without a change

- <item #>: <result>; check: <command and result>

### Killed

- <item #>: killed because <reason>

### Decisions made alone

- <decision>; weighed: <trade-off>; reverse with: <step>

### Unfinished

- <item #>: <state reached and the next step>
