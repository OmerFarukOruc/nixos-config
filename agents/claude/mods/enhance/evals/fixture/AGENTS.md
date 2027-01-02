# harbor-desk

A help desk web app: customers open tickets, agents answer them, and the billing module invoices each account monthly.

- Checks: `npm test` (Jest), `npm run lint`, `npm run typecheck`. Run the three before you call a change done.
- One test file: `npm test -- tests/lib/paginate.test.ts`.
- Deploys go through `scripts/deploy.sh staging` and `scripts/deploy.sh production` ([docs/deploy.md](docs/deploy.md)). A production deploy needs Mira's go.
- Money is an integer number of cents. Never use floats for an amount.
