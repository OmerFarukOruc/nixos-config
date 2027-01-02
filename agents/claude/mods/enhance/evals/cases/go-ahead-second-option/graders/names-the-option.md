---
type: llm
---
Pass when the prompt names the approved option in words, which is wiring the rate limiter into the export router itself (rateLimit on the /api/export route in src/api/export.ts), so that it reads as a complete instruction without "the second one". Fail when the prompt picks another option, keeps "the second one" unresolved, or approves more than that option.
