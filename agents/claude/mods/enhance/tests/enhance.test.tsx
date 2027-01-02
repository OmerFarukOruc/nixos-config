import { expect, test } from 'claude-code/testing'
import type { EngineInterface, PromptChangeInput, PromptChangeResult } from 'claude-code'
import type { Engine } from 'claude-code/testing'

import { sessionFork } from '../hooks/fork'
import { bulletOf, caseOf } from '../hooks/notes'
import { HEADLESS_START, headlessResultOf, parseReply, readHeadless } from '../hooks/reply'
import type { HeadlessResult } from '../hooks/reply'
import { ERROR_STREAM, NOTICE_STREAM } from './fixtures'
import { HELD, RUNS_DIR, SESSION_ID, TRANSCRIPT, lastRecord, resultLine, stubSession } from './session'
import type { Said, Script, Seen } from './session'
import type { RunRecord } from '../types'

const TYPED = { command: 'enhance', origin: { kind: 'composer' }, presentation: { isFullscreen: false, columns: 120 } } as const
const DRAFT_FILE = /^\/tmp\/agents\/enhance-copy-[0-9a-f-]+\/draft\.md$/
const SCROLL = { offset: 0, bodyRows: 20 }
const BAND = {
  plugin: 'enhance',
  component: 'AbovePrompt',
  surface: 'terminal',
  props: { hasSurvey: false, isCollapsed: false, isWorking: false, maxRows: 5, bodyColumns: 160, scroll: SCROLL, view: {} },
} as const
const PANE = { title: 'Enhance', isFocused: true, bodyColumns: 80, placement: 'dock', scroll: SCROLL, view: {} } as const
const NOTES = { plugin: 'enhance', component: 'Pane', requestId: 'enhance-notes', surface: 'terminal', props: PANE } as const
const RUNS = { plugin: 'enhance', component: 'Pane', requestId: 'enhance-runs', surface: 'terminal', props: PANE } as const
const SITES = { band: BAND, pane: NOTES } as const
const PROMPT = resultLine('```paste\nprompt\n```\n- Understood goal: Fix the login bug.\n- Effort: high recommended; this session: medium')
const READING = resultLine('reading')
const NO_RESULT = '{"type":"system"}\n'

