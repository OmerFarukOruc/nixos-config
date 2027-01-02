# enhance

Turns a rough draft into a clear prompt, and puts it in the prompt box.

- A copy, a separate `claude -p` run, writes the prompt with the `enhance-prompt` skill.
- After the first turn of a session, the copy reads the conversation from a file: your messages and Claude's replies without tool output, up to the newest 400,000 characters. In an empty session it gets the draft alone.
- The copy can read files and run commands to check facts. Its Edit and Write tools are off.
- The prompt is not sent until you send it.

The full description is in [agents/README.md, Mods](../../../README.md#mods). This page is the short version.

## Start a run

| You do | What happens |
| --- | --- |
| Type a draft in the box, press `ctrl+x b` | Runs on the text in the box |
| `/enhance <draft>` | Runs on the text after the command |
| `/enhance-fast <draft>` | Writes a follow-up in about 6 seconds, see [Fast rewrite](#fast-rewrite) |
| `/enhance-runs` | Opens the list of recent runs |

- `ctrl+x b` is the default chord. A rebind of the keybinding action `app:cycleDiffBase` changes it.
- The chord works only when no run is active and no result is waiting.
- It also needs the `/diff` panel closed and no survey above the box.
- With a result waiting, dismiss it first, or use `/enhance <draft>`. That drops the waiting result.
- An empty box, or `/enhance` alone, starts nothing. A toast says "Type the draft after /enhance".
- A long paste shows in the box as a label such as `[Pasted text #1 +5 lines]` or `[...Truncated text #1 +40 lines...]`. The chord then starts nothing, and a toast says to paste again, which expands the first kind of label. `/enhance <draft>` takes the pasted text as it is.
- One run at a time. A second start shows "An enhancement is already running".

## Fast rewrite

`/enhance-fast <draft>` is for a follow-up in a conversation that is still warm. It sends the session's last request again, with the short rules of [`fast-rules.md`](fast-rules.md) and the draft after it (`$.model.fork`). The model reads the conversation from the prompt cache, so the run is quick and cheap.

- It runs on the session's model at `low` effort. The Writer model and Writer effort settings do not apply; the turn time limit does.
- It has no tools and reads no prompting guide. Use `/enhance` when the prompt needs facts that the conversation does not show, such as which files exist.
- No cold reader runs, and the notes have no `Effort:` line and say `Cost: not reported`, because Claude Code gives a fork's tokens and no price. The run record holds the tokens.
- It runs the full copy instead, and a toast says why, when the session has no conversation yet or Claude Code has none to fork, the prompt cache has expired, or the model changed since the last turn. A fork after an expiry or a model change would pay the full price for the whole conversation. A reload of the mod forgets the last turn's model, so a model change just before it goes unnoticed.
- On a model that takes effort only per request, which the types of Claude Code describe and no run here used, the first fork writes the conversation to the cache again.
- **Revise** forks again. When the cache has expired or the model changed by then, the earlier prompt stays and a toast says so.
- An answer to a question of the fork also needs a warm cache. When it has expired while the dialog was open, the run fails and names `/enhance`.

Measured on 2027-01-02 with Opus 5.6: 14 follow-up drafts in a small invented repository, each rewritten twice by both commands in the same live session. Sonnet 5.6 and Gemini Neon High rated the prompts, and the draft as typed, from 0 to 100 without knowing who wrote them.

| | `/enhance` | `/enhance-fast` | The draft as typed |
| --- | --- | --- | --- |
| Mean rating | 81 | 90 | 87 |
| Serious faults named, in 56 ratings | 11 | 0 | 4 |
| Median time | 31 s | 6 s | |
| Median cost at list price | $0.35 | $0.02 | |

- `/enhance` lost most of its points on length and on tasks it added. It rated higher on a draft that was already clear, because it found that the named test would not catch the bug.
- The draft as typed rated 50 when the prompt was for a new session, and as high as a rewrite for a plain question or a clear request.
- In an earlier round, agents carried out the prompts of both commands for 7 drafts. The code of all 14 passed the checks of its task, and the two judges rated the finished work 91 for `/enhance` and 92 for `/enhance-fast`.
- `medium` effort rated the same as `low`. In one conversation of 212,000 tokens a fork took 5 s and $0.06.

## While it runs

A row appears above the prompt box.

- It shows the seconds so far.
- It shows the tool the copy is calling, and "cold reader" during the last step of a prompt for a new session.
- **Cancel** stops the run.

With no run and no result there is no row. One exception: after a cancel that put the draft back, the row says "Cancelled. The draft is back in the box" until the box changes.

### Questions

- The copy may ask a question in a dialog.
- Answer it, or press Esc.
- After Esc the copy goes on. It writes an `Assuming:` line into the prompt.

### Touching the box

The mod fills the box only when you left it alone during the run.

- Typing counts as touching.
- A slash command counts too, `/enhance-runs` included.
- After a touch, the prompt waits behind **Use prompt**.
- After a touch, a cancelled or failed run does not put the draft back. If the box no longer holds the draft, the first Up arrow brings it back.

## When the prompt is ready

The buttons, in screen order:

| Button | What it does |
| --- | --- |
| Use prompt | Puts the prompt in the box. Shown while the box holds something else |
| Copy prompt | Puts the prompt on the clipboard |
| Restore draft | Puts back what the box held before. Shown while the prompt is in the box |
| Send | Submits the prompt as your next message |
| Revise | Asks what should change. The same copy then rewrites the prompt, or a new fork after `/enhance-fast` |
| Notes | Opens the pane with the copy's notes and the prompt |
| Dismiss | Drops the result |

- You can also edit the prompt in the box and press Enter.
- A slash command sends the prompt when the prompt starts with that command, or when the prompt follows the command word, as in `/handoff <prompt>`.
- While the box holds something else, a message counts only when it starts with the whole prompt, as a paste of a copied prompt does, or equals your draft. Other messages leave the result waiting.
- **Dismiss** leaves the box as it is. When your next message starts with the whole prompt, the run record counts it as sent.
- Under the buttons are up to two lines from the notes: `Goal:` and `Effort:`.
- "Draft already clear, nothing changed" means the prompt equals your draft.
- **Cancel** during a Revise brings back the earlier prompt.
- Sending from the box during a Revise stops the Revise. The run record counts what you sent against the earlier prompt.
- A Revise that fails keeps the earlier prompt. A toast gives the reason.

### Up arrow brings back the draft

The chord submits nothing, so Claude Code keeps no history entry for your draft. The mod fills that gap once per run.

- A run ends ready, failed or cancelled, and the box no longer holds the draft.
- The first Up arrow then shows the draft instead of the newest history entry.
- Down puts back what the box held before Up, such as the enhanced prompt. Up, Up shows the second newest history entry.
- Claude Code keeps the draft in that place of the history until you submit a prompt. Until then, the newest history entry stays hidden behind the draft.
- An entry you pick from the history search (`ctrl+r`) right after a run is also replaced by the draft, once, because Claude Code reports the pick to the mod the same way as Up. Pick the entry again to get it.
- A new run, a prompt you submit, **Send**, **Restore draft**, **Put draft in box** or `/clear` ends the offer. **Dismiss** keeps it.
- If the box cannot take the draft, a toast says so, and the runs pane still has it.

### When the box is tall

In a fullscreen terminal, Claude Code gives the prompt box and the row half the screen together. A tall box takes all of it, and the row has no room.

- The mod then draws the same row in the conversation, at its end, above the box.
- This holds for a run that is going, a prompt that is ready, and a run that failed.
- When the box gets shorter, the row goes back above the box.
- If the conversation takes no row, a toast says why.

### The Notes pane

- It opens by itself on a terminal of 144 columns or more.
- On a narrower terminal, press **Notes**.
- It repeats the row's buttons.

### Keyboard

- `ctrl+x tab` moves the keyboard to the row above the box.
- While the row is in the conversation, `ctrl+x tab` moves the keyboard to the Notes pane instead, because Claude Code gives a row in the conversation no keyboard focus. The pane has the row's buttons, Cancel included while a run is going. With the pane closed, click the row's buttons.
- Tab walks the buttons.
- Enter presses one.

## Read the notes before you send

These lines in **Notes** tell you whether to trust the prompt:

- `Understood goal:` is what the copy thinks you want.
- `Cold reader:` is a second run of the writer model, with no tools and without the conversation. It says what it would do with the prompt, then names what the prompt relies on without explaining, or says "Nothing unresolved." It runs only on a prompt for a new session: the notes' `Receiver:` bullet says so, or without that bullet the notes that a Revise replaced say so, or else nothing was said to Claude in the session yet (a command such as `/model` does not count). Without the bullet, the mod adds a `Receiver:` line that names the receiver it took. The line is missing on a prompt for this conversation, and when that run fails or takes more than 120 s.
- `Not in the prompt:` names a path, URL or code span from your draft that the prompt lacks, in the draft's order. More than 5 of them, as after a pasted report, become one line with their count and the first 3.
- `Cost: $0.12, time: 34 s` is the last line. It says `Cost: not reported` when Claude Code gave no cost.

In the prompt itself, each `Assuming:` line is a guess the copy made for you.

## When a run fails

The row starts with "✗ Enhance failed:" and has **Retry**, **Details** and **Dismiss**.

| The row says | Do this |
| --- | --- |
| the writer model … does not exist, or this account cannot use it | Set Writer model in `/config` |
| the account's … limit is reached | Wait for the reset, or set another Writer model |
| the model refused; retrying will not help | Change the draft, or run it from a new session |
| the copy's turn did not end in … s | Retry, or raise Turn time limit in `/config` |
| this session's folder … was deleted | Restart Claude Code in an existing folder |
| anything else | Press Details for the full text and the copy's reply, then Retry |

- The draft goes back into the box when the box is empty and untouched. If the box then does not hold the draft, the first Up arrow brings it back, see [Up arrow brings back the draft](#up-arrow-brings-back-the-draft).
- A run that ends ready or failed sends a notification: "Enhanced prompt is ready" or "Enhance failed". A cancelled run sends none.

## Get a draft or a prompt back

`/enhance-runs` opens the runs pane.

- The card on top is this session's last draft, with **Put draft in box**. It appears after you start a run in this session.
- Below it are the 10 newest runs, newest first.
- Each run has two lines. The first has the outcome (✓ enhanced, ✗ failed, ○ for the rest), how long ago it started, its seconds and its cost. The second is the first line of the draft.
- A fact the record lacks, and a cost of 0, are left out. A cost under half a cent shows as `<$0.01`.
- **Copy prompt** is on each run that has a prompt.

## Settings

Three rows in `/config`:

| Setting | Default | What it sets |
| --- | --- | --- |
| Writer model | `claude-opus-5-6` | The model the copy runs on |
| Writer effort | `medium` | The copy's effort: `low`, `medium`, `high`, `xhigh` or `max` |
| Turn time limit (seconds) | 600 | How long one turn of the copy may take |

Changing a setting reloads the mod. A result that is ready is lost then.

## Run records

Each run that ends writes one JSON file:

```
${XDG_STATE_HOME:-~/.local/state}/enhance/runs/<start time>-<run id>.json
```

- It holds the draft, the prompt, the notes, the model, the cost and the turns.
- `route` says who wrote the prompt: `copy`, or `fork` for a fast rewrite.
- `earlierPrompts` holds each prompt that a Revise replaced, oldest first.
- Records older than 30 days are deleted when a session starts.
- The files hold your drafts and prompts as plain text.

`sent` says what you did with a prompt:

| Value | Meaning |
| --- | --- |
| `as-is` | You sent the prompt unchanged |
| `edited` | You sent it after changing it. `sentText` holds what you sent |
| `own-draft` | You sent your own draft instead |
| `dropped` | You dismissed it, or a new run or the session's end replaced it, and did not send it |
| `copied` | As `dropped`, after **Copy prompt** copied it, so you may have sent it in another session |
| `null` | The run failed or was cancelled, or the result is still waiting |

List the runs:

```sh
jq -r '[.startedAt, .seconds, .outcome.kind, .sent] | @tsv' "${XDG_STATE_HOME:-$HOME/.local/state}"/enhance/runs/*.json
```

## More

- How the copy runs, its permissions and every record field: [agents/README.md, Mods](../../../README.md#mods).
- Install on another machine: [Install enhance on another machine](../../../README.md#install-enhance-on-another-machine).
- The eval of the skill, with its cases, graders and commands: [evals/README.md](evals/README.md).
- The rules the copy follows: [`agents/skills/enhance-prompt/SKILL.md`](../../../skills/enhance-prompt/SKILL.md).
