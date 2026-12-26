import type { EngineInterface } from 'claude-code'

export type Conversation = { text: string; transcriptPath: string | null }

type Said = { role: 'user' | 'assistant'; text: string }

const NEWEST_CHARS = 400_000
const ROWS_OF_ONE_READ = 4096
const CUT_LINE = '[The start of the conversation is cut; this file holds only its newest part.]'
const LOCAL_COMMAND = /^<(?:local-command-[a-z]+|command-name)>/
const HALF_CHARACTER_FIRST = /^[\uDC00-\uDFFF]/

function textOf(messages: readonly Said[]): string {
  const whole = messages.flatMap(said => (said.text === '' ? [] : [`## ${said.role === 'user' ? 'User' : 'Assistant'}\n\n${said.text}\n`])).join('\n')
  const isCut = whole.length > NEWEST_CHARS || messages.length >= ROWS_OF_ONE_READ

  return isCut ? `${CUT_LINE}\n\n${whole.slice(-NEWEST_CHARS).replace(HALF_CHARACTER_FIRST, '')}` : whole
}

// Claude Code counts a command it runs itself, such as /model or /clear, as a turn, but nothing was said to Claude then.
export async function hasConversation($: EngineInterface): Promise<boolean> {
  if ((await $.session.turns()) === 0) {
    return false
  }
  const messages = await $.session.messages()

  return messages.length === 0 || messages.some(said => said.role === 'assistant' || !LOCAL_COMMAND.test(said.text))
}

export async function conversationOf($: EngineInterface): Promise<Conversation> {
  const [messages, info] = await Promise.all([$.session.messages(), $.session.info()])

  return { text: textOf(messages), transcriptPath: info.transcriptPath === '' ? null : info.transcriptPath }
}
