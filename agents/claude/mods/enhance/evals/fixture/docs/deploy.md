# Deploy

`scripts/deploy.sh staging` builds the image, pushes it and restarts the staging service. It is safe to run at any time.

`scripts/deploy.sh production` does the same for production. Ask Mira first: she checks the invoice run calendar, because a restart during an invoice run sends duplicate emails.
