import express from 'express'

import { exportRouter } from './api/export'
import { rateLimit } from './api/rate-limit'
import { ticketRouter } from './tickets/router'

const app = express()
app.use('/api/tickets', rateLimit('default'), ticketRouter)
app.use(exportRouter)
app.listen(3000)
