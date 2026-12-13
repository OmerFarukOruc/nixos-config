# Removing a ghcr.io image that check 6 kept

A `ghcr.io` image that remove.py keeps with `check 6` and `403` in its Result cell may need a registry login; a 403 also comes from a deleted or unreadable package, which a login does not fix.

1. The table shows only a group's first kept entry, so for each `ghcr.io` entry of `group:docker-untagged` and `group:docker-images` that Omer approved, run `remove.py --dry-run REF` and read its Result cell.
2. Log in yourself when `gh auth status` shows the `read:packages` scope and `~/.docker/config.json` has no `ghcr.io` key under `auths` or `credHelpers`: `gh auth token | docker login ghcr.io -u "$(gh api user --jq .login)" --password-stdin`. When the scope is missing or a `ghcr.io` key already exists, the login needs Omer.
3. Run the survey again, because the entries' references come from the latest survey, then `remove.py REF...` on only the approved entries that check 6 kept.
4. Run `docker logout ghcr.io` even when a step failed, because without a credential helper the token stays in `~/.docker/config.json`.

An entry that stays kept after the login is reported as kept, and an entry the new survey adds to the group goes to Omer as a new proposal. Podman rows have no login step, because their registry check is anonymous: a private image stays kept, and `podman rmi` by hand removes it.
