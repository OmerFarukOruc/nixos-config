import { Router } from 'express'

import { paginate } from '../lib/paginate'

const TICKETS = Array.from({ length: 95 }, (_, id) => ({ id: id + 1, subject: `Ticket ${id + 1}` }))

export const ticketRouter = Router()

ticketRouter.get('/', (req, res) => {
  res.json(paginate(TICKETS, Number(req.query.page ?? 1), 20))
})
