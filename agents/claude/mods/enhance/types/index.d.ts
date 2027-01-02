export type Run =
  | { kind: 'idle'; isDraftBack: boolean; dismissed: RunRecord<Enhanced> | null }
  | { kind: 'running'; runId: string; copyId: string; seconds: number; progress: string | null }
  | { kind: 'ready'; copyId: string; record: RunRecord<Enhanced>; restore: string; isFilled: boolean; isCopied: boolean }
  | { kind: 'failed'; reason: string; notes: string; draft: string; isFast: boolean; isDraftBack: boolean }

export type Receiver = 'this-conversation' | 'new-session'

// Who wrote the prompt: a `claude -p` copy with the whole skill, or a fork of the conversation with fast-rules.md.
export type Route = 'copy' | 'fork'

export type Enhanced = { kind: 'enhanced'; prompt: string; notes: string }

export type RunOutcome =
  | Enhanced
  | { kind: 'failed'; reason: string; notes: string }
  | { kind: 'cancelled' }

export type Session = { id: string; cwd: string; model: string; mode?: string | null; receiver: Receiver }

export type Tokens = { input: number; output: number; cacheRead: number; cacheCreation: number }

export type Spent = { costUsd: number | null; turns: number; tokens: Tokens }

export type Guide = { url: string; sha256: string; isDownloaded: boolean }

export type Delivery = { sent: 'as-is' | 'own-draft' | 'dropped' | 'copied' | null; sentText: null } | { sent: 'edited'; sentText: string }

export type RunRecord<Outcome extends RunOutcome = RunOutcome> = Spent & Delivery & {
  version: 6
  route: Route
  model: string | null
  skillSha256: string | null
  guides: Guide[]
  case: string | null
  earlierPrompts: string[]
  id: string
  startedAt: string
  seconds: number
  session: Session | null
  draft: string
  outcome: Outcome
}

export type RunSummary = { startedAt: string; outcome: string; draft: string; prompt: string | null; seconds: number | null; costUsd: number | null }

declare module 'claude-code' {
  interface PluginState {
    enhance: { run: Shaped<Run>; lastDraft: Shaped<string | null>; recent: Shaped<RunSummary[]> }
  }
}
