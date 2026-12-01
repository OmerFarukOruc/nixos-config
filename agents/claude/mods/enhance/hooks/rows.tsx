import type { Elements, EngineInterface, RenderSurface } from 'claude-code'

import type { Run, RunSummary } from '../types'
import { factsOf, markOf } from './facts'
import { bulletOf, shownNotes, withBoldLabels } from './notes'
import { DROPPED } from './records'
import { cancel, clear, copyPrompt, enhanceBox, openNotes, putBack, restoreDraft, retry, revise, send, usePrompt } from './register'

export type Running = Extract<Run, { kind: 'running' }>
export type Ready = Extract<Run, { kind: 'ready' }>
export type Failed = Extract<Run, { kind: 'failed' }>
export type Ui = Pick<Elements[RenderSurface], 'Box' | 'Button' | 'Markdown' | 'Text'>
type Site = 'band' | 'pane' | 'row'
const BIND_ACTION = 'app:cycleDiffBase'

function runningRow({ Box, Button, Text }: Ui, $: EngineInterface, running: Running, site: Site) {
  return (
    <Box columnGap={1}>
      <Text>Enhancing the draft… {running.seconds} s</Text>
      {running.progress !== null && (
        <Box flexShrink={1}>
          <Text dimColor wrap="truncate-end">
            {running.progress}
          </Text>
        </Box>
      )}
      <Button key={`${site}-cancel`} label="Cancel" onPress={() => cancel($)} />
    </Box>
  )
}

function dismissButton({ Button }: Ui, $: EngineInterface, site: Site) {
  return <Button key={`${site}-dismiss`} label="Dismiss" role="dismiss" onPress={() => clear($, () => DROPPED)} />
}

function retryButton({ Button }: Ui, $: EngineInterface, site: Site) {
  return <Button key={`${site}-retry`} label="Retry" variant="primary" onPress={() => retry($)} />
}

function statusOf(ready: Ready): string {
  if (ready.record.outcome.prompt.trim() === ready.record.draft.trim()) {
    return 'Draft already clear, nothing changed'
  }

  return ready.isFilled ? 'Enhanced prompt is in the box' : 'Enhanced prompt is ready'
}

function readyActions({ Button, Text }: Ui, $: EngineInterface, ready: Ready, site: Site) {
  return [
    <Text color="success">✓</Text>,
    <Text>{statusOf(ready)}</Text>,
    !ready.isFilled && <Button key={`${site}-use`} label="Use prompt" variant="primary" onPress={() => usePrompt($)} />,
    <Button
      key={`${site}-copy`}
      label="Copy prompt"
      variant={ready.isFilled ? 'primary' : 'secondary'}
      onPress={press => copyPrompt($, ready.record.outcome.prompt, press.surface)}
    />,
    ready.isFilled && <Button key={`${site}-restore`} label="Restore draft" onPress={() => restoreDraft($)} />,
    <Button key={`${site}-send`} label="Send" onPress={() => send($)} />,
    <Button key={`${site}-revise`} label="Revise" onPress={() => revise($)} />,
  ]
}

function readyRow(ui: Ui, $: EngineInterface, ready: Ready, site: Site) {
  const { Box, Button, Text } = ui
  const { notes } = ready.record.outcome
  const lines = [
    ['Goal', bulletOf(notes, 'Understood goal')],
    ['Effort', bulletOf(notes, 'Effort')],
  ] as const

  return (
    <Box flexDirection="column">
      <Box flexWrap="wrap" columnGap={1}>
        {readyActions(ui, $, ready, site)}
        <Button key={`${site}-notes`} label="Notes" onPress={() => openNotes($)} />
        {dismissButton(ui, $, site)}
      </Box>
      {lines.map(
        ([label, text]) =>
          text !== null && (
            <Text dimColor wrap="truncate-end">
              {label}: {text}
            </Text>
          ),
      )}
    </Box>
  )
}

function failedRow(ui: Ui, $: EngineInterface, failed: Failed, site: Site) {
  const { Box, Button, Text } = ui

  return (
    <Box columnGap={1}>
      <Box flexShrink={1}>
        <Text color="error" wrap="truncate-end">
          ✗ Enhance failed: {failed.reason.replace(/\s+/g, ' ')}
          {failed.isDraftBack && '. The draft is back in the box'}
        </Text>
      </Box>
      <Box flexShrink={0} columnGap={1}>
        {retryButton(ui, $, site)}
        <Button key={`${site}-details`} label="Details" onPress={() => openNotes($)} />
        {dismissButton(ui, $, site)}
      </Box>
    </Box>
  )
}