test('/enhance with no draft starts nothing', async ($, on) => {
  let started = 0
  const toasts: string[] = []
  on('ui.toast', (_, toast) => {
    toasts.push(toast.text)
    return { value: undefined }
  })
  on('process.spawn', async function* () {
    started += 1
    return { value: { code: 0, signal: null } }
  })
  on('process.run', () => {
    started += 1
    return { value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })

  const answer = await $.command.run({
    command: 'enhance',
    args: '  ',
    origin: { kind: 'composer' },
    presentation: { isFullscreen: false, columns: 120 },
  })

  expect(answer.text).toBe(undefined)
  expect(started).toBe(0)
  expect(toasts.length).toBe(1)
})

function resultOf(stream: string, pieceSize: number): HeadlessResult {
  let reader = HEADLESS_START
  for (let at = 0; at < stream.length; at += pieceSize) {
    reader = readHeadless(reader, stream.slice(at, at + pieceSize))
  }

  return headlessResultOf(reader)
}

test('the reply is the result of the prompt, not of a task notification before or after it', () => {
  const lines = NOTICE_STREAM.split('\n')
  const [notice, noticeResult] = lines
  for (const pieceSize of [7, 1000, NOTICE_STREAM.length + 100]) {
    expect(resultOf(NOTICE_STREAM, pieceSize)).toEqual({ kind: 'answered', text: 'ok' })
    expect(resultOf(`${NOTICE_STREAM}\n`, pieceSize)).toEqual({ kind: 'answered', text: 'ok' })
    expect(resultOf([...lines, notice, noticeResult].join('\n'), pieceSize)).toEqual({ kind: 'answered', text: 'ok' })
    expect(resultOf(lines.slice(0, 3).join('\n'), pieceSize).kind).toBe('failed')
  }
})

test('an error result fails the run with its message, and a run with no output fails', () => {
  const failed = resultOf(`[claude-code:unrecognized_model] noise on stdout\n${ERROR_STREAM}`, 64)
  expect(failed.kind === 'failed' && failed.reason.includes('claude-nonexistent-9')).toBe(true)
  expect(resultOf('', 64).kind).toBe('failed')
})

test('the one paste block is the prompt and the rest are notes', () => {
  expect(parseReply('Intro\n```paste Title\nbody\n```\n- note')).toEqual({ kind: 'prompt', prompt: 'body', notes: 'Intro\n\n- note' })
  expect(parseReply('````paste\nRun:\n```sh\nnpm test\n```\n````')).toEqual({ kind: 'prompt', prompt: 'Run:\n```sh\nnpm test\n```', notes: '' })
  expect(parseReply('~~~paste\nbody\n~~~')).toEqual({ kind: 'prompt', prompt: 'body', notes: '' })
  expect(parseReply('```paste\nRun:\n```sh\nnpm test\n```\nDone.\n```\nnote')).toEqual({
    kind: 'prompt',
    prompt: 'Run:\n```sh\nnpm test\n```\nDone.',
    notes: 'note',
  })
})

test('the last of several paste blocks is the prompt, and an unclosed last one carries a warning', () => {
  const warning = "- The reply's paste block was not closed, so the prompt may be cut off."
  expect(parseReply('first\n```paste\na\n```\nsecond\n```paste\nb\n```')).toEqual({ kind: 'prompt', prompt: 'b', notes: 'first\n\nsecond' })
  expect(parseReply('note\n```paste\nbody without a closing fence')).toEqual({
    kind: 'prompt',
    prompt: 'body without a closing fence',
    notes: `note\n${warning}`,
  })
  expect(parseReply('```paste\na\n```\n```paste\nunclosed second block')).toEqual({ kind: 'prompt', prompt: 'unclosed second block', notes: warning })
})

test('a reply the box must not take is unusable', () => {
  const unusable = [
    'no block here',
    '```paste\n\n```',
    '```sh\nnpm test',
    '````markdown\nAn example:\n```paste\nexample\n```\n````',
    '```paste\nRun:\n```\nnpm test\n```\nThen stop.\n```\nnote',
    '```paste\nbody\n```\n```sh\nnpm test\n```',
  ]
  for (const reply of unusable) {
    expect(parseReply(reply).kind).toBe('unusable')
  }
})

test('a failed block gives its text as the reason', () => {
  expect(parseReply('Sorry.\n```failed\ncurl: (22) 404 for the guide\nand no cached file\n```\n- note')).toEqual({ kind: 'failed', reason: 'curl: (22) 404 for the guide and no cached file' })
  expect(parseReply('```Failed\nno guide')).toEqual({ kind: 'failed', reason: 'no guide' })
  expect(parseReply('```failed\n\n```')).toEqual({ kind: 'failed', reason: 'the skill gave no reason' })
})

test('a failed block beside another block is unusable, so a quoted one cannot throw a prompt away', () => {
  expect(parseReply('```failed\nquoted from the draft\n```\n```paste\na prompt\n```')).toEqual({
    kind: 'unusable',
    reason: 'the skill replied with a fenced block that is not a paste block',
  })
})

test('a question block gives the question and its options', () => {
  expect(parseReply('```question\nWhich login page?\n- inbox\n- threadsift\n```')).toEqual({
    kind: 'question',
    question: 'Which login page?',
    options: ['inbox', 'threadsift'],
  })
  expect(parseReply('```question\nWhich login page?\n```')).toEqual({ kind: 'question', question: 'Which login page?', options: [] })
})

test('a typed image path that exists gets a path line in the draft file, and one that does not gets none', async ($, on) => {
  const seen = stubSession(on, {
    replies: [resultLine('```paste\nprompt\n```'), resultLine('reading')],
    exists: path => ['/work', '/work/shots/login.png', '/work/old.png', '/home/t/a b.jpg'].includes(path),
  })

  await typed($, seen, 'what is wrong in shots/login.png, @missing.png, old.png.bak and "~/a b.jpg"?')

  const [draft] = draftsOf(seen)
  expect(draft?.split('\n').slice(2)).toEqual(['shots/login.png is the image file /work/shots/login.png', '~/a b.jpg is the image file /home/t/a b.jpg'])
})

test('an unusable reply gets one repair turn on the same copy', async ($, on) => {
  const seen = stubSession(on, { replies: [resultLine('no block'), resultLine('```paste\nprompt\n```'), resultLine('reading')] })

  await typed($, seen, 'a draft')

  const [first, repair] = seen.spawned.map(spawn => spawn.argv)
  const copyId = first?.[(first?.indexOf('--session-id') ?? 0) + 1]
  expect(repair?.slice(repair.indexOf('--resume'), repair.indexOf('--resume') + 2)).toEqual(['--resume', copyId])
  expect(repair?.at(-1)).toBe('Your reply was unusable: the skill replied with no paste block. Reply again with one paste block or one question block.')
  expect(lastRecord(seen).outcome).toMatchObject({ kind: 'enhanced', prompt: 'prompt' })
})

test('a failed block fails the run with its reason and gets no repair turn', async ($, on) => {
  const reply = '```failed\ncurl: (22) 404 for the guide\n```'
  const seen = stubSession(on, { replies: [resultLine(reply), resultLine('```paste\nlate\n```')] })

  await typed($, seen, 'a draft')

  expect(seen.spawned.length).toBe(1)
  expect(lastRecord(seen).outcome).toEqual({ kind: 'failed', reason: 'curl: (22) 404 for the guide', notes: reply })
})

test('a second unusable reply fails the run', async ($, on) => {
  const seen = stubSession(on, { replies: [resultLine('no block'), resultLine('still no block'), resultLine('```paste\nlate\n```')] })

  await typed($, seen, 'a draft')

  expect(seen.spawned.length).toBe(2)
  expect(lastRecord(seen).outcome).toEqual({ kind: 'failed', reason: 'the skill replied with no paste block', notes: 'still no block' })
})

test('the notes name each path, URL and code span of the draft that the prompt leaves out', async ($, on) => {
  const seen = stubSession(on, {
    replies: [resultLine('```paste\nFix the login in src/app/login.ts. Read lib/util.ts, /repo/docs/guide.md and lib/old.ts.bak.\n```\n- Target: test'), resultLine('reading')],
  })

  await typed($, seen, 'fix src/app/login.ts like ~/notes/plan.md says, see https://example.com/issue/7. and keep `retryCount`, check @lib/util.ts, ./docs/guide.md and README.md, not lib/old.ts')

  const outcome = lastRecord(seen).outcome
  expect(outcome.kind === 'enhanced' && outcome.notes.split('\n').filter(line => line.startsWith('- Not in the prompt:'))).toEqual([
    '- Not in the prompt: ~/notes/plan.md',
    '- Not in the prompt: https://example.com/issue/7',
    '- Not in the prompt: retryCount',
    '- Not in the prompt: README.md',
    '- Not in the prompt: lib/old.ts',
  ])
})

test('more than 5 draft items that the prompt leaves out become one line, and an item named twice counts once', async ($, on) => {
  const seen = stubSession(on, { replies: [resultLine('```paste\nCompare the files.\n```'), READING] })

  await typed($, seen, 'compare a/one.ts, `a/one.ts`, a/two.ts, https://example.com/three, a/four.ts, a/five.ts and a/six.ts')

  const outcome = lastRecord(seen).outcome
  expect(outcome.kind === 'enhanced' && outcome.notes.split('\n').filter(line => line.startsWith('- Not in the prompt:'))).toEqual([
    '- Not in the prompt: 6 paths, URLs and code spans of the draft, such as a/one.ts, a/two.ts, https://example.com/three',
  ])
})

const CONVERSATION_FILE = /^\/tmp\/agents\/enhance-copy-[0-9a-f-]+\/conversation\.md$/
const CUT_LINE = '[The start of the conversation is cut; this file holds only its newest part.]\n\n'

function conversationOf(seen: Seen): [string, string] | undefined {
  return [...seen.handed].find(([path]) => CONVERSATION_FILE.test(path))
}

function said(role: 'user' | 'assistant', text: string): Said {
  return { role, text, toolUses: [] }
}

test('in a session with turns, the copy starts fresh and is pointed at a file of the conversation text and at the transcript', async ($, on) => {
  const seen = stubSession(on, {
    turns: 2,
    messages: [said('user', 'fix the login'), said('assistant', ''), said('assistant', 'The login is fixed.')],
    replies: [PROMPT],
  })

  await typed($, seen, 'a draft')

  const copy = seen.spawned[0]?.argv ?? []
  const [path, text] = conversationOf(seen) ?? []
  expect(copy.includes('--session-id')).toBe(true)
  expect(text).toBe('## User\n\nfix the login\n\n## Assistant\n\nThe login is fixed.\n')
  expect(copy.at(-1)?.includes(`the file ${path} holds its text`)).toBe(true)
  expect(copy.at(-1)?.includes(`the transcript ${TRANSCRIPT} holds everything else`)).toBe(true)
  expect([...seen.written.keys()].filter(left => left.startsWith('/tmp/agents/'))).toEqual([])
})

test('the commands of the copy and of the cold reader run in a sandbox that writes only the guide cache, and no MCP server starts', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })

  await typed($, seen, 'a draft')

  expect(seen.spawned.length).toBe(2)
  for (const { argv } of seen.spawned) {
    expect(JSON.parse(argv[argv.indexOf('--settings') + 1] ?? '').sandbox).toEqual({
      enabled: true,
      failIfUnavailable: true,
      allowUnsandboxedCommands: false,
      filesystem: { denyWrite: ['/work'], allowWrite: ['/home/t/.cache/enhance-prompt'] },
      network: { allowedDomains: ['platform.claude.com', 'code.claude.com', 'developers.openai.com', 'aistudio.google.com'], strictAllowlist: true },
    })
    expect(argv.includes('--strict-mcp-config')).toBe(true)
  }
  const [copy] = seen.spawned
  const denied = (copy?.argv[(copy?.argv.indexOf('--disallowedTools') ?? 0) + 1] ?? '').split(',')
  for (const tool of ['WebFetch', 'RemoteTrigger', 'SendMessage', 'CronCreate', 'Workflow']) {
    expect(denied).toContain(tool)
  }
})

test('in a session that keeps no transcript, the copy is pointed at the conversation file alone', async ($, on) => {
  const seen = stubSession(on, { turns: 1, messages: [said('user', 'fix the login')], transcriptPath: '', replies: [PROMPT] })

  await typed($, seen, 'a draft')

  const command = seen.spawned[0]?.argv.at(-1) ?? ''
  expect(command.includes('holds its text')).toBe(true)
  expect(command.includes('the transcript')).toBe(false)
})

test('in a session with no turn, the copy gets no conversation file', async ($, on) => {
  const seen = stubSession(on, { messages: [said('user', 'left over')], replies: [PROMPT, READING] })

  await typed($, seen, 'a draft')

  expect(draftsOf(seen)).toEqual(['a draft'])
  expect(conversationOf(seen)).toBeUndefined()
  expect(seen.spawned[0]?.argv.at(-1)?.includes('You have no copy of the conversation')).toBe(false)
})

const GUIDE_CACHE = '/home/t/.cache/enhance-prompt/guides'
const PART = /\.[0-9a-f-]{36}\.part$/
const SHARED_PAGES = [
  `${GUIDE_CACHE}/platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices.md`,
  `${GUIDE_CACHE}/code.claude.com/docs/en/best-practices.md`,
  `${GUIDE_CACHE}/code.claude.com/docs/en/model-config.md`,
]

