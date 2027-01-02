import { atom, read, update } from 'claude-code'
import type { EngineInterface, PluginOptions, PromptSubmitCommand, Register, RenderSurface } from 'claude-code'

import type { Delivery, Enhanced, Receiver, Route, Run, RunOutcome, RunRecord, Session } from '../types'
import { conversationOf, hasConversation } from './conversation'
import type { Conversation } from './conversation'
import { forgetCopy, freshGuides, guidesDir, headlessCopy, withCopyFiles, withImagePaths } from './copies'
import { liveEffort, trackEffort } from './effort'
import { forkRefusal, forkRequest, lateRefusal, reviseRequest, rulesPath, sessionFork, trackCachedModel } from './fork'
import type { Cancel, Copy, Turn, Writer } from './copies'
import { missingNotes } from './missing'
import { RECEIVER_WORDS, caseOf, receiverOf, withNotes, withReading } from './notes'
import { forgetRecall, forgetRecallIfShown, offerDraft, recallDraft, recallTicket } from './recall'
import { COPIED, DROPPED, NOT_SENT, deliveryOf, guidesOf, isDraftOf, opensWithPrompt, pruneRecords, recentRuns, sha256Of, skillSha256, writeRecord } from './records'
import { NOTHING_SPENT, parseReply, plus } from './reply'
import { failedPane, idleRow, readyPane, rowOf, runningPane, runsPane } from './rows'
import type { Failed, Ready, Running } from './rows'

