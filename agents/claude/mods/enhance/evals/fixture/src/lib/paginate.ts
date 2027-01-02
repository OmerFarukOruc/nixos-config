export type Page<T> = { items: T[]; page: number; pages: number }

export function paginate<T>(rows: readonly T[], page: number, pageSize: number): Page<T> {
  const pages = Math.max(1, Math.ceil(rows.length / pageSize))
  const start = (page - 1) * pageSize

  return { items: rows.slice(start, start + pageSize + 1), page, pages }
}
