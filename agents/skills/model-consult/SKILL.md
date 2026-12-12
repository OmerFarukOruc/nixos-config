---
name: model-consult
description: "Choose, run and verify a second opinion through the Grok CLI, Antigravity (agy for Gemini or Claude), Claude Code or Codex. Use for a design pass, a requested model comparison, a named reviewer such as Neon, Opus or Fable, a request to pick the reviewer first, or a consultation that hits a model, login or quota error. For Kimi, check the provider note."
---

# Model consult

## Choose the reviewer

1. Read `~/.claude/shared/asking-omer.md` for when a consultation is due. Honor the requested family, CLI, model, effort and number of independent reviews. A model family can appear in several CLIs with different accounts. Two CLIs running the same family count as one family.
2. If Omer asks to choose first, check the available options without sending the brief, recommend one with its CLI and ask one question. Wait for his selection. Otherwise choose the reviewer yourself. Keep required pairs such as Claude Opus and Grok xhigh for a critical Codex review.
3. For an unassigned Codex design review, use one other family. Prefer Gemini Neon for a long document, Grok for a focused consistency check, or Claude for a design trade-off or detailed code review. Choose the exact variant from the live options and explain the choice briefly. Use the effort the question warrants. Check `notes.md` for prior decisions. Recheck availability rather than carrying an old quota report forward.

## Select the CLI and model

Before assembling a command, follow `~/.claude/reference/headless-clis/INDEX.md`, the matching section of `operational-notes.md` there and the installed CLI's help. Use the actual model ID in place of `$model`. The examples below are candidates to verify. Keep each choice local to the call.

| Request | Selection | Single turn |
| --- | --- | --- |
| Gemini | Use Antigravity. Choose an exact `agy models` slug, for example `gemini-4-neon-high` or `gemini-4-carbon-medium`. Reserve Hydrogen for simple lookups. | `agy --model "$model" --output-format json -p "$brief"` |
| Claude Opus or Sonnet | For an ordinary opinion use an available Antigravity variant such as `claude-opus-5-5-high` or `claude-sonnet-5-5-medium`. Use Claude Code for a Claude Code request, its profiles or its tools. | Use the Antigravity command above or the Claude Code command below. |
| Claude Code or Fable | Check the Claude model configuration reference in the operational notes. Pin an available ID or a requested alias. | `claude --model "$model" --output-format json -p "$brief"` |
| Grok | Choose a Grok ID from `grok models`, for example `grok-4.7` or `grok-4.6`. The CLI default can point to Gemini. For a requested effort check `--reasoning-effort` against the chosen model. | `grok --model "$model" -p "$brief"` |
| Codex | Match model and effort with `codex debug models`. Use the wrapper's help and its printed wait command. | `codex-ask --model "$model" --effort "$effort" advise "$checkout" "$brief_file" "$out_dir"` |

For Antigravity, check the catalog and the selected group's remaining windows with `agy usage --json` as described in the operational notes. Use the entire listed slug including any effort suffix. A Grok credit error on Gemini leaves Antigravity availability unknown. For example, repeating an unpinned `grok -p` can keep selecting the wrong family. For Gemini, check Antigravity and pin a listed Gemini slug. For Grok, pin a Grok ID in the Grok CLI.

For Kimi, check `pi auth check --provider opencode-go` and the provider note before using it. Oracle requires Omer's explicit approval under `asking-omer.md`.

## Send the brief

State the question, relevant inputs, constraints, and what would count as proof. Specify the answer format. For example, “Review the attached cutover order. Use only the supplied service definitions. List each job that can start during the pause, cite its trigger and give the smallest fix. Do not edit anything.”

Give a text reviewer the necessary excerpt in a disposable directory. Keep credentials, unrelated files and raw account data out. For file access use the CLI's read-only restrictions in the operational notes. If no such restriction is available, pass the excerpt inline. Use independent calls in parallel for requested comparisons or distinct subtasks. Never duplicate a running request to hedge against a slow answer.

## Check the result

- Require the process result, a substantive reply and evidence for the requested check. Review diagnostics for a denied tool, login request or limit message even on exit 0. On Antigravity require `SUCCESS` and a completed model turn for an opinion. A local `/model` report only proves selection.
- Attribute failures to the specific CLI, account, model and quota group. On an invalid ID refresh the catalog. For an automatic choice, use another available option within the same authorization and report the change. Keep explicit selections fixed. If Omer left a variant open, choose among available variants within his request. If the requested model or provider is unavailable, report the evidence and continue independent work. Do not buy credits or enable paid fallback.
- Check the answer against primary evidence. Report the CLI and model used, the conclusion and any unresolved check. Keep useful, dated, non-sensitive observations in `notes.md`. Leave account state and transient quota readings out of the repository.