export function idleRow({ Box, Button, Text }: Ui, $: EngineInterface, isDraftBack: boolean) {
  return (
    <Box>
      <Box display="none">
        <Button key="enhance" label="Enhance" action={BIND_ACTION} onPress={() => enhanceBox($)} />
      </Box>
      {isDraftBack && <Text dimColor>Cancelled. The draft is back in the box</Text>}
    </Box>
  )
}

export function rowOf(ui: Ui, $: EngineInterface, current: Exclude<Run, { kind: 'idle' }>, site: Site) {
  if (current.kind === 'running') {
    return runningRow(ui, $, current, site)
  }

  return current.kind === 'ready' ? readyRow(ui, $, current, site) : failedRow(ui, $, current, site)
}

function firstLine(text: string): string {
  return text.trim().split('\n', 1)[0] ?? ''
}

function lastDraftCard({ Box, Button, Text }: Ui, $: EngineInterface, draft: string) {
  return (
    <Box flexDirection="column" borderStyle="round" borderColor="suggestion" paddingX={1}>
      <Text weight="bold" color="suggestion">
        Last draft of this session
      </Text>
      <Text wrap="truncate-end">{firstLine(draft)}</Text>
      <Box>
        <Button key="put-back" label="Put draft in box" variant="primary" onPress={() => putBack($, draft)} />
      </Box>
    </Box>
  )
}

function runRow({ Box, Button, Text }: Ui, $: EngineInterface, past: RunSummary, at: number, now: number) {
  const mark = markOf(past.outcome)

  return (
    <Box key={`run-${at}`} flexDirection="column">
      <Box columnGap={1}>
        <Box flexShrink={0}>
          <Text weight="bold" color={mark.color} wrap="truncate-end">
            {mark.glyph} {past.outcome}
          </Text>
        </Box>
        <Box flexGrow={1} flexShrink={1}>
          <Text dimColor wrap="truncate-end">
            {factsOf(past, now)}
          </Text>
        </Box>
        {past.prompt !== null && (
          <Button key={`copy-${at}`} label="Copy prompt" onPress={press => copyPrompt($, past.prompt ?? '', press.surface)} />
        )}
      </Box>
      <Box paddingLeft={2}>
        <Text wrap="truncate-end" dimColor={past.prompt === null}>
          {firstLine(past.draft)}
        </Text>
      </Box>
    </Box>
  )
}

export function runsPane(ui: Ui, $: EngineInterface, draft: string | null, runs: readonly RunSummary[], now: number) {
  const { Box, Text } = ui

  return (
    <Box flexDirection="column" rowGap={1}>
      {draft !== null && lastDraftCard(ui, $, draft)}
      <Box columnGap={1}>
        <Text weight="bold">Recent runs</Text>
        {runs.length > 0 && <Text dimColor>newest first</Text>}
      </Box>
      {runs.length === 0 && <Text dimColor>No enhance run has left a record yet.</Text>}
      {runs.map((past, at) => runRow(ui, $, past, at, now))}
    </Box>
  )
}

export function readyPane(ui: Ui, $: EngineInterface, ready: Ready) {
  const { Box, Markdown, Text } = ui
  const { prompt } = ready.record.outcome
  const notes = shownNotes(ready.record)

  return (
    <Box flexDirection="column" rowGap={1}>
      <Box flexWrap="wrap" columnGap={1}>
        {readyActions(ui, $, ready, 'pane')}
        {dismissButton(ui, $, 'pane')}
      </Box>
      <Box flexDirection="column">
        <Text weight="bold">Notes</Text>
        <Markdown text={withBoldLabels(notes)} />
      </Box>
      <Box flexDirection="column" borderStyle="round" borderColor="suggestion" paddingX={1}>
        <Text weight="bold" color="suggestion">
          Enhanced prompt
        </Text>
        <Text wrap="wrap">{prompt}</Text>
      </Box>
    </Box>
  )
}

export function failedPane(ui: Ui, $: EngineInterface, failed: Failed) {
  const { Box, Text } = ui

  return (
    <Box flexDirection="column" rowGap={1}>
      <Box flexDirection="column">
        <Text weight="bold" color="error">
          Enhance failed
        </Text>
        <Text wrap="wrap">{failed.reason}</Text>
      </Box>
      <Box columnGap={1}>
        {retryButton(ui, $, 'pane')}
        {dismissButton(ui, $, 'pane')}
      </Box>
      {failed.notes !== '' && (
        <Box flexDirection="column">
          <Text weight="bold">Details</Text>
          <Text wrap="wrap">{failed.notes}</Text>
        </Box>
      )}
    </Box>
  )
}

export function runningPane(ui: Ui, $: EngineInterface, running: Running) {
  const { Box, Text } = ui

  return (
    <Box flexDirection="column" rowGap={1}>
      {runningRow(ui, $, running, 'pane')}
      <Text dimColor wrap="wrap">
        The notes show here when it ends.
      </Text>
    </Box>
  )
}