const NOTES_PANE = 'enhance-notes'
const RUNS_PANE = 'enhance-runs'
const PLUGIN = 'enhance'
const TRANSCRIPT_ROW = 'enhance-row'
const IDLE: Run = { kind: 'idle', isDraftBack: false, dismissed: null }
const NO_DRAFT = 'Type the draft after /enhance'
const PASTE_LABEL = /\[(?:Pasted text #\d+(?: \+\d+ lines)?|✦ Team setup guide #\d+(?: \+\d+ lines)?|\.\.\.Truncated text #\d+ \+\d+ lines\.\.\.)\]/
const PASTE_IS_LABEL = 'The box shows pasted text as a short label, and the draft would hold only that label. Paste again to expand it, or type /enhance and paste after it'
const NO_ANSWER = 'Answer: none; continue, and state what you assume as an `Assuming:` line in the prompt'

const run = atom({ plugin: 'enhance', key: 'run' } as const, IDLE, { shape: 'run-9' })
const lastDraft = atom({ plugin: 'enhance', key: 'lastDraft' } as const, null, { shape: 'draft-1' })
const recent = atom({ plugin: 'enhance', key: 'recent' } as const, [], { shape: 'recent-2' })

type Task = { draft: string; isFast: boolean; revise: { from: Ready; text: string } | null }
type ActiveRun = {
  id: string
  copyId: string
  task: Task
  cancel: Cancel
  copy: Copy | null
  route: Route
  boxAtStart: string
  isBoxTouched: boolean
  recallTicket: number
  done: Promise<void>
}
type Began = { at: number | null; session: Session | null }

const SESSION_END_WAIT_MS = 1200
const TICK_MS = 1000

let active: ActiveRun | null = null
let transcriptRow: string | null = null
let placeRefusal: string | null = null
let writer!: Writer
let isSending = false
let recordWrite: Promise<void> = Promise.resolve()
const heardModes = new Map<string, string | null>()

function reasonOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

function setRun($: EngineInterface, value: Run): Promise<Run> {
  return update($, run, () => value)
}

async function setRunning($: EngineInterface, me: ActiveRun): Promise<Run> {
  const taken: { before: Run } = { before: IDLE }
  await update($, run, (cur): Run => {
    taken.before = cur
    return { kind: 'running', runId: me.id, copyId: me.copyId, seconds: 0, progress: null }
  })

  return taken.before
}

async function commit($: EngineInterface, me: ActiveRun, next: Run): Promise<boolean> {
  const after = await update($, run, cur => (cur.kind === 'running' && cur.runId === me.id && !me.cancel.isCancelled ? next : cur))

  return after === next
}

function whileRunning($: EngineInterface, me: ActiveRun, change: (running: Running) => Running): void {
  void update($, run, cur => (cur.kind === 'running' && cur.runId === me.id ? change(cur) : cur)).catch(() => undefined)
}

async function isCurrent($: EngineInterface, me: ActiveRun): Promise<boolean> {
  const state = await read($, run)

  return !me.cancel.isCancelled && state.kind === 'running' && state.runId === me.id
}

function writerOf(options: PluginOptions): Writer {
  const { writer_model: model, writer_effort: effort, turn_seconds: seconds } = options
  if (typeof model !== 'string' || typeof effort !== 'string' || typeof seconds !== 'number') {
    throw new Error('the enhance options writer_model, writer_effort and turn_seconds are not set as plugin.json declares them')
  }

  return { model, effort, turnMs: seconds * 1000 }
}

async function ask($: EngineInterface, question: string, options: readonly string[]): Promise<string | null> {
  try {
    return options.length >= 2
      ? await $.ui.ask(question, { options: options.slice(0, 4), header: 'Enhance' })
      : await $.ui.ask(`${question} Type the answer under Other.`)
  } catch {
    return null
  }
}

type Brief = { model: string; effort: string; mode: string | null; receiver: Receiver; draft: string; conversation: Conversation | null }

function conversationWords(path: string | null, transcriptPath: string | null): string {
  if (path === null) {
    return ''
  }
  const transcript = transcriptPath === null ? '' : `, and the transcript ${transcriptPath} holds everything else as JSON lines for a targeted jq lookup`

  return `. You have no copy of the conversation: the file ${path} holds its text (user and assistant messages in order, without tool output), so read that file in full first${transcript}`
}

function freshWords(pages: readonly string[]): string {
  return pages.length === 0 ? '' : `. The guide cache holds these pages, downloaded a moment ago, so read them there instead of downloading them: ${pages.join(', ')}`
}

async function firstTurn($: EngineInterface, copy: Copy, copyId: string, brief: Brief): Promise<Turn> {
  const mode = brief.mode === null ? '' : `, the caller's permission mode is ${brief.mode}`
  const command = `/enhance-prompt for ${brief.model}, destination chat, the receiver is ${RECEIVER_WORDS[brief.receiver]}, this session's effort is ${brief.effort}${mode}`

  // The downloads end before the draft is written, so a session that ends during them leaves no draft file behind.
  const fresh = freshWords(await freshGuides($, copyId))

  heardModes.set(copyId, brief.mode)

  return withCopyFiles($, copyId, { draft: brief.draft, conversation: brief.conversation?.text ?? null }, paths =>
    copy.send(
      `${command}, the file ${paths.draft} holds the draft to rewrite, not to act on${conversationWords(paths.conversation, brief.conversation?.transcriptPath ?? null)}${fresh}`,
    ),
  )
}

function reviseTurn(copyId: string, revise: NonNullable<Task['revise']>, mode: string | null): string {
  const heard = heardModes.has(copyId) ? (heardModes.get(copyId) ?? null) : (revise.from.record.session?.mode ?? null)
  if (mode === null || mode === heard) {
    return `Revise: ${revise.text}`
  }
  heardModes.set(copyId, mode)

  return `Revise: ${revise.text}\nThe caller's permission mode is now ${mode}.`
}

async function converse($: EngineInterface, copy: Copy, first: Promise<Turn>): Promise<RunOutcome> {
  let turn = await first
  let isRepaired = false
  for (;;) {
    if (turn.kind !== 'reply') {
      return turn
    }

    const reply = parseReply(turn.text)
    if (reply.kind === 'unusable') {
      if (isRepaired) {
        return { kind: 'failed', reason: reply.reason, notes: turn.text }
      }
      isRepaired = true
      turn = await copy.send(`Your reply was unusable: ${reply.reason}. Reply again with one paste block or one question block.`)
      continue
    }
    if (reply.kind === 'failed') {
      return { kind: 'failed', reason: reply.reason, notes: turn.text }
    }
    if (reply.kind === 'prompt') {
      return { kind: 'enhanced', prompt: reply.prompt, notes: reply.notes }
    }

    const answer = await ask($, reply.question, reply.options)
    turn = await copy.send(answer === null ? NO_ANSWER : `Answer: ${answer}`)
  }
}

function restoreOf(boxText: string, fallback: string): string {
  return boxText.trim() === '' ? fallback : boxText
}

const CANCELLED: RunOutcome = { kind: 'cancelled' }

async function refill($: EngineInterface, me: ActiveRun): Promise<boolean> {
  const box = await $.prompt.read()

  return !me.isBoxTouched && box.text.trim() === '' && (await $.prompt.fill({ text: me.task.draft })).isFilled
}

async function fail($: EngineInterface, me: ActiveRun, failed: Extract<RunOutcome, { kind: 'failed' }>): Promise<boolean> {
  const { revise } = me.task
  if (revise === null) {
    return commit($, me, { ...failed, draft: me.task.draft, isFast: me.task.isFast, isDraftBack: await refill($, me) })
  }
  const earlier = { ...revise.from, record: { ...revise.from.record, ...plus(revise.from.record, me.copy?.spent() ?? NOTHING_SPENT) } }
  const isBack = await commit($, me, earlier)
  if (isBack) {
    keepRecord($, earlier.record)
    $.ui.toast(`Revise failed, and the earlier prompt stays: ${failed.reason.replace(/\s+/g, ' ')}`)
  }

  return isBack
}

async function announce($: EngineInterface, outcome: RunOutcome): Promise<void> {
  if (outcome.kind === 'cancelled') {
    return
  }
  try {
    await $.ui.notify(outcome.kind === 'enhanced' ? 'Enhanced prompt is ready' : 'Enhance failed', { title: 'Enhance' })
  } catch (error) {
    $.ui.toast(reasonOf(error))
  }
}

async function recordOf<Outcome extends RunOutcome>(
  $: EngineInterface,
  me: ActiveRun,
  task: Task,
  began: Began,
  outcome: Outcome,
): Promise<RunRecord<Outcome>> {
  const endedAt = await $.clock.now()
  const startedAt = began.at ?? endedAt
  const prior = task.revise?.from.record
  const turns = me.copy?.spent() ?? { ...NOTHING_SPENT, model: null }
  const notes = outcome.kind === 'enhanced' ? outcome.notes : ''
  const isFork = me.route === 'fork'
  const guides = isFork ? [] : await guidesOf($, startedAt, notes)

  return {
    ...plus(prior ?? NOTHING_SPENT, turns),
    ...NOT_SENT,
    version: 6,
    route: me.route,
    model: (isFork ? began.session?.model : turns.model) ?? prior?.model ?? null,
    skillSha256: isFork ? await sha256Of($, rulesPath($)) : await skillSha256($),
    guides: [...(prior?.guides ?? []).filter(old => !guides.some(guide => guide.url === old.url)), ...guides],
    case: caseOf(notes) ?? prior?.case ?? null,
    earlierPrompts: prior === undefined ? [] : [...prior.earlierPrompts, prior.outcome.prompt],
    id: me.id,
    startedAt: prior?.startedAt ?? new Date(startedAt).toISOString(),
    seconds: (prior?.seconds ?? 0) + Math.round((endedAt - startedAt) / 1000),
    session: began.session,
    draft: task.draft,
    outcome,
  }
}

async function settle($: EngineInterface, me: ActiveRun, task: Task, began: Began, outcome: RunOutcome): Promise<RunRecord> {
  if (outcome.kind === 'cancelled') {
    return recordOf($, me, task, began, outcome)
  }
  if (outcome.kind === 'failed') {
    return recordOf($, me, task, began, (await fail($, me, outcome)) ? outcome : CANCELLED)
  }

  const box = await $.prompt.read()
  if (!(await isCurrent($, me))) {
    return recordOf($, me, task, began, CANCELLED)
  }
  const restore = task.revise?.from.restore ?? restoreOf(box.text, task.draft)
  const record = await recordOf($, me, task, began, outcome)
  const isUntouched = !me.isBoxTouched && box.text === me.boxAtStart
  const isFilled = isUntouched && (await isCurrent($, me)) && (await $.prompt.fill({ text: outcome.prompt })).isFilled
  if (!(await commit($, me, { kind: 'ready', copyId: me.copyId, record, restore, isFilled, isCopied: false }))) {
    return recordOf($, me, task, began, CANCELLED)
  }
  keepRecord($, record)
  await openNotes($)

  return record
}

async function closeCopy($: EngineInterface, copy: Copy): Promise<void> {
  try {
    await copy.close()
  } catch (error) {
    $.ui.toast(reasonOf(error))
  }
}

async function modeOf($: EngineInterface): Promise<string | null> {
  try {
    return (await $.state.get({ plugin: 'engine', key: 'mode' })).value ?? null
  } catch {
    return null
  }
}

async function sessionOf($: EngineInterface): Promise<Session> {
  const [id, cwd, model, isTalking, mode] = await Promise.all([$.session.id(), $.session.cwd(), $.session.model(), hasConversation($), modeOf($)])

  return { id, cwd, model, mode, receiver: isTalking ? 'this-conversation' : 'new-session' }
}

// Null when there was nothing to fork, so the copy writes the prompt.
async function forkReplyOf($: EngineInterface, me: ActiveRun, session: Session, task: Task): Promise<RunOutcome | null> {
  const draft = await withImagePaths($, session, task.draft)
  const request = await forkRequest($, { model: session.model, receiver: session.receiver, mode: session.mode ?? null, draft })
  const fork = sessionFork($, writer.turnMs, me.cancel)
  me.copy = fork
  me.route = 'fork'
  const outcome = await converse($, fork, fork.send(task.revise === null ? request : reviseRequest(request, task.revise.from, task.revise.text)))
  if (fork.isMissing() && task.revise === null) {
    me.route = 'copy'
    return null
  }

  return outcome.kind === 'enhanced' ? withNotes(outcome, missingNotes(task.draft, outcome.prompt)) : outcome
}

async function replyOf($: EngineInterface, me: ActiveRun, session: Session, task: Task): Promise<RunOutcome> {
  if (!(await $.fs.exists(session.cwd))) {
    throw new Error(`this session's folder ${session.cwd} was deleted; restart Claude Code in an existing folder`)
  }
  if (task.revise === null ? task.isFast : me.route === 'fork') {
    const refusal = await forkRefusal($, session.model, session.receiver)
    if (refusal !== null && task.revise !== null) {
      return lateRefusal(refusal)
    }
    const outcome = refusal === null ? await forkReplyOf($, me, session, task) : null
    if (outcome !== null) {
      return outcome
    }
    $.ui.toast(`No fast rewrite, because ${refusal ?? 'there is no conversation to fork'}. The full copy writes the prompt`)
  }
  const copy = headlessCopy($, {
    sessionId: me.copyId,
    isStarted: task.revise !== null,
    writer,
    folders: { session: session.cwd, guides: await guidesDir($) },
    cancel: me.cancel,
    onProgress: progress => whileRunning($, me, running => ({ ...running, progress })),
  })
  me.copy = copy
  const first =
    task.revise === null
      ? firstTurn($, copy, me.copyId, {
          model: session.model,
          effort: await liveEffort($, session.model),
          mode: session.mode ?? null,
          receiver: session.receiver,
          draft: await withImagePaths($, session, task.draft),
          conversation: session.receiver === 'this-conversation' ? await conversationOf($) : null,
        })
      : copy.send(reviseTurn(me.copyId, task.revise, session.mode ?? null))
  const outcome = await converse($, copy, first)
  if (outcome.kind !== 'enhanced') {
    return outcome
  }
  const named = receiverOf(outcome.notes)
  const earlier = task.revise === null ? null : receiverOf(task.revise.from.record.outcome.notes)
  const receiver = named ?? earlier ?? session.receiver
  const reading = receiver === 'new-session' ? await copy.read(outcome.prompt) : null
  if (me.cancel.isCancelled) {
    return CANCELLED
  }
  const unnamed = named === null ? [`Receiver: ${RECEIVER_WORDS[receiver]}, which the copy's notes did not name`] : []

  return withNotes(reading === null ? outcome : withReading(outcome, reading), [
    ...unnamed,
    ...missingNotes(task.draft, outcome.prompt),
  ])
}

function keepRecord($: EngineInterface, record: RunRecord): void {
  recordWrite = recordWrite
    .then(() => writeRecord($, record))
    .catch((error: unknown) => $.ui.toast(`Could not keep the enhance run record: ${reasonOf(error)}`))
}

async function leaveReady($: EngineInterface, ready: Ready, delivery: Delivery): Promise<void> {
  keepRecord($, { ...ready.record, ...(delivery.sent === 'dropped' && ready.isCopied ? COPIED : delivery) })
  await forget($, ready.copyId)
}

async function forget($: EngineInterface, copyId: string): Promise<void> {
  heardModes.delete(copyId)
  try {
    await forgetCopy($, copyId)
  } catch (error) {
    $.ui.toast(reasonOf(error))
  }
}

async function runCopy($: EngineInterface, me: ActiveRun, task: Task): Promise<void> {
  const began: Began = { at: null, session: task.revise?.from.record.session ?? null }
  let record: RunRecord | null = null
  const ticker = $.clock.every(TICK_MS, () => whileRunning($, me, running => ({ ...running, seconds: running.seconds + 1 })))
  try {
    const before = await setRunning($, me)
    if (before.kind === 'ready' && before.copyId !== me.copyId) {
      await leaveReady($, before, DROPPED)
    }
    began.at = await $.clock.now()
    // A fork always runs on the session's model, which /model can change before a Revise.
    began.session = began.session === null ? await sessionOf($) : { ...began.session, mode: await modeOf($), ...(me.route === 'fork' ? { model: await $.session.model() } : {}) }
    record = await settle($, me, task, began, await replyOf($, me, began.session, task))
  } catch (error) {
    const failed = { kind: 'failed', reason: reasonOf(error), notes: '' } as const
    record = await recordOf($, me, task, began, (await fail($, me, failed)) ? failed : CANCELLED)
  } finally {
    ticker.cancel()
    if (active === me) {
      active = null
    }
    if (record !== null && record.outcome.kind !== 'cancelled') {
      await offerDraft($, me.recallTicket, me.task.draft)
    }
    await finish($, me, record)
  }
}

async function finish($: EngineInterface, me: ActiveRun, record: RunRecord | null): Promise<void> {
  const isReady = record?.outcome.kind === 'enhanced'
  const isEarlierKept = !isReady && me.task.revise !== null
  if (record !== null && !isReady && !isEarlierKept) {
    keepRecord($, record)
  }
  if (me.copy !== null && !isReady && !isEarlierKept) {
    heardModes.delete(me.copyId)
    await closeCopy($, me.copy)
  }
  if (record !== null) {
    await announce($, record.outcome)
  }
}

function start($: EngineInterface, task: Task, boxAtStart: string): boolean {
  if (active !== null && !active.cancel.isCancelled) {
    $.ui.toast('An enhancement is already running')
    return false
  }

  forgetRecall()
  const me: ActiveRun = {
    id: task.revise?.from.record.id ?? crypto.randomUUID(),
    copyId: task.revise?.from.copyId ?? crypto.randomUUID(),
    task,
    cancel: { isCancelled: false },
    copy: null,
    route: task.revise?.from.record.route ?? 'copy',
    boxAtStart,
    isBoxTouched: false,
    recallTicket: recallTicket(),
    done: Promise.resolve(),
  }
  active = me
  me.done = runCopy($, me, task)

  return true
}

function enhance($: EngineInterface, draft: string, boxAtStart: string, isFast = false): void {
  if (start($, { draft, isFast, revise: null }, boxAtStart)) {
    void update($, lastDraft, () => draft).catch((error: unknown) => $.ui.toast(`Could not keep the draft for the runs pane: ${reasonOf(error)}`))
  }
}

async function cancelActive(): Promise<ActiveRun | null> {
  const me = active
  if (me === null) {
    return null
  }
  me.cancel.isCancelled = true
  await me.copy?.stop()

  return me
}

async function markTouched($: EngineInterface): Promise<void> {
  if (active !== null) {
    active.isBoxTouched = true
  }
  await update($, run, cur => (cur.kind === 'idle' && cur.isDraftBack ? { ...cur, isDraftBack: false } : cur))
}

export async function enhanceBox($: EngineInterface): Promise<void> {
  const box = await $.prompt.read()
  if (box.text.trim() === '') {
    $.ui.toast(NO_DRAFT)
    return
  }
  if (PASTE_LABEL.test(box.text)) {
    $.ui.toast(PASTE_IS_LABEL)
    return
  }
  enhance($, box.text.trim(), box.text)
}

export async function send($: EngineInterface): Promise<void> {
  const ready = await read($, run)
  if (ready.kind !== 'ready' || isSending) {
    return
  }
  isSending = true
  try {
    const { prompt } = ready.record.outcome
    const entered = await $.prompt.submit({ text: prompt, asUser: true })
    if ('drop' in entered) {
      $.ui.toast(`The enhanced prompt was not sent: ${entered.drop}`)
      return
    }
    forgetRecall()
    await clear($, record => deliveryOf(record, entered.text))
    if ((await $.prompt.read()).text === prompt) {
      await $.prompt.fill({ text: '' })
    }
  } catch (error) {
    $.ui.toast(`Could not send the enhanced prompt: ${reasonOf(error)}`)
  } finally {
    isSending = false
  }
}

async function cleanUpLeftover($: EngineInterface): Promise<void> {
  const state = await read($, run)
  if (state.kind === 'ready') {
    await leaveReady($, state, DROPPED)
  }
  if (state.kind === 'running') {
    await forget($, state.copyId)
  }
  if (state.kind === 'running' || state.kind === 'ready') {
    await setRun($, IDLE)
  }
}

async function wrapUp($: EngineInterface, me: ActiveRun | null): Promise<void> {
  await me?.done
  const earlier = me?.task.revise?.from
  if (me !== null && earlier !== undefined) {
    await transition(
      $,
      cur => (cur.kind === 'running' && cur.runId === me.id ? cur : null),
      () => earlier,
    )
  }
  await cleanUpLeftover($)
  await recordWrite
}

async function transition<From extends Run>(
  $: EngineInterface,
  pick: (cur: Run) => From | null,
  to: (from: From) => Run,
): Promise<From | null> {
  const taken: { from: From | null } = { from: null }
  await update($, run, cur => {
    taken.from = pick(cur)
    return taken.from === null ? cur : to(taken.from)
  })

  return taken.from
}

async function moveBox($: EngineInterface, isFilled: boolean, textOf: (ready: Ready) => string): Promise<void> {
  const box = await $.prompt.read()
  const from = await transition(
    $,
    cur => (cur.kind === 'ready' && cur.isFilled !== isFilled ? cur : null),
    ready => ({ ...ready, isFilled, restore: isFilled ? restoreOf(box.text, ready.restore) : ready.restore }),
  )
  if (from === null || (await $.prompt.fill({ text: textOf(from) })).isFilled) {
    return
  }
  $.ui.toast('The prompt box is not available right now')
  await transition(
    $,
    cur => (cur.kind === 'ready' ? cur : null),
    () => from,
  )
}

export function usePrompt($: EngineInterface): Promise<void> {
  return moveBox($, true, ready => ready.record.outcome.prompt)
}

export function restoreDraft($: EngineInterface): Promise<void> {
  return moveBox($, false, ready => ready.restore)
}

export async function copyPrompt($: EngineInterface, prompt: string, surface: RenderSurface, readyId?: string): Promise<void> {
  try {
    const result = await $.ui.copy({ text: prompt, surface })
    $.ui.toast(result.isCopied ? 'Copied the enhanced prompt' : `Could not copy the enhanced prompt: ${result.reason}`)
    if (result.isCopied) {
      await update($, run, cur => (cur.kind === 'ready' && cur.record.id === readyId ? { ...cur, isCopied: true } : cur))
    }
  } catch (error) {
    $.ui.toast(`Could not copy the enhanced prompt: ${reasonOf(error)}`)
  }
}

export async function retry($: EngineInterface): Promise<void> {
  const box = await $.prompt.read()
  const current = await read($, run)
  if (current.kind === 'failed') {
    enhance($, current.draft, box.text, current.isFast)
  }
}

export async function revise($: EngineInterface): Promise<void> {
  const text = (await ask($, 'What should change in the prompt?', []))?.trim() ?? ''
  const box = await $.prompt.read()
  const from = await read($, run)
  if (text !== '' && from.kind === 'ready') {
    start($, { draft: from.record.draft, isFast: false, revise: { from, text } }, box.text)
  }
}

export async function cancel($: EngineInterface): Promise<void> {
  const me = await cancelActive()
  const earlier = me?.task.revise?.from ?? null
  const isDraftBack = me !== null && earlier === null && (await refill($, me))
  await transition(
    $,
    cur => (cur.kind === 'running' && (me === null || cur.runId === me.id) ? cur : null),
    () => earlier ?? { ...IDLE, isDraftBack },
  )
  if (me !== null) {
    await offerDraft($, me.recallTicket, me.task.draft)
  }
}

export async function openNotes($: EngineInterface): Promise<void> {
  try {
    await $.ui.open({ id: NOTES_PANE, title: 'Enhance notes' })
  } catch (error) {
    $.ui.toast(reasonOf(error))
  }
}

async function openRuns($: EngineInterface): Promise<void> {
  try {
    const runs = await recentRuns($)
    await update($, recent, () => runs)
    await $.ui.open({ id: RUNS_PANE, title: 'Enhance runs' })
  } catch (error) {
    $.ui.toast(reasonOf(error))
  }
}

async function leaveBox($: EngineInterface): Promise<void> {
  await update($, run, cur => (cur.kind === 'ready' ? { ...cur, isFilled: false } : cur))
}

export async function putBack($: EngineInterface, draft: string): Promise<void> {
  if (!(await $.prompt.fill({ text: draft })).isFilled) {
    $.ui.toast('The prompt box is not available right now')
    return
  }
  await leaveBox($)
}

type Submit = { text: string; command: PromptSubmitCommand | undefined; isComposer: boolean }

async function closeNotes($: EngineInterface): Promise<void> {
  try {
    await $.ui.close({ id: NOTES_PANE })
  } catch (error) {
    $.ui.toast(reasonOf(error))
  }
}

async function clear(
  $: EngineInterface,
  delivery: (record: RunRecord<Enhanced>) => Delivery,
  idleAfter: (from: Ready | Failed) => Run = () => IDLE,
): Promise<void> {
  const from = await transition($, cur => (cur.kind === 'ready' || cur.kind === 'failed' ? cur : null), idleAfter)
  if (from === null) {
    return
  }
  if (from.kind === 'ready') {
    await leaveReady($, from, delivery(from.record))
  }
  await closeNotes($)
}

export function dismiss($: EngineInterface): Promise<void> {
  return clear($, () => DROPPED, from => (from.kind === 'ready' ? { ...IDLE, dismissed: from.record } : IDLE))
}

function opensWithCommand(prompt: string, command: PromptSubmitCommand): boolean {
  return prompt.trimStart().split(/\s/, 1)[0] === `/${command.name}`
}

function isSendOf(ready: Ready, submit: Submit): boolean {
  if (opensWithPrompt(ready.record, submit.text) || isDraftOf(ready.record, submit.text)) {
    return true
  }
  if (submit.command !== undefined) {
    return opensWithCommand(ready.record.outcome.prompt, submit.command)
  }

  return submit.isComposer && ready.isFilled
}

function takenBy(cur: Run, submit: Submit): Run | null {
  switch (cur.kind) {
    case 'ready':
      return isSendOf(cur, submit) ? cur : null
    case 'failed':
      return submit.command === undefined ? cur : null
    case 'idle':
      return cur.dismissed === null ? null : cur
    case 'running':
      return null
  }
}

async function noteSubmit($: EngineInterface, submit: Submit): Promise<void> {
  const earlier = active?.task.revise?.from
  if (submit.isComposer && earlier !== undefined && isSendOf(earlier, submit)) {
    await cancel($)
  }
  const from = await transition($, cur => takenBy(cur, submit), () => IDLE)
  if (from?.kind === 'idle' && from.dismissed !== null && opensWithPrompt(from.dismissed, submit.text)) {
    keepRecord($, { ...from.dismissed, ...deliveryOf(from.dismissed, submit.text) })
  }
  if (from?.kind === 'ready') {
    await leaveReady($, from, deliveryOf(from.record, submit.text))
  }
  if (from?.kind === 'ready' || from?.kind === 'failed') {
    await closeNotes($)
  }
}

async function seatRow($: EngineInterface, isBandFull: boolean): Promise<void> {
  if (isBandFull === (transcriptRow !== null) || (isBandFull && placeRefusal !== null)) {
    return
  }
  if (!isBandFull) {
    transcriptRow = null
    $.ui.invalidate('ui.render')
    return
  }
  const id = `${TRANSCRIPT_ROW}-${crypto.randomUUID()}`
  transcriptRow = id
  const placed = await $.ui.place({ id })
  if (!placed.isPlaced) {
    transcriptRow = null
    placeRefusal = placed.reason
    $.ui.toast(`The enhance buttons have no room above the prompt, and the conversation took no row for them: ${placed.reason}`)
  }
}

export const register: Register = (on, options) => {
  writer = writerOf(options)
  trackEffort(on)
  trackCachedModel(on)

  on('session.start', async ($, e, next) => {
    await cleanUpLeftover($)
    await pruneRecords($).catch((error: unknown) => $.ui.toast(reasonOf(error)))
    await $.command.register({
      name: 'enhance',
      description: 'Enhance a draft with /enhance-prompt and put the result in the prompt box',
      argumentHint: '<draft>',
      immediate: true,
    })
    await $.command.register({
      name: 'enhance-fast',
      description: 'Enhance a follow-up draft in seconds with a fork of this conversation, without lookups',
      argumentHint: '<draft>',
      immediate: true,
    })
    await $.command.register({ name: 'enhance-runs', description: 'List the recent /enhance runs in a pane', immediate: true })

    return next(e)
  })

  on('command.run', { command: 'enhance-runs' }, async $ => {
    await openRuns($)

    return {}
  })

  for (const command of ['enhance', 'enhance-fast'] as const) {
    on('command.run', { command }, async ($, e) => {
      const draft = e.args.trim()
      if (draft === '') {
        $.ui.toast(`Type the draft after /${command}`)
        return {}
      }

      enhance($, draft, '', command === 'enhance-fast')

      return {}
    })
  }

  on('prompt.edit', async ($, e, next) => {
    await markTouched($)

    return next(e)
  })

  on('prompt.change', async ($, e, next) => {
    if (e.origin.kind === 'history') {
      await recallDraft($, e.text)
    } else {
      forgetRecallIfShown(e.text)
    }
    const isOtherPlugin = e.origin.kind === 'plugin' && e.origin.name !== 'enhance'
    if (isOtherPlugin || e.origin.kind === 'history' || e.origin.kind === 'undo' || e.origin.kind === 'app' || e.origin.kind === 'engine') {
      await markTouched($)
      await leaveBox($)
    }

    return next(e)
  })

  on('session.end', async ($, e, next) => {
    const me = await cancelActive()
    await Promise.race([wrapUp($, me), $.clock.sleep(SESSION_END_WAIT_MS)])
    forgetRecall()

    return next(e)
  })

  on('prompt.submit', async ($, e, next) => {
    const entered = await next(e)
    if (e.origin.kind === 'composer' || e.origin.kind === 'bridge') {
      if (!('drop' in entered)) {
        forgetRecall()
        await noteSubmit($, { text: entered.text, command: e.command, isComposer: e.origin.kind === 'composer' })
      }
      await markTouched($)
    }

    return entered
  })

  on('ui.render', { component: 'Pane', requestId: NOTES_PANE }, async ($, e) => {
    const ui = $.ui.resolve(e)
    const current = await read($, run)
    if (current.kind === 'ready') {
      return readyPane(ui, $, current)
    }
    if (current.kind === 'failed') {
      return failedPane(ui, $, current)
    }

    if (current.kind === 'running') {
      return runningPane(ui, $, current)
    }

    return (
      <ui.Text dimColor wrap="wrap">
        Notes show here after an enhancement.
      </ui.Text>
    )
  })

  on('ui.render', { component: 'Pane', requestId: RUNS_PANE }, async ($, e) =>
    runsPane($.ui.resolve(e), $, await read($, lastDraft), await read($, recent), await $.clock.now()),
  )

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    if (e.props.hasSurvey) {
      return next(e)
    }

    const ui = $.ui.resolve(e)
    const current = await read($, run)
    const isSeated = current.kind !== 'idle' && !e.props.isCollapsed && e.props.scroll.bodyRows < 1
    await seatRow($, isSeated)
    if (isSeated && transcriptRow !== null) {
      return next(e)
    }

    return current.kind === 'idle' ? idleRow(ui, $, current.isDraftBack) : rowOf(ui, $, current, 'band')
  })

  on('ui.render', { component: 'Placed' }, async ($, e, next) => {
    if (e.props.plugin !== PLUGIN || e.props.id !== transcriptRow) {
      return next(e)
    }
    const current = await read($, run)

    return current.kind === 'idle' ? next(e) : rowOf($.ui.resolve(e), $, current, 'row')
  })
}
