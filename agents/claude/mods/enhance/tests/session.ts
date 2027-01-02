import { mock } from 'claude-code/testing'
import type { On, SessionUsage } from 'claude-code'

import type { RunRecord } from '../types'

export const SESSION_ID = '11111111-1111-4111-8111-111111111111'
export const RUNS_DIR = '/home/t/.local/state/enhance/runs'
export const TRANSCRIPT = `/home/t/.claude/projects/-work/${SESSION_ID}.jsonl`
export const HELD = Symbol('a copy turn that runs until the mod stops it')
const TICK_MS = 1000
const FORK_USAGE = { input_tokens: 10, output_tokens: 20, cache_read_input_tokens: 3000, cache_creation_input_tokens: 40 }
const COPY_FILES_ROOT = '/tmp/agents/'

export type Said = { role: 'user' | 'assistant'; text: string; toolUses: [] }

export type Forked = { text: string } | { reason: 'nothing-to-fork' } | { status: number | null } | typeof HELD

export type Script = {
  forks?: readonly Forked[]
  isCacheWarm?: () => boolean
  model?: () => string
  replies: readonly (string | typeof HELD)[]
  box?: string
  isSubmitRefused?: boolean
  answers?: readonly (string | null)[]
  exists?: (path: string) => boolean
  failedRun?: (argv: readonly string[]) => boolean
  files?: Readonly<Record<string, string>>
  placeRefusal?: string
  turns?: number
  messages?: readonly Said[]
  transcriptPath?: string
  settings?: Readonly<Record<string, unknown>>
}

export type Seen = {
  forked: { prompt: string; effort: string | undefined; isAborted: boolean }[]
  spawned: { argv: readonly string[]; input: string | undefined }[]
  ran: (readonly string[])[]
  opened: string[]
  placed: string[]
  registered: { name: string; immediate: boolean | undefined }[]
  copied: string[]
  written: Map<string, string>
  handed: Map<string, string>
  toasts: string[]
  notified: string[]
  submitted: string[]
  box: { text: string }
  clock: ReturnType<typeof mock.clock>
}

export function resultLine(text: string): string {
  return `${JSON.stringify({ type: 'result', is_error: false, result: text })}\n`
}

