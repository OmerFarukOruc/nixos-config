## User

the export endpoint got hammered last night, 400 requests from one ip in an hour. can you add a rate limit for /api/export, 5 per hour per ip

## Assistant

I added the limit for `/api/export` to `config/rate-limit.json` (5 requests per 3600 seconds) and `rateLimit()` in `src/api/rate-limit.ts` reads it by route. `npm run typecheck` passes. I have not run the server.

## User

ok thanks. separate thing, bump the version to 0.14.2

## Assistant

Done: `package.json` now says 0.14.2.
