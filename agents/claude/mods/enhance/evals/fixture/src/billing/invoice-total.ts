import { vatOf } from './tax'

export type InvoiceLine = { description: string; quantity: number; unitCents: number; discountPercent?: number }

export function invoiceTotal(lines: readonly InvoiceLine[]): { netCents: number; vatCents: number; grossCents: number } {
  let netCents = 0
  for (const line of lines) {
    const full = line.quantity * line.unitCents
    const discount = Math.round((full * (line.discountPercent ?? 0)) / 100)
    netCents += full - discount
  }
  const vatCents = vatOf(netCents)

  return { netCents, vatCents, grossCents: netCents + vatCents }
}