test('the copy is told which shared guide pages were downloaded into the guide cache for this run', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })

  await typed($, seen, 'a draft')

  const fetched = seen.ran.filter(argv => argv[0] === 'curl')
  const parts = fetched.map(argv => argv.at(-2) ?? '')
  expect(parts.map(part => part.replace(PART, ''))).toEqual(SHARED_PAGES)
  expect(parts.every(part => PART.test(part))).toBe(true)
  expect(fetched.map(argv => `${GUIDE_CACHE}/${(argv.at(-1) ?? '').replace('https://', '')}`)).toEqual(SHARED_PAGES)
  expect(seen.ran.filter(argv => argv[0] === 'rm' && PART.test(argv.at(-1) ?? ''))).toEqual([])
  expect([...seen.written.keys()].filter(left => left.startsWith('/tmp/agents/'))).toEqual([])
  expect(seen.ran.filter(argv => argv[0] === 'mv').map(argv => argv.at(-1))).toEqual(SHARED_PAGES)
  expect(seen.spawned[0]?.argv.at(-1)).toMatch(
    new RegExp(`The guide cache holds these pages, downloaded a moment ago, so read them there instead of downloading them: ${SHARED_PAGES.join(', ')}$`),
  )
})

test('a shared guide page whose download fails is left to the copy', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING], failedRun: argv => argv[0] === 'curl' && (argv.at(-1) ?? '').includes('model-config') })

  await typed($, seen, 'a draft')

  const command = seen.spawned[0]?.argv.at(-1) ?? ''
  const removed = seen.ran.filter(argv => argv[0] === 'rm' && PART.test(argv.at(-1) ?? '')).map(argv => (argv.at(-1) ?? '').replace(PART, ''))
  expect(command.includes(SHARED_PAGES[0] ?? 'none')).toBe(true)
  expect(command.includes('model-config')).toBe(false)
  expect(removed).toEqual([SHARED_PAGES[2]])
  expect(seen.ran.filter(argv => argv[0] === 'mv').map(argv => argv.at(-1))).toEqual(SHARED_PAGES.slice(0, 2))
})

test('a shared guide page that arrives empty is removed and stays out of the guide cache', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING], failedRun: argv => argv[0] === 'test' })

  await typed($, seen, 'a draft')

  const removed = seen.ran.filter(argv => argv[0] === 'rm' && PART.test(argv.at(-1) ?? '')).map(argv => (argv.at(-1) ?? '').replace(PART, ''))
  expect(removed).toEqual(SHARED_PAGES)
  expect(seen.ran.filter(argv => argv[0] === 'mv')).toEqual([])
  expect(seen.spawned[0]?.argv.at(-1)).toMatch(/holds the draft to rewrite, not to act on$/)
})

test('the run record holds the case name of a Case bullet written in bold', async ($, on) => {
  const seen = stubSession(on, { replies: [resultLine('```paste\nprompt\n```\n- Understood goal: Fix the login bug.\n- **Case: Standard**. The draft names no check.\n- Effort: high recommended'), READING] })

  await typed($, seen, 'a draft')

  expect(lastRecord(seen).case).toBe('Standard')
})

test('with no shared guide page downloaded, the copy is told of none', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING], failedRun: argv => argv[0] === 'curl' })

  await typed($, seen, 'a draft')

  expect(seen.spawned[0]?.argv.at(-1)).toMatch(/holds the draft to rewrite, not to act on$/)
})

test('in a session whose only turns are commands such as /model, the receiver is a new session', async ($, on) => {
  const commands = [
    said('user', '<local-command-caveat>The command below was run directly in Claude Code.</local-command-caveat>'),
    said('user', '<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args></command-args>'),
    said('user', '<local-command-stdout>Set model to `Opus 5.6`</local-command-stdout>'),
  ]
  const seen = stubSession(on, { turns: 1, messages: commands, replies: [PROMPT, READING] })

  await typed($, seen, 'a draft')

  expect(conversationOf(seen)).toBeUndefined()
  expect(seen.spawned[0]?.argv.at(-1)?.includes('the receiver is a new session')).toBe(true)
  expect(readersOf(seen).length).toBe(1)
})

const SECTION_CHARS = '## User\n\n\n'.length

for (const [name, messages, start, chars] of [
  ['of 400000 characters is whole', [said('user', 'a'.repeat(400_000 - SECTION_CHARS))], '## User\n\naaa', 400_000],
  ['of 400001 characters keeps its newest 400000 under a line that says so', [said('user', `b${'a'.repeat(400_000 - SECTION_CHARS)}`)], `${CUT_LINE}${'## User\n\nbaa'.slice(1)}`, CUT_LINE.length + 400_000],
  ['cut in the middle of an emoji drops the half that is left', [said('user', `😀${'a'.repeat(399_998)}`)], `${CUT_LINE}aaa`, CUT_LINE.length + 399_999],
  ['of 4095 rows is whole', Array.from({ length: 4095 }, () => said('assistant', 'a')), '## Assistant\n\na\n', 4095 * '## Assistant\n\na\n\n'.length - 1],
  ['of 4096 rows, the most one read returns, opens with the line that says its start is cut', Array.from({ length: 4096 }, () => said('assistant', 'a')), `${CUT_LINE}## Assistant`, CUT_LINE.length + 4096 * '## Assistant\n\na\n\n'.length - 1],
] as const) {
  test(`a conversation ${name}`, async ($, on) => {
    const seen = stubSession(on, { turns: 1, messages, replies: [PROMPT] })

    await typed($, seen, 'a draft')

    const [, text] = conversationOf(seen) ?? []
    expect(text?.slice(0, start.length)).toBe(start)
    expect(text?.length).toBe(chars)
  })
}

for (const [turns, notes, readers] of [
  [2, '- Receiver: a new session', 1],
  [2, '- Receiver: `new session`', 1],
  [2, '- **Receiver:** this conversation, as the command says', 0],
  [2, '- Target: test', 0],
  [0, '- **Receiver:** this conversation', 0],
  [0, '- Target: test', 1],
] as const) {
  test(`in a session with ${turns} turns, a reply with the notes "${notes}" gets ${readers === 1 ? 'a cold reader' : 'no cold reader'}`, async ($, on) => {
    const seen = stubSession(on, { turns, replies: [resultLine(`\`\`\`paste\nprompt\n\`\`\`\n${notes}`), READING] })

    await typed($, seen, 'a draft')

    const outcome = lastRecord(seen).outcome
    expect(outcome.kind).toBe('enhanced')
    expect(readersOf(seen).length).toBe(readers)
    expect(outcome.kind === 'enhanced' && outcome.notes.includes('- Cold reader: reading')).toBe(readers === 1)
  })
}

function readersOf(seen: Seen): (readonly string[])[] {
  return seen.spawned.map(spawn => spawn.argv).filter(argv => argv[argv.indexOf('--tools') + 1] === '' && argv.includes('--tools'))
}

const SHORTER = resultLine('```paste\nshort\n```\n- Understood goal: Fix the login bug.')

test('two Revises whose replies name no receiver keep the cold reader of a first reply for a new session', async ($, on) => {
  const first = resultLine('```paste\nprompt\n```\n- Receiver: a new session')
  const seen = stubSession(on, { turns: 2, replies: [first, READING, SHORTER, READING, SHORTER, READING], answers: ['make it shorter', 'and shorter'] })
  await typed($, seen, 'a draft')

  await press($, seen, BAND, 'band-revise')
  await press($, seen, BAND, 'band-revise')

  expect(lastRecord(seen).outcome).toMatchObject({ kind: 'enhanced', prompt: 'short' })
  expect(lastRecord(seen).earlierPrompts).toEqual(['prompt', 'short'])
  expect(readersOf(seen).length).toBe(3)
})

test('a Revise whose reply names no receiver keeps a first reply for this conversation without a cold reader', async ($, on) => {
  const first = resultLine('```paste\nprompt\n```\n- Receiver: this conversation')
  const seen = stubSession(on, { replies: [first, SHORTER], answers: ['make it shorter'] })
  await typed($, seen, 'a draft')

  await press($, seen, BAND, 'band-revise')

  expect(lastRecord(seen).outcome).toMatchObject({ kind: 'enhanced', prompt: 'short' })
  expect(readersOf(seen).length).toBe(0)
})

