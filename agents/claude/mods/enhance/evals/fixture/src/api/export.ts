import { Router } from 'express'

import { exportTickets } from '../tickets/export'

export const exportRouter = Router()

exportRouter.get('/api/export', async (req, res) => {
  res.type('text/csv').send(await exportTickets(String(req.query.account)))
})
