export const VAT_RATE = 0.2

export function vatOf(netCents: number): number {
  return Math.round(netCents * VAT_RATE)
}