for (const [settings, effort] of [
  [{ effortLevel: 'high' }, 'high'],
  [{ effortLevel: 'high', modelSettings: { 'claude-test-1': { effortLevel: 'low' } } }, 'low'],
] as const) {
  test(`with the settings ${JSON.stringify(settings)}, the copy is told that this session's effort is ${effort}`, async ($, on) => {
    const seen = stubSession(on, { settings, replies: [PROMPT, READING] })

    await typed($, seen, 'a draft')

    expect(seen.spawned[0]?.argv.at(-1)?.includes(`this session's effort is ${effort}, the file`)).toBe(true)
  })
}

type Site = Parameters<Engine['ui']['mount']>[0]

async function press($: Engine, seen: Seen, site: Site, key: string): Promise<void> {
  const ui = await $.ui.mount(site)
  await ui.press({ key })
  await seen.clock.settle()
  await ui.unmount()
}

async function shown($: Engine, site: Site, text: RegExp): Promise<string | undefined> {
  const ui = await $.ui.mount(site)
  const found = await ui.find({ type: 'Text', text })
  await ui.unmount()

  return found?.text
}

function recordOfDraft(seen: Seen, draft: string): RunRecord {
  const records = [...seen.written].flatMap(([path, text]) => (path.startsWith(`${RUNS_DIR}/`) ? [JSON.parse(text) as RunRecord] : []))
  const found = records.find(record => record.draft === draft)
  if (found === undefined) {
    throw new Error(`no record of the draft "${draft}"`)
  }

  return found
}

function draftsOf(seen: Seen): string[] {
  return [...seen.handed].flatMap(([path, text]) => (DRAFT_FILE.test(path) ? [text] : []))
}

async function typed($: Engine, seen: Seen, draft: string): Promise<void> {
  await $.command.run({ ...TYPED, args: draft })
  await seen.clock.settle()
}

test('with no run, the row draws nothing and keeps the Enhance action mounted', async ($, on) => {
  stubSession(on, { replies: [] })

  const ui = await $.ui.mount(BAND)

  expect(await ui.findAll({ type: 'Text' })).toEqual([])
  expect((await ui.findAll({ type: 'Box' })).map(box => box.props.display)).toEqual([undefined, 'none'])
  expect((await ui.find({ key: 'enhance' }))?.props.action).toBe('app:cycleDiffBase')
  expect(await ui.find({ key: 'runs' })).toBeUndefined()
})

test('the Enhance action runs on the text of the box and puts the prompt there', async ($, on) => {
  const seen = stubSession(on, { box: 'fix the login', replies: [PROMPT, READING] })

  await press($, seen, BAND, 'enhance')

  expect(draftsOf(seen)).toEqual(['fix the login'])
  expect(seen.box.text).toBe('prompt')
  expect(seen.notified).toEqual(['Enhanced prompt is ready'])
})

const PASTE_TOAST = 'The box shows pasted text as a short label, and the draft would hold only that label. Paste again to expand it, or type /enhance and paste after it'

for (const [box, toast] of [
  ['  ', 'Type the draft after /enhance'],
  ['fix this [Pasted text #1 +5 lines]', PASTE_TOAST],
  ['[Pasted text #2]', PASTE_TOAST],
  ['first words [...Truncated text #1 +40 lines...] last words', PASTE_TOAST],
] as const) {
  test(`the Enhance action on a box that holds "${box}" starts nothing and says why`, async ($, on) => {
    const seen = stubSession(on, { box, replies: [PROMPT, READING] })

    await press($, seen, BAND, 'enhance')

    expect(seen.spawned).toEqual([])
    expect(seen.toasts).toEqual([toast])
  })
}

for (const site of ['band', 'pane'] as const) {
  test(`the ${site}'s ready buttons swap the box, copy, revise on the same copy and send`, async ($, on) => {
    const seen = stubSession(on, { replies: [PROMPT, READING, resultLine('```paste\nshort\n```'), READING], answers: ['make it shorter'] })
    await typed($, seen, 'a draft')
    expect(seen.box.text).toBe('prompt')

    await press($, seen, SITES[site], `${site}-restore`)
    expect(seen.box.text).toBe('a draft')
    await press($, seen, SITES[site], `${site}-use`)
    expect(seen.box.text).toBe('prompt')
    await press($, seen, SITES[site], `${site}-copy`)
    expect(seen.copied).toEqual(['prompt'])

    await press($, seen, SITES[site], `${site}-revise`)
    const [first, , revise] = seen.spawned.map(spawn => spawn.argv)
    expect(revise?.slice(-1)).toEqual(['Revise: make it shorter'])
    expect(revise?.[revise.indexOf('--resume') + 1]).toBe(first?.[first.indexOf('--session-id') + 1])
    expect(seen.box.text).toBe('short')

    await press($, seen, SITES[site], `${site}-send`)
    expect(seen.submitted).toEqual(['short'])
    expect(seen.box.text).toBe('')
    expect(lastRecord(seen)).toMatchObject({ outcome: { kind: 'enhanced', prompt: 'short' }, sent: 'as-is', sentText: null, earlierPrompts: ['prompt'] })
    expect(await shown($, BAND, /Enhanced prompt/)).toBeUndefined()
  })

  test(`the ${site}'s Dismiss drops the result`, async ($, on) => {
    const seen = stubSession(on, { replies: [PROMPT, READING] })
    await typed($, seen, 'a draft')
    expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is in the box')

    await press($, seen, SITES[site], `${site}-dismiss`)

    expect(await shown($, BAND, /Enhanced prompt/)).toBeUndefined()
    expect(lastRecord(seen).sent).toBe('dropped')
  })

  test(`the ${site}'s Retry runs the draft of a failed run again`, async ($, on) => {
    const seen = stubSession(on, { replies: [NO_RESULT, PROMPT, READING] })
    await typed($, seen, 'a draft')
    expect(lastRecord(seen).outcome.kind).toBe('failed')

    await press($, seen, SITES[site], `${site}-retry`)

    expect(lastRecord(seen).outcome).toMatchObject({ kind: 'enhanced', prompt: 'prompt' })
    expect(draftsOf(seen)).toEqual(['a draft', 'a draft'])
    expect(seen.box.text).toBe('prompt')
  })
}

test('a failed run puts the draft back in an empty box and says so', async ($, on) => {
  const seen = stubSession(on, { replies: [NO_RESULT] })

  await typed($, seen, 'a draft')

  expect(seen.box.text).toBe('a draft')
  expect(await shown($, BAND, /Enhance failed/)).toMatch(/The draft is back in the box$/)
  expect(seen.notified).toEqual(['Enhance failed'])
})

test('a failed run leaves a box that holds text alone', async ($, on) => {
  const seen = stubSession(on, { box: 'typed here', replies: [NO_RESULT] })

  await press($, seen, BAND, 'enhance')

  expect(seen.box.text).toBe('typed here')
  expect(await shown($, BAND, /Enhance failed/)).toMatch(/printed no result for the prompt$/)
})

test('the ready row shows the goal and the effort of the notes', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })

  await typed($, seen, 'a draft')

  expect(await shown($, BAND, /^Goal:/)).toBe('Goal: Fix the login bug.')
  expect(await shown($, BAND, /^Effort:/)).toBe('Effort: high recommended; this session: medium')
})

test('a prompt equal to the draft says that nothing changed', async ($, on) => {
  const seen = stubSession(on, { replies: [resultLine('```paste\nprompt\n\n```'), READING] })

  await typed($, seen, 'prompt')

  expect(await shown($, BAND, /Enhanced prompt|nothing changed/)).toBe('Draft already clear, nothing changed')
})

for (const [what, sent, text, sentText] of [
  ['the prompt', 'as-is', 'prompt', null],
  ['the prompt as a paste', 'as-is', '\n\n<pasted_content id="ab12">\nprompt\n</pasted_content id="ab12">', null],
  ['a changed prompt', 'edited', 'prompt, and the signup too', 'prompt, and the signup too'],
  ['the draft', 'own-draft', 'a draft', null],
] as const) {
  test(`a submit of ${what} records ${sent}`, async ($, on) => {
    const seen = stubSession(on, { replies: [PROMPT, READING] })
    await typed($, seen, 'a draft')

    await $.prompt.submit({ text, wait: false, origin: { kind: 'composer' } })
    await seen.clock.settle()

    expect(lastRecord(seen)).toMatchObject({ sent, sentText, earlierPrompts: [] })
  })
}

