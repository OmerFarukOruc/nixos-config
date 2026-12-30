---
name: model-consult
description: "Choose, run and verify a second opinion through the Grok CLI, Antigravity (agy for Gemini or Claude), Claude Code or Codex. Use for a design pass, a requested model comparison, a named reviewer such as Neon, Opus or Fable, a request to pick the reviewer first, or a consultation that hits a model, login or quota error. For Kimi, check the provider note."
---

# Model consult

## Choose the reviewer

1. Read `~/.claude/shared/asking-omer.md` for when a consultation is due. Honor the requested family, CLI, model, effort and number of independent reviews. A model family can appear in several CLIs with different accounts. Two CLIs running the same model line count as one reviewer.
2. If Omer asks to choose first, check the available options without sending the brief, recommend one with its CLI and ask one question. Wait for his selection. Otherwise choose the reviewer yourself. For independent reviews apply `~/.claude/shared/reviews.md` to the actual contributors and integration. For critical Codex work prefer Claude and Grok where eligible. Respect the effort and billing limits of `~/.claude/shared/core.md`.
3. For a Codex design review use the count and eligibility in `~/.claude/shared/reviews.md`. Prefer Gemini for a long document, Grok for a focused consistency check, or Claude for a design trade-off or detailed code review. Choose the exact variant from the live options and explain the choice briefly. Use the effort the question warrants. Use [notes.md](notes.md) for historical measurements only. Recheck availability rather than carrying an old quota report forward.

## Select the CLI and model

Before assembling a command, follow `~/.claude/reference/headless-clis/INDEX.md`, the matching section of `operational-notes.md` there and the installed CLI's help. Use the actual model ID in place of `$model`. Keep each choice local to the call.

Only fill choices Omer left open, after any ask-first step. Filter the live catalog by the chosen CLI, family, task, quota and required capabilities. Prefer the newest top model among eligible entries. Check the provider’s current model guide for tier changes. Treat the names in the table as examples. Choose effort separately from the release. A starred default from a different family is ineligible.

| Request | Selection | Single turn |
| --- | --- | --- |
| Gemini | Use Antigravity. Check `agy models` for the latest generation of the selected line. Default to Neon High (`gemini-4-neon-high`), including for critical reviews. Helium XHigh (`gemini-helium-xhigh`) is also available for reviews. Honor explicit choices. Keep Argon retired even if listed. Reserve Hydrogen for simple lookups. | `agy --model "$model" --output-format json -p "$brief"` |
| Claude Opus or Sonnet | For an ordinary opinion use an available Antigravity variant such as `claude-opus-5-5-high` or `claude-sonnet-5-5-medium`. Use Claude Code for a Claude Code request, its profiles or its tools. | Use the Antigravity command above or the Claude Code command below. |
| Claude Code or Fable | Check the Claude model configuration reference in the operational notes. Check `claude --help` for the latest-model alias of the selected tier, for example `fable`. For a named tier such as `opus` honor that tier. Use an exact version when requested. | `claude-ask --effort "$effort" --read "$other_folder" --model "$model" "$checkout" "$brief_file" "$out_dir"` |
| Grok | Check the Grok entries in `grok models`. For example, when both are available prefer `grok-4.7` over `grok-4.6`. For a requested effort check `--reasoning-effort` against the chosen model. | `grok --model "$model" -p "$brief"` |
| Codex | Check `codex debug models` for `visibility == "list"` and supported effort. Use catalog priority to break ties within a tier. Check `codex-ask --help` and use the printed wait command. | `codex-ask --model "$model" --effort "$effort" advise "$checkout" "$brief_file" "$out_dir"` |

For Antigravity, check the catalog and the selected group's remaining windows with `agy usage --json` as described in the operational notes. Use the entire listed slug including any effort suffix. A Grok credit error on Gemini leaves Antigravity availability unknown. For example, repeating an unpinned `grok -p` can keep selecting the wrong family. For Gemini, check Antigravity and pin a listed Gemini slug. For Grok, pin a Grok ID in the Grok CLI.

Oracle requires Omer's explicit approval under `asking-omer.md`.

**Kimi provider note.** Use this route only when `pi auth check --provider opencode-go` reports ready. Verify the provider’s current model ID before the first call. Use `pi --provider opencode-go --model "$model" -p "$brief"` and include the relevant artifacts inline.

## Claude Code accounts

Before a headless Claude Code run, refresh usage with `claude-tools usage --max-age 300 --quiet`. Read `claude-tools usage --order --model "$model"` privately. It ranks eligible accounts from cache. Honor an explicit account choice.

For each candidate, resolve `claude-tools accounts dir "$account"`. On success, set `CLAUDE_CONFIG_DIR` to that directory for the child process only, or unset it there for an empty result. A failed lookup skips that candidate. A noninteractive shell may lack the interactive account picker.

On a quota or login refusal, retry the same model and effort on the next eligible account before changing providers, reporting a reset or asking for login. For a read-only review start fresh with the same brief and revision. Check for partial effects before retrying any action. Keep account names and paths private. Never enable paid fallback.

## Send the brief

State the question, relevant inputs, constraints, and what would count as proof. Specify the answer format. For example, “Review the attached cutover order. Use only the supplied service definitions. List each job that can start during the pause, cite its trigger and give the smallest fix. Do not edit anything.”

A Claude Code reviewer started with `claude-ask` reads files only: it has no shell, and it reads below `$checkout` and each `--read` folder alone. Pass one `--read` for the folder of every other file the brief names, such as an issue text, a threat model or a saved diff, and save command output the reviewer needs as a file there. When the question itself needs a shell or the web, run `claude --model "$model" --output-format json -p "$brief"` and use the answer only when `permission_denials` in the result is empty.

Give a text reviewer the necessary excerpt in a disposable directory. For a text-only `codex-ask` run, use that directory as the checkout. The wrapper passes `--skip-git-repo-check`. Keep credentials, unrelated files and raw account data out. For file access use the CLI's read-only restrictions in the operational notes. If no such restriction is available, pass the excerpt inline. Use independent calls in parallel for requested comparisons or distinct subtasks. Never duplicate a running request to hedge against a slow answer.

## Check the result

- Run the `wait-exit` command `claude-ask` prints. Exit 4 means a tool call was refused and `denied.json` lists the calls: start again with the missing folders instead of using the answer.
- Require the process result, a substantive reply and evidence for the requested check. Check the reply and diagnostics even on exit 0. A usage limit, login prompt or denied required tool leaves the consultation incomplete. On Antigravity require `SUCCESS` and a completed model turn for an opinion. A local `/model` report only proves selection.
- Attribute failures to the specific CLI, account, model and quota group. On an invalid ID refresh the catalog. For an automatic choice, use another available option within the same authorization and report the change. Keep explicit selections fixed while the model can run. When its quota is exhausted on every eligible account, start GPT-6.3 Astra (`gpt-6.3-astra`) at medium effort in its place at once instead of waiting for the reset, and name the replacement in the report. For work that Astra wrote, take another eligible model. If Omer left a variant open, choose among available variants within his request. If the requested model or provider is unavailable, report the evidence and continue independent work. Do not buy credits or enable paid fallback.
- Check the answer against primary evidence. Report the CLI and model used, the conclusion and any unresolved check. Keep useful, dated, non-sensitive observations in `notes.md`. Leave account state and transient quota readings out of the repository.
