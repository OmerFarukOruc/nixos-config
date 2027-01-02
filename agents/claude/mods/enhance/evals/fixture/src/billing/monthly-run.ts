import { invoiceTotal } from './invoice-total'
import type { InvoiceLine } from './invoice-total'
import { vatOf } from './tax'

export function monthlyInvoice(account: string, lines: readonly InvoiceLine[]): { account: string; payableCents: number } {
  const total = invoiceTotal(lines)

  return { account, payableCents: total.grossCents + vatOf(total.netCents) }
}