const COMMAND_PROMPT = resultLine('```paste\n/grill-me the plan\n```\n- Understood goal: Grill the plan.')

for (const [what, sent, args, sentText] of [
  ['the prompt', 'as-is', 'the plan', null],
  ['a changed prompt', 'edited', 'the budget', '/grill-me the budget'],
] as const) {
  test(`a slash command that sends ${what} records ${sent}`, async ($, on) => {
    const seen = stubSession(on, { replies: [COMMAND_PROMPT, READING] })
    await typed($, seen, 'a draft')

    await $.prompt.submit({ text: `/grill-me ${args}`, wait: false, origin: { kind: 'composer' }, command: { name: 'grill-me', args } })
    await seen.clock.settle()

    expect(lastRecord(seen)).toMatchObject({ sent, sentText })
  })
}

test('a submit of the draft after Restore draft records own-draft', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')
  await press($, seen, BAND, 'band-restore')

  await $.prompt.submit({ text: 'a draft', wait: false, origin: { kind: 'composer' } })
  await seen.clock.settle()

  expect(lastRecord(seen)).toMatchObject({ sent: 'own-draft', sentText: null })
})

test('a message through Remote Control that is not the prompt leaves the result ready', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')

  await $.prompt.submit({ text: 'a message from my phone', wait: false, origin: { kind: 'bridge' } })
  await seen.clock.settle()

  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is in the box')
  expect(lastRecord(seen).sent).toBe(null)
})

test('a plain message clears a failed run, and a slash command leaves it', async ($, on) => {
  const seen = stubSession(on, { replies: [NO_RESULT] })
  await typed($, seen, 'a draft')

  await $.prompt.submit({ text: '/effort high', wait: false, origin: { kind: 'composer' }, command: { name: 'effort', args: 'high' } })
  await seen.clock.settle()
  expect(await shown($, BAND, /Enhance failed/)).toMatch(/Enhance failed/)

  await $.prompt.submit({ text: 'what does the build log say?', wait: false, origin: { kind: 'composer' } })
  await seen.clock.settle()
  expect(await shown($, BAND, /Enhance failed/)).toBeUndefined()
})

test('a submit of other text while the prompt is not in the box leaves the result ready', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')
  await press($, seen, BAND, 'band-restore')

  await $.prompt.submit({ text: 'what does the build log say?', wait: false, origin: { kind: 'composer' } })
  await seen.clock.settle()
  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is ready')

  await press($, seen, BAND, 'band-use')
  await $.prompt.submit({ text: 'prompt', wait: false, origin: { kind: 'composer' } })
  await seen.clock.settle()

  expect(lastRecord(seen)).toMatchObject({ sent: 'as-is', sentText: null })
})

for (const [what, sent, texts] of [
  ['the prompt', 'as-is', ['prompt']],
  ['the prompt with more', 'edited', ['prompt\n\nAlso check the signup.']],
  ['other text, then the prompt', 'dropped', ['what changed?', 'prompt']],
] as const) {
  test(`a submit of ${what} after Dismiss records ${sent}`, async ($, on) => {
    const seen = stubSession(on, { replies: [PROMPT, READING] })
    await typed($, seen, 'a draft')
    await press($, seen, BAND, 'band-dismiss')

    for (const text of texts) {
      await $.prompt.submit({ text, wait: false, origin: { kind: 'composer' } })
      await seen.clock.settle()
    }

    expect(lastRecord(seen).sent).toBe(sent)
  })
}

test('a new run after Dismiss ends the wait for a send of the dismissed prompt', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING, resultLine('```paste\nsecond prompt\n```'), READING] })
  await typed($, seen, 'a draft')
  await press($, seen, BAND, 'band-dismiss')
  await typed($, seen, 'another draft')

  await $.prompt.submit({ text: 'prompt', wait: false, origin: { kind: 'composer' } })
  await seen.clock.settle()

  expect(recordOfDraft(seen, 'a draft').sent).toBe('dropped')
})

test('a copied prompt that is dismissed records copied', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')

  await press($, seen, BAND, 'band-copy')
  await press($, seen, BAND, 'band-dismiss')

  expect(lastRecord(seen)).toMatchObject({ sent: 'copied', sentText: null })
})

const PAST = {
  startedAt: '2026-11-20T10:00:00.000Z',
  draft: 'an old draft\nsecond line',
  seconds: 71,
  costUsd: 0.479,
  outcome: { kind: 'enhanced', prompt: 'an old prompt' },
}
const FAILED = { startedAt: '2026-11-21T09:30:00.000Z', draft: 'a failed draft', seconds: 3, costUsd: 0, outcome: { kind: 'failed', reason: 'no result' } }
const RECORDS = {
  [`${RUNS_DIR}/2026-11-20T10-00-00.000Z-aaaa.json`]: JSON.stringify(PAST),
  [`${RUNS_DIR}/2026-11-21T09-30-00.000Z-bbbb.json`]: JSON.stringify(FAILED),
  [`${RUNS_DIR}/2026-10-24T11-59-59.000Z-cccc.json`]: JSON.stringify({ ...PAST, startedAt: '2026-10-24T11:59:59.000Z' }),
  [`${RUNS_DIR}/2026-10-24T12-00-01.000Z-dddd.json`]: JSON.stringify({ ...PAST, startedAt: '2026-10-24T12:00:01.000Z' }),
}
const CANCELLED = { startedAt: '2026-11-23T11:20:00.000Z', draft: 'a cancelled draft', outcome: { kind: 'cancelled' } }
const AHEAD = { startedAt: '2026-11-24T12:00:00.000Z', draft: 'a draft from a fast clock', seconds: 5, costUsd: 0.004, outcome: { kind: 'enhanced', prompt: 'p' } }
const EDGE_RECORDS = {
  [`${RUNS_DIR}/2026-11-23T11-20-00.000Z-eeee.json`]: JSON.stringify(CANCELLED),
  [`${RUNS_DIR}/2026-11-23T11-59-30.000Z-ffff.json`]: JSON.stringify({ ...PAST, startedAt: '2026-11-23T11:59:30.000Z' }),
  [`${RUNS_DIR}/2026-11-23T09-00-00.000Z-gggg.json`]: JSON.stringify({ ...PAST, startedAt: '2026-11-23T09:00:00.000Z' }),
  [`${RUNS_DIR}/2026-11-24T12-00-00.000Z-hhhh.json`]: JSON.stringify(AHEAD),
}

test('/enhance-runs lists the recent runs, newest first, with age, seconds and cost, and copies the prompt of one', async ($, on) => {
  const seen = stubSession(on, { replies: [], files: RECORDS })

  await $.command.run({ ...TYPED, command: 'enhance-runs', args: '' })
  expect(seen.opened).toEqual(['enhance-runs'])

  const ui = await $.ui.mount(RUNS)
  const texts = (await ui.findAll({ type: 'Text' })).map(row => row.text)
  expect(texts.slice(0, 8)).toEqual([
    'Recent runs',
    'newest first',
    '✗ failed',
    '2 d ago · 3 s',
    'a failed draft',
    '✓ enhanced',
    '3 d ago · 71 s · $0.48',
    'an old draft',
  ])
  expect(await ui.find({ key: 'put-back' })).toBeUndefined()
  expect(await ui.find({ key: 'copy-0' })).toBeUndefined()
  await ui.press({ key: 'copy-1' })
  await ui.unmount()
  expect(seen.copied).toEqual(['an old prompt'])
})

test('a run row leaves out each fact its record lacks, and marks an outcome that is neither enhanced nor failed with a ring', async ($, on) => {
  stubSession(on, { replies: [], files: EDGE_RECORDS })

  await $.command.run({ ...TYPED, command: 'enhance-runs', args: '' })

  const ui = await $.ui.mount(RUNS)
  const texts = (await ui.findAll({ type: 'Text' })).map(row => row.text)
  await ui.unmount()
  expect(texts.slice(2)).toEqual([
    '✓ enhanced',
    '5 s · <$0.01',
    'a draft from a fast clock',
    '✓ enhanced',
    'just now · 71 s · $0.48',
    'an old draft',
    '○ cancelled',
    '40 min ago',
    'a cancelled draft',
    '✓ enhanced',
    '3 h ago · 71 s · $0.48',
    'an old draft',
  ])
})

