## Codex

Use the installed collaboration tools for the assignments in shared guidance. Send a self-contained brief with `fork_turns="none"` by default. Use `fork_turns="all"` only when earlier discussion matters and the inherited model and effort fit. Never inherit a conversation for independent review. If the client cannot start the role, use an eligible fresh CLI session or do ordinary work directly. Keep required reviews independent.

Use `worker` for a concrete implementation, `explorer` for a focused lookup, `investigator` for complex diagnosis and `default` for general work. Use `code_reviewer` or `critical_reviewer` only for contributions eligible for a Codex review under `~/.claude/shared/reviews.md`. For Codex-authored changes use another family through `model-consult`. Prefer Claude, then Grok or another eligible family. The role files own model and effort. To honor an explicit selection that differs from a pinned role, use a compatible session. Check the actual model and effort when they matter. Prefer the primary model unless a specialized or lower-cost option has a demonstrated advantage.

For large reads, bound both the command output and the enclosing `exec` result. Use smaller sections or the `// @exec: {"max_output_tokens": N}` directive. Read any cut sections again before relying on them.

For Cloudflare use `cf` and check `cf --help` or `cf cli search`. Keep Wrangler for projects with Wrangler config or explicit requests. On devbox `cf` comes from nixos-config. If unavailable in a new project, ask before substituting Wrangler.
