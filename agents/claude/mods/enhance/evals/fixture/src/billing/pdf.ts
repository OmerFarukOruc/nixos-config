import PDFDocument from 'pdfkit'

import { invoiceTotal } from './invoice-total'
import type { InvoiceLine } from './invoice-total'

export function invoicePdf(lines: readonly InvoiceLine[]): PDFKit.PDFDocument {
  const doc = new PDFDocument()
  const total = invoiceTotal(lines)
  for (const line of lines) {
    doc.text(`${line.quantity} x ${line.description}`)
  }
  doc.text(`Total: ${(total.netCents / 100).toFixed(2)} EUR`)
  doc.end()

  return doc
}