test('with no record, the runs pane says so', async ($, on) => {
  stubSession(on, { replies: [] })

  await $.command.run({ ...TYPED, command: 'enhance-runs', args: '' })

  const ui = await $.ui.mount(RUNS)
  const texts = (await ui.findAll({ type: 'Text' })).map(row => row.text)
  await ui.unmount()
  expect(texts).toEqual(['Recent runs', 'No enhance run has left a record yet.'])
})

test('a session start lists the commands and deletes the records that started more than 30 days ago', async ($, on) => {
  const seen = stubSession(on, { replies: [], files: RECORDS })

  await $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })

  expect(seen.registered).toEqual([
    { name: 'enhance', immediate: true },
    { name: 'enhance-fast', immediate: true },
    { name: 'enhance-runs', immediate: true },
  ])
  expect([...seen.written.keys()].map(path => path.slice(RUNS_DIR.length + 1)).sort()).toEqual([
    '2026-10-24T12-00-01.000Z-dddd.json',
    '2026-11-20T10-00-00.000Z-aaaa.json',
    '2026-11-21T09-30-00.000Z-bbbb.json',
  ])
})

test("the runs pane's card shows the session's last draft and puts it back in the box", async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'my draft')
  await press($, seen, BAND, 'band-dismiss')
  seen.box.text = ''

  await $.command.run({ ...TYPED, command: 'enhance-runs', args: '' })
  expect(seen.opened.at(-1)).toBe('enhance-runs')
  const ui = await $.ui.mount(RUNS)
  const texts = (await ui.findAll({ type: 'Text' })).map(row => row.text)
  await ui.unmount()
  expect(texts.slice(0, 2)).toEqual(['Last draft of this session', 'my draft'])
  await press($, seen, RUNS, 'put-back')

  expect(seen.box.text).toBe('my draft')
})

test('Put draft in box over a prompt that is in the box leaves the result behind Use prompt', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'my draft')
  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is in the box')

  await $.command.run({ ...TYPED, command: 'enhance-runs', args: '' })
  await press($, seen, RUNS, 'put-back')

  expect(seen.box.text).toBe('my draft')
  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is ready')
})

const NO_ROOM = { ...BAND, props: { ...BAND.props, maxRows: 0, scroll: { offset: 0, bodyRows: 0 } } } as const

function transcriptRow(id: string) {
  return { plugin: 'enhance', component: 'Placed', requestId: id, surface: 'terminal', props: { id, plugin: 'enhance' } } as const
}

async function buttons($: Engine, site: Site): Promise<number> {
  const ui = await $.ui.mount(site)
  const found = await ui.findAll({ type: 'Button' })
  await ui.unmount()

  return found.length
}

test('the result row is drawn in the transcript only while the band has no room, and by this plugin alone', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')

  await buttons($, BAND)
  expect(seen.placed).toEqual([])

  await buttons($, NO_ROOM)
  await buttons($, NO_ROOM)
  expect(seen.placed).toHaveLength(1)
  const [id = ''] = seen.placed
  expect(await buttons($, transcriptRow(id))).toBe(6)
  expect(await buttons($, { ...transcriptRow(id), props: { id, plugin: 'other' } })).toBe(0)
  expect(await buttons($, transcriptRow('enhance-row-0'))).toBe(0)
  await press($, seen, transcriptRow(id), 'row-copy')
  expect(seen.copied).toEqual(['prompt'])

  await buttons($, BAND)
  expect(await buttons($, transcriptRow(id))).toBe(0)

  await buttons($, NO_ROOM)
  expect(seen.placed).toHaveLength(2)
  expect(await buttons($, transcriptRow(id))).toBe(0)
  expect(await buttons($, transcriptRow(seen.placed[1] ?? ''))).toBe(6)

  await press($, seen, transcriptRow(seen.placed[1] ?? ''), 'row-dismiss')
  expect(await buttons($, transcriptRow(seen.placed[1] ?? ''))).toBe(0)
  await buttons($, BAND)
})

test('with no room above the prompt, a failed run is told in the transcript', async ($, on) => {
  const seen = stubSession(on, { replies: [NO_RESULT] })
  await typed($, seen, 'a draft')

  await buttons($, NO_ROOM)

  expect(await shown($, transcriptRow(seen.placed[0] ?? ''), /Enhance failed/)).toMatch(/The draft is back in the box/)
  await press($, seen, transcriptRow(seen.placed[0] ?? ''), 'row-dismiss')
  await buttons($, BAND)
})

test('a row the conversation refuses is told once in a toast', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING], placeRefusal: 'past the cap' })
  await typed($, seen, 'a draft')
  const before = seen.toasts.length

  await buttons($, NO_ROOM)
  await buttons($, NO_ROOM)

  expect(seen.toasts.slice(before)).toEqual(['The enhance buttons have no room above the prompt, and the conversation took no row for them: past the cap'])
})

test('a band the person collapsed keeps the result row out of the transcript', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')

  await buttons($, { ...NO_ROOM, props: { ...NO_ROOM.props, isCollapsed: true } })

  expect(seen.placed).toEqual([])
})

test('a task notification leaves a ready result in place', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')

  await $.prompt.submit({ text: 'a background task ended', wait: false, origin: { kind: 'task-notification' } })
  await seen.clock.settle()

  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is in the box')
  expect(lastRecord(seen).sent).toBeNull()
})

test('a Revise turn that fails keeps the earlier prompt and its record', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING, NO_RESULT], answers: ['make it shorter'] })
  await typed($, seen, 'a draft')

  await press($, seen, BAND, 'band-revise')

  const [first] = seen.spawned.map(spawn => spawn.argv)
  const copyId = first?.[first.indexOf('--session-id') + 1] ?? ''
  expect(seen.spawned.length).toBe(3)
  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is in the box')
  expect(lastRecord(seen).outcome).toMatchObject({ kind: 'enhanced', prompt: 'prompt' })
  expect(seen.ran.filter(argv => argv.includes(`${copyId}.jsonl`))).toEqual([])
  expect(seen.toasts.length).toBe(1)
  expect(seen.toasts[0]).toMatch(/^Revise failed/)
})

test('a prompt sent from the box during a Revise stops the Revise and records the earlier prompt as sent', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING, HELD], answers: ['make it shorter'] })
  await typed($, seen, 'a draft')
  await press($, seen, BAND, 'band-revise')
  expect(await shown($, BAND, /Enhancing the draft/)).toMatch(/Enhancing the draft/)

  const sent = $.prompt.submit({ text: 'prompt', wait: false, origin: { kind: 'composer' } })
  await seen.clock.advance(1000)
  await sent
  await seen.clock.advance(1000)

  expect(seen.submitted).toEqual(['prompt'])
  expect(lastRecord(seen)).toMatchObject({ outcome: { kind: 'enhanced', prompt: 'prompt' }, sent: 'as-is', earlierPrompts: [] })
  expect(await shown($, BAND, /Enhanc/)).toBeUndefined()
  expect(seen.notified).toEqual(['Enhanced prompt is ready'])
})

test('other text sent during a Revise while the box holds something else leaves the Revise running', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING, HELD], answers: ['make it shorter'] })
  await typed($, seen, 'a draft')
  await press($, seen, BAND, 'band-restore')
  await press($, seen, BAND, 'band-revise')

  const sent = $.prompt.submit({ text: 'what does the build log say?', wait: false, origin: { kind: 'composer' } })
  await seen.clock.advance(1000)
  await sent
  await seen.clock.advance(1000)

  expect(await shown($, BAND, /Enhancing the draft/)).toMatch(/Enhancing the draft/)
  expect(lastRecord(seen).sent).toBe(null)
})

