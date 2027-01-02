# Eval of the enhance-prompt skill

This folder measures the `enhance-prompt` skill (`agents/skills/enhance-prompt/SKILL.md`): each case is a rough draft, and the graders check the prompt and the notes the skill returns for it. Run it before you push an edit of the skill, as `agents/skills/enhance-prompt/MAINTENANCE.md` says.

A run bills the logged-in Claude account. On 2027-01-02 one pass of the 15 cases cost $5.76 for the writer (Opus 5.6 at `medium`) and $0.44 for the judge (Sonnet 5.6), and took 3.5 minutes with 4 cases at a time.

## Commands

Run them from this folder. `--out` names a new folder outside the repository, because it receives the drafts, the replies and the whole output of each run.

| Command | What it does |
| --- | --- |
| `python3 run.py selftest` | Checks the code graders on replies that must pass and must fail. Free. |
| `python3 run.py run --out <folder>` | Runs every case once and prints the table. |
| `python3 run.py run --out <folder> --only 'long-work-*' --reps 3` | Runs the cases whose name matches, three times each. |
| `python3 run.py run --out <folder> --skill-dir <folder>` | Tests the `SKILL.md` in another folder, such as a copy you are editing. The default is `agents/skills/enhance-prompt` of this checkout. |
| `python3 run.py run --out <folder> --no-prefetch` | Leaves the download of the three shared guide pages to the skill. By default `run.py` downloads them first and names them in the first message, as the mod does (`freshGuides` in `hooks/copies.ts`). |
| `python3 run.py report <folder>...` | Prints the table of finished runs again. |
| `python3 run.py compare <before> <after>` | Lists each grader whose result differs between two folders. |

## How a case runs

`run.py` starts the command that the mod starts for a draft: `claude -p --output-format stream-json` with the flags of `copyFlags` and the settings of `copySettings` in `hooks/copies.ts`, and the first message of `firstTurn` in `hooks/register.tsx`. It reads the denied tools and the permission mode from `hooks/copies.ts`. The settings and the first message are written out again in `run.py`, so change them there when you change them in the mod. The first message leaves out the mod's words about the session's transcript file, because a case has none.

- The copy starts in a new git repository made from `fixture/`, a small invented help desk app named harbor-desk. The fixture's tests and its `package.json` end in `.fixture`, and `run.py` removes that ending in the scratch repository. Otherwise `claude plugin test` would run the tests as tests of the mod, and GitHub would read the manifest as dependencies of this repository.
- The skill under test is loaded as a plugin named `enhance-eval` from a copy in the output folder, so the first message starts with `/enhance-eval:enhance-prompt`, and an edit of the skill during a run changes nothing.
- The draft and the conversation are written to `/tmp/agents/enhance-copy-<session id>/` and removed after the first reply, as the mod does. After a run, `run.py` removes the session files and the folders Claude Code made for the scratch repository. It starts git and `claude` without the `GIT_*` variables of its caller, so a run started from a git hook cannot reach the caller's repository.
- A reply the mod could not use gets the mod's one repair message. A `failed` block ends the run, as in the mod. A question gets the mod's answer for a dismissed dialog, unless the case expects a question.
- The cold reader does not run, so its cost is not in the table.
- A run that printed no result, ran out of time (600 s), was served by another model, reported no cost or crashed in `run.py` goes to `errors.jsonl` and gets no grade. `results.jsonl` holds one row for each graded run, with its cost, seconds, turns, tokens, the length of the draft and the prompt, and each grader's result and reason. `runs/<case>-r<rep>/` holds the stream of each turn, the reply and the judge's input and answer.

## Cases

`cases/<name>/` holds `draft.md`, `case.json`, an optional `conversation.md` in the form the mod writes (`## User` and `## Assistant` headings), and an optional `graders/` folder. The drafts are modelled on recorded drafts and rewritten with invented names, because this repository is public. Run `public-text-check` on each file of a new case.

`case.json` names what the mod would pass: `target` (the model), `receiver` (`a new session` or `this conversation`), `effort` and `mode`. `"guides_blocked": true` runs the case with no guide host in the sandbox's allowlist and an empty guide cache, the state the skill answers with a `failed` block. `expect` turns on code graders:

| Key | Grader |
| --- | --- |
| `kind` | The reply is a `prompt` (the default), a `question` or a `failed` block. |
| `receiver` | The `Receiver:` bullet names this receiver instead of the one in `case.json`. |
| `case` | The `Case:` bullet names this case. |
| `unchanged` | The prompt equals the draft, apart from white space. |
| `max_ratio` | The prompt is at most this many times as long as the draft. |
| `copied`, `not_copied` | The prompt holds, or does not hold, this text word for word. |

Every prompt also passes through the form graders (one closed `paste` block, and the `Understood goal:`, `Receiver:`, `Case:` and `Effort:` bullets in the forms the mod reads), and through `guide-verbatim`: a paragraph of a sample text on a cached guide page whose first 40 characters the prompt holds must be in the prompt whole. When the first message named downloaded guide pages, `no-shared-download` fails a run whose copy downloaded one of them again. It reads the copy's shell commands, so it misses a download whose URL is built from a variable, and it can fail a command that reads a cached page by a path relative to the guide folder. Its detail quotes the command.

## Grader files

`graders/*.md` applies to every case, and `cases/<name>/graders/*.md` to one. The frontmatter uses the field names of `claude plugin eval` graders.

- `type: regex` with `pattern`, `target` (`prompt`, `notes` or `reply`), `match` (`contains` or `not_contains`) and `flags` (such as `i`).
- `type: llm`, whose body is one criterion. The judge gets the draft, the conversation, the prompt and the notes, and answers pass or fail with a reason. It runs without tools, user instructions or a session file. A judge answer that cannot be read marks the run `grader-error` and puts it in `errors.jsonl` instead of failing the grader. So does a guide cache that holds no guide page, which `guide-verbatim` needs.

## Limits

- One pass is one sample of each case, and a grader can change its result between two samples of the same skill: on 2027-01-02 two runs of `obsolete-phrases-and-ambition` on one skill passed `form-effort` once and failed it once. Rerun a case with `--reps 3` before you act on one changed result. `compare` prints how many repeats passed on each side.
- The judge is one model with one vote. Read its reason in `results.jsonl` when a rubric grader fails.
- The fixture is small, so cost and time are lower than in a real session with a long conversation. Compare passes with each other, not with the run records.
- `claude plugin eval` is not used, because it cannot set the copy's effort, permission mode, sandbox settings or working folder (Claude Code 2.1.358).
