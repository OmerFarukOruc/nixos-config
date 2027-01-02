const REFRESH_AFTER_MS = 15 * 60 * 1000

export type Session = { token: string; issuedAt: number }

export function needsRefresh(session: Session, now = Date.now()): boolean {
  return now - session.issuedAt > REFRESH_AFTER_MS
}

export async function refresh(session: Session): Promise<Session> {
  await new Promise(resolve => setTimeout(resolve, Math.random() * 40))

  return { token: `${session.token}.r`, issuedAt: Date.now() }
}