test('a slash command that sends the prompt during a Revise stops the Revise and records the prompt as sent', async ($, on) => {
  const seen = stubSession(on, { replies: [COMMAND_PROMPT, READING, HELD], answers: ['make it shorter'] })
  await typed($, seen, 'a draft')
  await press($, seen, BAND, 'band-revise')

  const sent = $.prompt.submit({ text: '/grill-me the plan', wait: false, origin: { kind: 'composer' }, command: { name: 'grill-me', args: 'the plan' } })
  await seen.clock.advance(1000)
  await sent
  await seen.clock.advance(1000)

  expect(lastRecord(seen)).toMatchObject({ outcome: { prompt: '/grill-me the plan' }, sent: 'as-is' })
  expect(await shown($, BAND, /Enhanc/)).toBeUndefined()
})

test('a Send that is refused keeps the result and records nothing as sent', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING], isSubmitRefused: true })
  await typed($, seen, 'a draft')

  await press($, seen, BAND, 'band-send')

  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is in the box')
  expect(seen.box.text).toBe('prompt')
  expect(lastRecord(seen).sent).toBeNull()
})

test('a slash command leaves a ready result in place', async ($, on) => {
  const seen = stubSession(on, { replies: [PROMPT, READING] })
  await typed($, seen, 'a draft')

  await $.prompt.submit({ text: '/effort high', command: { name: 'effort', args: 'high' }, wait: false, origin: { kind: 'composer' } })
  await seen.clock.settle()

  expect(await shown($, BAND, /Enhanced prompt/)).toBe('Enhanced prompt is in the box')
  expect(lastRecord(seen).sent).toBeNull()
})

// The kit raises prompt.change on its $, but its Engine type lists only the calls a hook can make on its own $.
type PromptChange = { change: (e: PromptChangeInput) => Promise<PromptChangeResult> }

async function changed($: Engine, seen: Seen, origin: PromptChangeInput['origin']): Promise<void> {
  const prompt = $.prompt as Engine['prompt'] & PromptChange
  await prompt.change({ text: seen.box.text, cursor: 0, origin })
  await seen.clock.settle()
}

async function recall($: Engine, seen: Seen, entry: string): Promise<void> {
  seen.box.text = entry
  await changed($, seen, { kind: 'history' })
}

const RUN_ENDS = [
  ['a prompt put in the box', { box: 'fix the login', replies: [PROMPT, READING] }, async ($: Engine, seen: Seen) => press($, seen, BAND, 'enhance')],
  [
    'a prompt that was dismissed',
    { box: 'fix the login', replies: [PROMPT, READING] },
    async ($: Engine, seen: Seen) => {
      await press($, seen, BAND, 'enhance')
      await press($, seen, BAND, 'band-dismiss')
    },
  ],
  ['a failed run beside other text in the box', { box: 'typed here', replies: [NO_RESULT] }, async ($: Engine, seen: Seen) => typed($, seen, 'fix the login')],
] as const

for (const [end, script, run] of RUN_ENDS) {
  test(`after ${end}, the first history recall brings the draft back and the next one is left alone`, async ($, on) => {
    const seen = stubSession(on, script)
    await run($, seen)
    expect(seen.box.text).not.toBe('fix the login')

    await recall($, seen, 'newest entry')
    expect(seen.box.text).toBe('fix the login')

    await recall($, seen, 'older entry')
    expect(seen.box.text).toBe('older entry')
  })
}

const OFFER_ENDS = [
  ['a submit from the box', async ($: Engine) => $.prompt.submit({ text: 'prompt', wait: false, origin: { kind: 'composer' } })],
  ['Send', async ($: Engine, seen: Seen) => press($, seen, BAND, 'band-send')],
  [
    'Restore draft',
    async ($: Engine, seen: Seen) => {
      await press($, seen, BAND, 'band-restore')
      await changed($, seen, { kind: 'plugin', name: 'enhance' })
    },
  ],
  ['/clear', async ($: Engine) => $.session.end({ reason: 'clear', sessionId: SESSION_ID, resume: { id: SESSION_ID } })],
] as const

for (const [end, act] of OFFER_ENDS) {
  test(`after ${end}, a history recall is left alone`, async ($, on) => {
    const seen = stubSession(on, { box: 'fix the login', replies: [PROMPT, READING] })
    await press($, seen, BAND, 'enhance')

    await act($, seen)
    await seen.clock.settle()
    await recall($, seen, 'newest entry')

    expect(seen.box.text).toBe('newest entry')
  })
}

test('a notes line that carries its label without a list mark is still read, and a label inside a sentence is not', () => {
  const notes = '- Understood goal: Fix the login bug.\n\nEffort: medium recommended; this session: medium\n**Case:** Standard\nThe Receiver: label is missing.'

  expect(bulletOf(notes, 'Understood goal')).toBe('Fix the login bug.')
  expect(bulletOf(notes, 'Effort')).toBe('medium recommended; this session: medium')
  expect(bulletOf(notes, 'Case')).toBe('Standard')
  expect(bulletOf(notes, 'Receiver')).toBe(null)
})

test('the case of a run record is one of the four case names, however the notes spell the bullet', () => {
  const spellings: [string, string | null][] = [
    ['- Case: Standard', 'Standard'],
    ['- **Case: Standard**', 'Standard'],
    ['- **Case:** Standard', 'Standard'],
    ['- **Case: Standard.**', 'Standard'],
    ['- Case: Standard.', 'Standard'],
    ['- Case: Standard. The draft was a bare command, with no goal, scope or check stated.', 'Standard'],
    ['- **Case: Standard**. The draft names the commits but no metrics, sources or proof.', 'Standard'],
    ['- Case: Ready. The draft names its goal and its scope, and the `retro` skill is in this session\'s skill list.', 'Ready'],
    ['- Case: `open`', 'Open'],
    ['- Case: Portable, as the draft asks for any repository', 'Portable'],
    ['- Case: Standardised wording', null],
    ['- Case: none of them', null],
    ['- Receiver: a new session', null],
  ]

  for (const [bullet, named] of spellings) {
    expect(caseOf(`- Understood goal: Fix the login bug.\n${bullet}\n- Effort: high`)).toBe(named)
  }
})

test('a question block before an unclosed paste block is unusable', () => {
  expect(parseReply('```question\nWhich page?\n```\n```paste\ncut off').kind).toBe('unusable')
})

const TALK: readonly Said[] = [{ role: 'user', text: 'is the limiter on?', toolUses: [] }, { role: 'assistant', text: 'No.', toolUses: [] }]
const FAST_REPLY = '- Understood goal: Turn the limiter on.\n- Receiver: this conversation\n- Case: Standard\n\n```paste Limiter\nTurn the limiter on.\n```'

async function typedFast($: Engine, seen: Seen, draft: string): Promise<void> {
  await $.command.run({ ...TYPED, command: 'enhance-fast', args: draft })
  await seen.clock.settle()
}

function fastScript(more: Partial<Script> = {}): Script {
  return { replies: [], turns: 1, messages: TALK, isCacheWarm: () => true, ...more }
}

test('/enhance-fast in a warm conversation forks it with the rules and the draft, and starts no copy', async ($, on) => {
  const seen = stubSession(on, fastScript({ forks: [{ text: FAST_REPLY }] }))

  await typedFast($, seen, 'go ahead')

  expect(seen.spawned).toEqual([])
  expect(seen.forked.length).toBe(1)
  expect(seen.forked[0]?.effort).toBe('low')
  expect(seen.forked[0]?.prompt).toMatch(/<rules>\nthe fast rules\n<\/rules>[\s\S]*<draft>\ngo ahead\n<\/draft>/)
  expect(seen.box.text).toBe('Turn the limiter on.')
  expect(lastRecord(seen)).toMatchObject({ route: 'fork', model: 'claude-test-1', case: 'Standard', costUsd: null, guides: [], tokens: { input: 10, output: 20, cacheRead: 3000, cacheCreation: 40 } })
})

