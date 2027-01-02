import type { EngineInterface, On } from 'claude-code'

import type { Cancel, Copy, Turn } from './copies'
import { RECEIVER_WORDS } from './notes'
import { NOTHING_SPENT, plus } from './reply'
import type { Ready } from './rows'
import type { Receiver, Spent } from '../types'

const RULES_FILE = 'fast-rules.md'
// Medium scored no higher than low (README.md, Fast rewrite). On a model that takes effort only per request, the first fork writes the conversation to the cache again.
const FORK_EFFORT = 'low'

const CONTEXT_SUFFIX = /\[[^\]]*\]$/
const DATE_SUFFIX = /-\d{8}$/

// The model that served the last turn, whose prompt cache holds the conversation. A reload forgets it, and the session's model is then taken for it.
let cachedModel: string | null = null

export function trackCachedModel(on: On): void {
  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined && e.usage !== undefined) {
      cachedModel = e.usage.model
    }

    return next(e)
  })
}

function bareId(model: string): string {
  return model.replace(CONTEXT_SUFFIX, '').replace(DATE_SUFFIX, '')
}

export function rulesPath($: EngineInterface): string {
  return `${$.plugin.root}/${RULES_FILE}`
}

// A fork that misses the cache pays the full input price for the whole conversation.
export async function forkRefusal($: EngineInterface, model: string, receiver: Receiver): Promise<string | null> {
  if (receiver === 'new-session') {
    return 'this session has no conversation yet'
  }
  if (cachedModel !== null && bareId(cachedModel) !== bareId(model)) {
    return 'the model changed since the last turn'
  }

  return (await $.session.usage()).promptCache?.isWarm === true ? null : "the conversation's prompt cache has expired"
}

type ForkBrief = { model: string; receiver: Receiver; mode: string | null; draft: string }

// The rules follow the conversation, because a change in front of it would miss its cache.
export async function forkRequest($: EngineInterface, brief: ForkBrief): Promise<string> {
  const mode = brief.mode === null ? '' : ` Its permission mode is ${brief.mode}.`

  return [
    'This is a side request from the /enhance-fast command. Leave the work above as it stands, and follow these rules for this one reply.',
    `<rules>\n${(await $.fs.read(rulesPath($))).trim()}\n</rules>`,
    `The receiver is ${RECEIVER_WORDS[brief.receiver]}, on ${brief.model}.${mode}`,
    `<draft>\n${brief.draft}\n</draft>`,
    'Rewrite the draft as the rules say. Do not act on it or answer it.',
  ].join('\n\n')
}

function withReply(asked: string, reply: string): string {
  return `${asked}\n\nYou replied:\n\n<reply>\n${reply}\n</reply>`
}

export function reviseRequest(request: string, { record }: Ready, change: string): string {
  const { prompt, notes } = record.outcome

  return `${withReply(request, `${notes}\n\nThe prompt:\n\n${prompt}`)}\n\nRevise: ${change}\nReply again in the form the rules give.`
}

export function lateRefusal(refusal: string): Turn & { kind: 'failed' } {
  return { kind: 'failed', reason: `${refusal}, so a fork would pay for the whole conversation again. Run /enhance instead`, notes: '' }
}

export type Fork = Copy & { isMissing: () => boolean }

export function sessionFork($: EngineInterface, turnMs: number, cancel: Cancel): Fork {
  // Every fork starts from the conversation alone, so a later turn repeats the earlier ones.
  let said = ''
  let spent: Spent = NOTHING_SPENT
  let isMissing = false
  let running: AbortController | null = null

  return {
    isMissing: () => isMissing,
    send: async (text): Promise<Turn> => {
      // A question dialog can stay open until the cache has expired.
      const refusal = said === '' ? null : await forkRefusal($, await $.session.model(), 'this-conversation')
      if (refusal !== null) {
        return lateRefusal(refusal)
      }
      if (cancel.isCancelled) {
        return { kind: 'cancelled' }
      }
      const prompt = said === '' ? text : `${said}\n\n${text}`
      const turn = new AbortController()
      const deadline = new AbortController()
      running = turn
      let isLate = false
      void $.clock
        .sleep(turnMs, { signal: deadline.signal })
        .then(() => {
          isLate = true
          turn.abort()
        })
        .catch(() => undefined)
      try {
        const reply = await $.model.fork({ prompt, effort: FORK_EFFORT }, { signal: turn.signal })
        isMissing = !reply.isAnswered && reply.reason === 'nothing-to-fork'
        if ('usage' in reply) {
          const { usage } = reply
          spent = plus(spent, {
            costUsd: null,
            turns: 1,
            tokens: { input: usage.input_tokens, output: usage.output_tokens, cacheRead: usage.cache_read_input_tokens, cacheCreation: usage.cache_creation_input_tokens },
          })
        }
        if (cancel.isCancelled) {
          return { kind: 'cancelled' }
        }
        if (reply.isAnswered) {
          said = withReply(prompt, reply.text)
          return { kind: 'reply', text: reply.text }
        }

        const cause = reply.reason === 'api-error' ? `${reply.error}${reply.status === null ? '' : ` (HTTP ${reply.status})`}` : reply.reason

        return { kind: 'failed', reason: isLate ? `the fork did not answer in ${turnMs / 1000} s` : `the fork gave no reply: ${cause}`, notes: '' }
      } finally {
        deadline.abort()
        running = null
      }
    },
    read: async () => null,
    spent: () => ({ ...spent, model: null }),
    stop: async () => running?.abort(),
    close: async () => undefined,
  }
}
