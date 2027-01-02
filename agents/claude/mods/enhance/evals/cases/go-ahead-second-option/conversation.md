## User

is the rate limiter actually on for the export endpoint?

## Assistant

No. `config/rate-limit.json` holds the limit for `/api/export`, but `src/server.ts` mounts `exportRouter` without `rateLimit`, so nothing enforces it. Three ways to turn it on:

1. Mount it in `src/server.ts`: `app.use(rateLimit('/api/export'), exportRouter)`.
2. Put it on the route itself in `src/api/export.ts`, so the limit travels with the router wherever it is mounted.
3. Apply `rateLimit('default')` to the whole app and drop the per-route entry.

Which one do you want?