for (const [why, more, forks] of [
  ["the conversation's prompt cache has expired", { isCacheWarm: () => false, forks: [{ text: FAST_REPLY }] }, 0],
  ['this session has no conversation yet', { turns: 0, messages: [], forks: [{ text: FAST_REPLY }] }, 0],
  ['there is no conversation to fork', { forks: [{ reason: 'nothing-to-fork' }] }, 1],
] as const satisfies readonly (readonly [string, Partial<Script>, number])[]) {
  test(`/enhance-fast runs the copy and says that ${why}`, async ($, on) => {
    const seen = stubSession(on, fastScript({ replies: [PROMPT, READING], ...more }))

    await typedFast($, seen, 'go ahead')

    expect(seen.forked.length).toBe(forks)
    expect(draftsOf(seen)).toEqual(['go ahead'])
    expect(seen.box.text).toBe('prompt')
    expect(seen.toasts).toEqual([`No fast rewrite, because ${why}. The full copy writes the prompt`])
    expect(lastRecord(seen).route).toBe('copy')
  })
}

const TURN = { answer: 'No.', durationMs: 1, isAborted: false, turnId: 't1', reason: 'answer' } as const
const USAGE = { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: 1, cache_creation_input_tokens: 1 }

for (const [what, served, forks] of [
  ['another model served the last turn', 'claude-test-2', 0],
  ['the session names the same model with a context size', 'claude-test-1-20261201', 1],
] as const) {
  test(`/enhance-fast makes ${forks} forks when ${what}`, async ($, on) => {
    const seen = stubSession(on, fastScript({ replies: [PROMPT, READING], forks: [{ text: FAST_REPLY }], model: () => 'claude-test-1[1m]' }))
    await $.turn.complete({ ...TURN, usage: { ...USAGE, model: served } })
    await $.turn.complete({ ...TURN, reason: 'aborted', isAborted: true })
    await $.turn.complete({ ...TURN, agentId: 'a1', usage: { ...USAGE, model: 'claude-test-3' } })

    await typedFast($, seen, 'go ahead')

    expect(seen.forked.length).toBe(forks)
    expect(seen.toasts).toEqual(forks === 1 ? [] : ['No fast rewrite, because the model changed since the last turn. The full copy writes the prompt'])
  })
}

test('a Revise of a forked prompt after /model and a turn names and records the new model', async ($, on) => {
  let model = 'claude-test-1'
  const seen = stubSession(on, fastScript({ forks: [{ text: FAST_REPLY }, { text: FAST_REPLY }], answers: ['make it shorter'], model: () => model }))
  await typedFast($, seen, 'go ahead')
  model = 'claude-test-2'
  await $.turn.complete({ ...TURN, usage: { ...USAGE, model } })

  await press($, seen, BAND, 'band-revise')

  expect(seen.forked[1]?.prompt).toMatch(/on claude-test-2\./)
  expect(lastRecord(seen).model).toBe('claude-test-2')
})

test('a question answered after the cache expired makes no second fork', async ($, on) => {
  const seen: Seen = stubSession(on, fastScript({ forks: [{ text: '```question\nWhich one?\n- a\n- b\n```' }, { text: FAST_REPLY }], answers: ['a'], isCacheWarm: () => seen.forked.length === 0 }))

  await typedFast($, seen, 'go ahead')

  expect(seen.forked.length).toBe(1)
  expect(lastRecord(seen).outcome).toEqual({
    kind: 'failed',
    reason: "the conversation's prompt cache has expired, so a fork would pay for the whole conversation again. Run /enhance instead",
    notes: '',
  })
})

type ForkOptions = { signal: AbortSignal }

// These drive sessionFork with an engine that holds only what it calls, so a held fork ends by its signal alone.
function heldEngine(seen: { isAborted: boolean; late: (() => void) | null }) {
  return {
    clock: {
      sleep: () =>
        new Promise<void>(resolve => {
          seen.late = resolve
        }),
    },
    model: {
      fork: (_: unknown, { signal }: ForkOptions) =>
        new Promise(resolve => {
          signal.addEventListener('abort', () => {
            seen.isAborted = true
            resolve({ isAnswered: false, reason: 'aborted', usage: USAGE })
          })
        }),
    },
  } as unknown as EngineInterface
}

test('stop aborts the running fork', async () => {
  const seen = { isAborted: false, late: null }
  const cancel = { isCancelled: false }
  const fork = sessionFork(heldEngine(seen), 5000, cancel)
  const turn = fork.send('a request')
  await Promise.resolve()

  cancel.isCancelled = true
  await fork.stop()

  expect(await turn).toEqual({ kind: 'cancelled' })
  expect(seen.isAborted).toBe(true)
})

test('a fork that runs past the turn time limit is aborted and fails with the limit', async () => {
  const seen: { isAborted: boolean; late: (() => void) | null } = { isAborted: false, late: null }
  const turn = sessionFork(heldEngine(seen), 5000, { isCancelled: false }).send('a request')
  await Promise.resolve()

  seen.late?.()

  expect(await turn).toEqual({ kind: 'failed', reason: 'the fork did not answer in 5 s', notes: '' })
  expect(seen.isAborted).toBe(true)
})

test('a Revise of a forked prompt forks again with the earlier prompt and the change', async ($, on) => {
  const seen = stubSession(on, fastScript({ forks: [{ text: FAST_REPLY }, { text: '```paste\nshort\n```' }], answers: ['make it shorter'] }))
  await typedFast($, seen, 'go ahead')

  await press($, seen, BAND, 'band-revise')

  expect(seen.spawned).toEqual([])
  expect(seen.forked[1]?.prompt).toMatch(/<draft>\ngo ahead\n<\/draft>[\s\S]*Turn the limiter on\.[\s\S]*Revise: make it shorter/)
  expect(lastRecord(seen)).toMatchObject({ route: 'fork', outcome: { prompt: 'short' }, earlierPrompts: ['Turn the limiter on.'] })
})

test('a Revise of a forked prompt whose cache expired keeps the prompt and forks nothing', async ($, on) => {
  let isWarm = true
  const seen = stubSession(on, fastScript({ forks: [{ text: FAST_REPLY }], answers: ['make it shorter'], isCacheWarm: () => isWarm }))
  await typedFast($, seen, 'go ahead')
  isWarm = false

  await press($, seen, BAND, 'band-revise')

  expect([seen.forked.length, seen.spawned.length]).toEqual([1, 0])
  expect(seen.box.text).toBe('Turn the limiter on.')
  expect(seen.toasts.at(-1)).toMatch(/^Revise failed, and the earlier prompt stays: the conversation's prompt cache has expired/)
})

test('an unusable fork reply gets one repair fork that holds the earlier turn, and Retry after a second one forks again', async ($, on) => {
  const seen = stubSession(on, fastScript({ forks: [{ text: 'no block' }, { text: 'still none' }, { text: FAST_REPLY }] }))
  await typedFast($, seen, 'go ahead')
  expect(seen.forked[1]?.prompt).toMatch(/<draft>\ngo ahead[\s\S]*no block[\s\S]*Your reply was unusable/)
  expect(lastRecord(seen).outcome.kind).toBe('failed')

  await press($, seen, BAND, 'band-retry')

  expect(seen.forked.length).toBe(3)
  expect(seen.spawned).toEqual([])
  expect(seen.box.text).toBe('Turn the limiter on.')
})

test('Cancel during a fork puts the draft back and takes no later reply', async ($, on) => {
  const seen = stubSession(on, fastScript({ forks: [HELD] }))
  await $.command.run({ ...TYPED, command: 'enhance-fast', args: 'go ahead' })
  await seen.clock.advance(2000)

  const ui = await $.ui.mount(BAND)
  await ui.press({ key: 'band-cancel' })
  await ui.unmount()
  expect(seen.forked[0]?.isAborted).toBe(true)
  await seen.clock.advance(60_000)

  expect(seen.box.text).toBe('go ahead')
  expect(lastRecord(seen).outcome.kind).toBe('cancelled')
})

for (const [status, cause] of [
  [529, 'overloaded (HTTP 529)'],
  [null, 'overloaded'],
] as const) {
  test(`a fork that the API refuses with the status ${status} fails with "${cause}"`, async ($, on) => {
    const seen = stubSession(on, fastScript({ forks: [{ status }] }))

    await typedFast($, seen, 'go ahead')

    expect(lastRecord(seen).outcome).toEqual({ kind: 'failed', reason: `the fork gave no reply: ${cause}`, notes: '' })
  })
}