export function stubSession(on: On, script: Script): Seen {
  const replies = [...script.replies]
  const answers = [...(script.answers ?? [])]
  const forks = [...(script.forks ?? [])]
  const seen: Seen = {
    forked: [],
    spawned: [],
    ran: [],
    opened: [],
    placed: [],
    registered: [],
    copied: [],
    written: new Map(Object.entries(script.files ?? {})),
    handed: new Map(),
    toasts: [],
    notified: [],
    submitted: [],
    box: { text: script.box ?? '' },
    clock: mock.clock(on, { now: Date.UTC(2026, 10, 23, 12) }),
  }
  mock.env(on, { HOME: '/home/t' })
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.register', (_, e) => {
    seen.registered.push({ name: e.name, immediate: e.immediate })

    return { value: { command: e.name } }
  })
  on('session.id', () => ({ value: SESSION_ID }))
  on('session.cwd', () => ({ value: '/work' }))
  on('session.model', () => ({ value: script.model?.() ?? 'claude-test-1' }))
  on('session.usage', () => ({ value: { promptCache: { isWarm: script.isCacheWarm?.() ?? false, ttl: '1h' } } as SessionUsage }))
  on('turn.complete', (_, e) => ({ text: e.answer }))
  on('model.fork', async (_, e, next) => {
    const made = { prompt: e.prompt, effort: e.effort, isAborted: false }
    seen.forked.push(made)
    next.signal.addEventListener('abort', () => {
      made.isAborted = true
    })
    const fork = forks.shift() ?? { reason: 'nothing-to-fork' }
    if (fork === HELD) {
      await seen.clock.sleep(60 * TICK_MS)
      return { value: { isAnswered: false, reason: 'aborted', usage: FORK_USAGE } }
    }

    if ('status' in fork) {
      return { value: { isAnswered: false, reason: 'api-error', error: 'overloaded', status: fork.status, usage: FORK_USAGE } }
    }

    return { value: 'text' in fork ? { isAnswered: true, text: fork.text, usage: FORK_USAGE } : { isAnswered: false, reason: fork.reason } }
  })
  on('session.turns', () => ({ value: script.turns ?? 0 }))
  on('session.messages', () => ({ value: [...(script.messages ?? [])] }))
  on('session.info', () => ({ value: { transcriptPath: script.transcriptPath ?? TRANSCRIPT } }))
  on('settings.read', () => ({ value: script.settings ?? {} }))
  on('fs.exists', (_, e) => ({ value: script.exists?.(e.path) ?? (e.path === '/work' || e.path === RUNS_DIR) }))
  on('fs.write', (_, e) => {
    seen.written.set(e.path, e.text)
    return { value: undefined }
  })
  on('fs.read', (_, e) => {
    const text = e.path.endsWith('/fast-rules.md') ? 'the fast rules' : seen.written.get(e.path)

    return text === undefined ? { deny: `no file ${e.path}` } : { value: text }
  })
  on('fs.list', (_, e) => ({
    value: [...seen.written.keys()].flatMap(path => {
      const name = path.startsWith(`${e.path}/`) ? path.slice(e.path.length + 1) : '/'
      return name.includes('/') ? [] : [{ name, kind: 'file' as const, size: 1, mtimeMs: 0, isLink: false }]
    }),
  }))
  on('process.run', (_, e) => {
    seen.ran.push(e.argv)
    if (e.argv[0] === 'rm') {
      for (const removed of e.argv.slice(e.argv.indexOf('--') + 1)) {
        for (const path of [...seen.written.keys()]) {
          if (path === removed || path.startsWith(`${removed}/`)) {
            seen.written.delete(path)
          }
        }
      }
    }

    return { value: { exitCode: script.failedRun?.(e.argv) === true ? 22 : 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  on('process.spawn', async function* (_, e) {
    seen.spawned.push({ argv: e.argv, input: e.input })
    for (const [path, text] of seen.written) {
      if (path.startsWith(COPY_FILES_ROOT)) {
        seen.handed.set(path, text)
      }
    }
    const reply = replies.shift() ?? ''
    while (reply === HELD) {
      await seen.clock.sleep(TICK_MS)
      yield { stream: 'stderr', text: 'held\n' }
    }
    yield { stream: 'stdout', text: reply }

    return { value: { code: 0, signal: null } }
  })
  on('prompt.read', () => ({ value: { text: seen.box.text, cursor: 0 } }))
  on('prompt.fill', (_, e) => {
    seen.box.text = e.text

    return { isFilled: true }
  })
  on('prompt.change', (_, e) => ({ text: e.text }))
  on('session.end', (_, e) => ({ sessionId: e.sessionId }))
  on('prompt.submit', (_, e) => {
    if (script.isSubmitRefused === true) {
      return { drop: 'refused' }
    }
    seen.submitted.push(e.text)

    return { text: e.text }
  })
  on('ui.open', (_, e) => {
    seen.opened.push(e.id)

    return { value: { isPlaced: true } }
  })
  on('ui.close', () => ({ value: undefined }))
  on('ui.place', (_, e) => {
    if (script.placeRefusal !== undefined) {
      return { value: { isPlaced: false, reason: script.placeRefusal } }
    }
    seen.placed.push(e.id)

    return { value: { isPlaced: true, requestId: e.id } }
  })
  on('ui.toast', (_, e) => {
    seen.toasts.push(e.text)

    return { value: undefined }
  })
  on('ui.notify', (_, e) => {
    seen.notified.push(e.text)

    return { value: { isSent: true, channel: 'terminal_bell' } }
  })
  on('ui.copy', (_, e) => {
    seen.copied.push(e.text)

    return { value: { isCopied: true } }
  })
  on('tool.call', { tool: 'AskUserQuestion' }, (_, e) => {
    const answer = answers.shift() ?? null
    if (answer === null) {
      throw new Error('dismissed')
    }

    return { result: { answers: Object.fromEntries(e.questions.map(asked => [asked.question, answer])) } }
  })

  return seen
}

export function lastRecord(seen: Seen): RunRecord {
  const records = [...seen.written].flatMap(([path, text]) => (path.includes('/enhance/runs/') ? [text] : []))

  return JSON.parse(records.at(-1) ?? 'null') as RunRecord
}
