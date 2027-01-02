import { vatOf } from './tax'

export type CreditLine = { description: string; quantity: number; unitCents: number; discountPercent?: number }

export function creditNoteTotal(lines: readonly CreditLine[]): { netCents: number; vatCents: number; grossCents: number } {
  let netCents = 0
  for (const line of lines) {
    const full = line.quantity * line.unitCents
    const discount = Math.round((full * (line.discountPercent ?? 0)) / 100)
    netCents += full - discount
  }
  const vatCents = vatOf(netCents)

  return { netCents: -netCents, vatCents: -vatCents, grossCents: -(netCents + vatCents) }
}
