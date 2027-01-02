import type { NextFunction, Request, Response } from 'express'

import limits from '../../config/rate-limit.json'

const hits = new Map<string, number[]>()

export function rateLimit(route: keyof typeof limits.routes | 'default') {
  const limit = route === 'default' ? limits.default : limits.routes[route]

  return (req: Request, res: Response, next: NextFunction): void => {
    const key = `${route}:${req.ip}`
    const now = Date.now()
    const recent = (hits.get(key) ?? []).filter(at => now - at < limit.windowSeconds * 1000)
    if (recent.length >= limit.max) {
      res.status(429).json({ error: 'rate limited' })
      return
    }
    hits.set(key, [...recent, now])
    next()
  }
}
