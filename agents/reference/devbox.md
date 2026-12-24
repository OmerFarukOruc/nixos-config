# devbox for Omer's own user

devbox is Omer's main dev machine. He and his agents work there as `omer`, reached with `ssh omer@devbox` (Tailscale SSH) from nixos-desktop or nixos-rog. Root work logs in as `ssh root@devbox`; this host has no `admin`. `omer` is not in the `docker` group, and its `sudo` asks for a password (Sudo, below).

## Where each tool comes from

Add a tool or setting to the layer that owns it, never by hand on the host.

| Layer | Holds | Kept current by |
|---|---|---|
| nixos-config (`machines/devbox/`, `home-manager/`, `agents/`) | The system, `omer`'s shell, editors, agent CLIs, their config and skills, and user units | the deploy timer, and the update workflow that moves inputs and apps |
| Each app's own file | Settings an app writes itself: `~/.grok/config.toml` above nixos-config's Grok defaults, Amp's, OpenCode's and OpenChamber's settings | the app; nothing copies them, so a reinstall starts them from nixos-config's defaults or the app's |
| Infisical `personal-secrets` `/harness/shell` | Omer's API keys; no shell exports them, so a command that needs one runs under `infisical run` with the Infisical Agent's token (Accounts and logins) | Omer, in Infisical |

## Shell and disk

- A project brings its own runtimes (Node, Bun, Go and the rest) through its devenv or mise config. Two global ones are on PATH for the agents' own tools: Node from nixos-config `home-manager/modules/agent-skills/default.nix` and Python 3 from `pkgs/agent-python.nix`, so a project that needs another version still pins its own.
- `omer`'s PATH has no `/usr/sbin`, so call `/usr/sbin/<tool>` (`swapon`, `sysctl`) or read `/proc` (`/proc/swaps`).
- `docker` as `omer` talks to `omer`'s rootless Docker (`docker.service`); the box runs no system Docker daemon. Rootless Podman still holds cliproxy and containers made before rootless Docker existed (`podman ps -a`); nixos-config `nixosModules/rootless-containers.nix` points the docker CLI at Docker's socket through `DOCKER_HOST`.
- `/tmp` deletes files nobody touched for 7 days (`systemd-tmpfiles`, `q /tmp ... 7d`). Under `/tmp/agents` only the modification time counts (`mM:7d`): a file goes 7 days after its last write, however often it is read, and a file copied with an old modification time (`cp -p`, `tar -x`) can go the next night. Put build output and anything that must last under `~/`, and worktrees under `~/Desktop/workspace/worktrees/` (the worktrees skill).
- On devbox as `omer`, use the repository's build and test entry points. For a standalone full suite or build, run `heavy <command>`. It gives the job and its workers a separate scope at normal priority with 32 GiB of RAM and 8 GiB of swap. Independent jobs can overlap. They share the host with the factory, so check available memory before combining large jobs. The factory account has its own limits.
- The locale is `en_US.UTF-8`, whose `sort` orders case ties differently from `LC_ALL=C sort -f`. Merge into a list kept with `LC_ALL=C sort -f` using that same command.

## Services under `omer`

nixos-config `machines/devbox/home.nix` installs these user units.
- `infisical-agent.service` runs the Infisical Agent as the `omer-machines` identity. It keeps an access token in `$XDG_RUNTIME_DIR/infisical-agent/token` and writes two Infisical folders as env files next to it: `/harness/openrouter-guardrail` as `openrouter-guardrail.env`, which `openrouter-free-guardrail.service` reads, and `/harness/openchamber` as `openchamber.env`, which `openchamber.service` reads (nixos-config `docs/devbox.md`, Agent runtime).

- `grok-worker.service` is the Grok Build Cloud Agent worker `devbox` for `~/Desktop/workspace`; pick it at cursor.com/agents. A Linear issue delegated to Cursor with `[repo=<owner>/<repo>] [worker=devbox]` reaches it, but Cursor refuses the run with "`worker=devbox` is registered on your machine but for a different repository", because the worker's first `--worker-dir` is not a checkout of that repository (`grok worker --help`). `amp-runner.service` is the Amp runner `devbox` for `~/Desktop/workspace` and every Git checkout up to two levels under it, and a new clone shows up in Amp's picker at once. Start a runner thread in a served checkout, by picking the repository or passing `--runner-dir <checkout path>` to `amp --executor runner:devbox`, because a thread started in `~/Desktop/workspace` itself has no Changes tab. `amp-orb-provider.service` is Omer's personal Amp orb provider `devbox`, the default orb for his new threads; each orb is a rootless Docker container `amp-<thread id>` (nixos-config `docs/devbox.md`, Agent runtime).
- `openchamber.service` listens on 127.0.0.1:3000 and starts OpenCode itself on a random loopback port, so its Restart OpenCode button works. `/etc/openchamber/policy.json` pins that OpenCode to omer's profile `opencode`, so OpenChamber reports an OpenCode update as unsupported; Nix moves both. Each record in Infisical `/harness/openchamber`, such as `EXPLABS_API_KEY`, is an environment variable of that OpenCode, where a provider in `~/.config/opencode/opencode.json` names it in its `env` list. `openchamber-refresh.timer` restarts the unit into its installed version, and into a new or changed record of that folder, once no OpenCode session runs and no OpenChamber terminal is open (nixos-config `docs/devbox.md`). Keep OpenChamber's "Use shared OpenCode service" setting off: with it on, OpenCode runs outside the unit and the refresh unit fails. Omer opens it at `https://openchamber.risoluto.dev` from the tailnet.
- `vibe-proxy.service` listens on 127.0.0.1:8788 and sends each request on to `api.mistral.ai` in the shape of Mistral's Vibe CLI. OpenCode's provider `vibe-proxy` in `~/.config/opencode/opencode.json` points at it and sends the key itself, from the `/harness/openchamber` record `MISTRAL_VIBE_API_KEY`. Run none of the proxy's own commands, such as `install`, `login`, `provider`, `update` or `purge`, because they write a unit, a key file or agent settings outside Nix (nixos-config `docs/devbox.md`, Agent runtime, `vibe-proxy.service`).
- `cliproxy.service` runs CLIProxyAPI on rootless Podman, API on 127.0.0.1:8317, shared on the tailnet as `https://cliproxy.risoluto.dev`; details in nixos-config `docs/devbox.md` (CLIProxyAPI).
- `threadsift.service` runs Omer's own Threadsift Instance on rootless Podman at `https://my.threadsift.app` through a Cloudflare tunnel, behind a Cloudflare Access login, while agents send their agent token to `https://my-api.threadsift.app`, which has no Access login (nixos-config `docs/devbox.md`, Threadsift, Addresses), with the app on 127.0.0.1:8088; `threadsift-update.timer` pulls `ghcr.io/kyanitehq/threadsift:main` every 5 minutes and returns to the previous image when the new one does not answer. These units and containers belong to the user `threadsift` (uid 1100, nixos-config `machines/devbox/threadsift.nix`), not to `omer`, and its state is in `/home/threadsift/.local/state/threadsift`, which `omer` cannot read. Reach them in a shell of that user, which needs no password: `sudo -u threadsift env -C / HOME=/home/threadsift XDG_RUNTIME_DIR=/run/user/1100 bash`. A firewall chain rejects that user's connections to loopback (except ports 8088 and 8089 and the resolver), to the tailnet and to private ranges. Details in nixos-config `docs/devbox.md` (Threadsift). The Threadsift main checkout on devbox, `/home/omer/Desktop/workspace/threadsift`, holds the gitignored `docs/private/`; its `instances.md` names each Instance and how to read the build it runs.
- `herdr-core.service` starts the default Core session, where Omer's Claude agents live, and `claude-tools-limit-switch.timer` checks them every minute, starting lost agents again and moving named ones off an account at a usage limit (nixos-config `pkgs/claude-tools/README.md`, Limit switch). Each Core terminal gets 32 GiB of RAM, 8 GiB of swap and 4096 tasks; run a separate build or suite under `heavy`. To start, stop, read or watch a named agent, read `~/.claude/reference/headless-clis/core.md` first. Before leaving agents running while Omer is away, read `unattended-agents.md` next to this file. To start an agent again after it exited, read its terminal (`hc read NAME`) and transcript, then run `claude-tools limit-switch resume NAME`, which restores its account and flags; a hand-written start loses the account or the flag.
- `rex-login-server.service` (a root unit) serves Rex, a terminal multiplexer, at `http://rex.risoluto.dev:7297` on the box's tailnet addresses, and admits Omer's Tailscale login and nixos-desktop (`tag:desktop-relay`) as omer; `rex` on nixos-desktop and nixos-rog reaches it through `REX_SERVER`; details in nixos-config `docs/devbox.md` (Rex).
- `ovis.service` (`https://herdr.risoluto.dev`) serves Ovis, the web UI of the default Core session, on the tailnet. Files pasted there land in `~/.local/state/herdr-web-ui/paste`, not in the terminal's repository.
- `adb-server.service` runs the one adb server every session shares and keeps Omer's OnePlus 5T connected over Tailscale as `oneplus-5t:5555`, which `ANDROID_SERIAL` names in every new shell; a session older than the variable passes `-s oneplus-5t:5555`. Check it with `adb devices -l`, which lists the phone as `device` when it works. When the phone is not listed, `journalctl --user -u adb-server -n 20` shows its last state: `missing` while `tailscale status | grep oneplus-5t` says offline means Omer must open the Tailscale app on the phone, and `unauthorized` means he must tap Allow on the phone. Never run `adb kill-server` or a server of your own; `systemctl --user restart adb-server` restarts the shared one (nixos-config `docs/devbox.md`, Android phone).
- `docker.service` is the rootless Docker daemon. nixos-config `nixosModules/rootless-containers.nix` keeps published host ports below the ephemeral range.

## Show Omer a file

Omer sits at nixos-desktop or nixos-rog, where a path on the box and a `localhost` link open nothing. When he should look at something on the box, run `show` and give him the https link it prints, on a line of its own:

- `show PATH` for a file or a folder, such as an HTML page, an image, a folder of screenshots, a video, or a PDF. A Markdown file also opens rendered in a Core tab (`mdv`).
- `show PORT` for a server on the box, such as a dev server on `localhost:5173`. Give him the printed link in place of the `localhost` one.

`show` prints the link only after it answered, and otherwise exits 1 with the status and the first line of the answer, which names the fix: a Vite dev server answers 403 until it runs with `__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS` set to the host in the link. The link opens from both PCs for 12 hours; `show --list` prints the live links and `show --stop` ends them. Every tailnet device that reaches the box opens a link without a login, so a file that holds a secret or a customer record stays out of `show`. A path in the reply says where a file lives; the link is what Omer opens. The other ways he reads the box's files (VS Code, Dolphin) are in the [agent-tools README](../../pkgs/agent-tools/README.md#read-remote-files).

## Sudo

`sudo` as `omer` asks for a password, so `sudo -n` fails. The password is the Infisical record `DEVBOX_OMER_SUDO_PASSWORD` in project `statuslantern` (id in `$INFISICAL_STATUSLANTERN_PROJECT`), environment `prod`, path `/infra`. The box's CLI cannot read it: it has no login, and the `omer-machines` token lists the `/infra` folder but none of its records (checked 25-11-2026). On the box, read it through devbox's box browser instead: `box-browser open https://eu.infisical.com/`, "Continue with Google", the organization `personal`, then a `box-browser eval --stdin` script that POSTs `/api/v1/auth/token` with `credentials: "include"` and GETs `/api/v3/secrets/raw/DEVBOX_OMER_SUDO_PASSWORD` with `workspaceId`, `environment=prod` and `secretPath=/infra` under that token, returning the value into `(umask 077; ... | tail -1 | jq -j . > <0700 dir>/pw)`, never to the output. Then point `SUDO_ASKPASS` at a 0700 script that runs `cat <0700 dir>/pw`, and put first on `PATH` a 0700 `sudo` script that runs `exec /run/wrappers/bin/sudo -A "$@"`, because a `sudo` without a terminal, such as the ones `./deploy.sh devbox test` runs, uses the helper only with `-A`; with `SUDO_ASKPASS` alone the deploy stopped with `a terminal is required to read the password` (25-11-2026). Delete the folder and run `sudo -k` when the root work ends. On nixos-desktop or nixos-rog, where the CLI has Omer's login, pipe it to `sudo -S` on the box so the value stays on stdin. From those hosts, for one-off root work:

```bash
infisical secrets get DEVBOX_OMER_SUDO_PASSWORD --plain --silent \
  --projectId "$INFISICAL_STATUSLANTERN_PROJECT" --domain https://eu.infisical.com --env prod --path /infra |
  ssh omer@devbox "sudo -S -p '' <command>"
```

- The pipe takes the command's stdin. For a command that reads stdin, or for several commands, run `sudo -S -p '' sh -c '<commands>'` with the input in a file.
- Run a local test deploy from the nixos-config checkout as root. The hourly installer reads root's release records. A test recorded only under `omer` can be overwritten by the hourly install. Add Git and the GitHub CLI from their store paths. Passing `omer`'s full PATH also selects `heavy`, which needs a user bus that this root command lacks.

  ```bash
  (
    set -e
    deploy_path=/run/current-system/sw/bin:/run/wrappers/bin
    for tool in git gh; do
      exe=$(readlink -e "/etc/profiles/per-user/omer/bin/$tool")
      deploy_path="$deploy_path:${exe%/*}"
    done
    /run/wrappers/bin/sudo -A -H env "PATH=$deploy_path" ./deploy.sh devbox test
  )
  ```
- End the root work with `sudo -k`, because sudo caches the login for some minutes.
- Root follows the approval rules in `~/.claude/shared/core.md`. Host state that must last goes into nixos-config (`machines/devbox/`), which the box's deploy timer applies.
- As `omer`, `journalctl` for a system unit prints only `-- No entries --` and exits 0, so a count through `grep -c` reads 0. Read the system journal through the pipe above.
- The same password logs omer in to devbox's desktop over RDP. Before you ask Omer to open the `devbox` profile in Remmina on a workstation, store the password in that profile's keyring entry from that workstation, so Remmina logs in without asking. `tr -d '\n'` drops the newline that `--plain` adds, which devbox would refuse as part of the password:

  ```bash
  infisical secrets get DEVBOX_OMER_SUDO_PASSWORD --plain --silent \
    --projectId "$INFISICAL_STATUSLANTERN_PROJECT" --domain https://eu.infisical.com --env prod --path /infra |
    tr -d '\n' |
    secret-tool store --label='Remmina: devbox - password' xdg:schema org.remmina.Password \
      filename ~/.local/share/remmina/group_rdp_devbox_devbox.remmina key password
  ```
- To change the password, write its yescrypt hash (`mkpasswd -m yescrypt -s`, with the password on standard input) to a 0600 file under `/dev/shm`, check that the file starts with `$y$`, and run `./replace-value.sh devbox-omer-password-hash.yaml <HASH_FILE` in nixos-config's private secrets folder. Then deliver it (nixos-config `secrets-snapshot/README.md`, "Delivery") and update the Infisical record in the same change.

## Other hosts

The box carries `tag:infra-agent`, and the tailnet policy decides what it reaches.

- From devbox the tailnet policy blocks SSH to nixos-desktop and nixos-rog. DNS resolution alone does not establish access. For work that requires a PC, use a session on that PC. If none is available, ask Omer to start one.
- The six Status Lantern hosts (staging-1, prod-backend-1, prod-scraper-1, observability-1, ci-1, spare-1) take root SSH over the Status Lantern tailnet by their tailnet address and the repository's pinned host key (StatusLantern/statuslantern `docs/hosts.md`, Reach a host). Production deploys run through that repository's release; `devenv machines deploy` on a prod host by hand needs a founder's yes (`docs/hosts.md`, Deploy a host).
- A `!` command that Omer types in an agent session here runs on devbox with your own reach, so it adds nothing you could not run. Run every command yourself that this box reaches or that Sudo above covers. A step that needs Omer's machine or login, such as signing the box browser in with `box-view devbox`, names the machine first: "In a terminal on nixos-desktop, run ...".
- The SigNoz API (`signoz.statuslantern.com` on observability-1) answers this box on TCP 443, so the SigNoz MCP server works here. When it times out at session start, `/mcp` reconnects it.

## Browsers

Agents drive browsers with agent-browser; the agent-browser skill says which browser to use and how.

- The box browser runs here: Chromium on the VNC display `:20`, DevTools on `127.0.0.1:9344`, profile in `~/.local/share/box-browser/profile`, which holds cookies, so read none of its files. Agents drive it with `box-browser`, and Omer signs in from his PC with `box-view devbox`. nixos-config `docs/box-browser.md` describes it and its security model.
- The Grok Bot app runs here on demand, once for each of Omer's two accounts, `personal` and `company`; Grok Bot has no web chat, so a bot's chat, Pages and usage are read here. Drive an account with `box-browser --app <account> <agent-browser command>`: the first command starts the app, and it stops after 30 minutes without use, so `box-browser --app <account> status` printing "stopped" is its normal idle state. End a task with `box-browser --app <account> close`. Each account has one window that every session shares, so finish a task in it before another agent starts one. Omer opens a window from his PC with `box-view --app <account>`. When an app shows Sign in, follow the sign-in steps in nixos-config `docs/box-browser.md` (Grok Bot app), where the sign-in link goes to a 0600 file and never into a report.
- The box browser keeps the passwords Omer saves in it, so when a site's sign-in page opens, let Chromium fill the saved password first, as the agent-browser skill's Signed-in work section says. Infisical `personal-secrets` `/box-browser-logins` holds a recovery copy of 4 logins as `<SITE>_USERNAME` and `<SITE>_PASSWORD` (Infisical, Reddit, and Google), and of GitHub's password alone as `GITHUB_PASSWORD`. This box's `omer-machines` identity reads only `/harness/**`, so it cannot read that folder, `/personal-secrets` or `/login-code`: an agent on a PC, where the Infisical CLI has Omer's login, signs devbox's box browser in through `box-browser --on devbox eval --stdin`.
- The box browser is signed in to GitHub as `statuslantern-tailscale`, not `OmerFarukOruc`, so a GitHub App or setting made there belongs to that account; one that must belong to `OmerFarukOruc` needs an agent on his PC, whose box browser holds his own logins.
- When GitHub asks that signed-in session for sudo mode or a 2FA code ("Confirm access"), compute the code on this box and enter it yourself:
  - The setup key is `GITHUB_STATUSLANTERN_TAILSCALE_TOTP_SEED` in `personal-secrets` `/harness/box-browser`, a copy of the record in `/personal-secrets`. This box reads the copy because its identity reads `/harness/**`; read it with `infisical run` as Accounts and logins says, with `--path /harness/box-browser`.
  - Inside that command, put the code in a shell variable with `printf %s "$GITHUB_STATUSLANTERN_TAILSCALE_TOTP_SEED" | nix shell nixpkgs#oath-toolkit -c oathtool --totp -b -`. Write the script for `box-browser --session <name> eval --stdin` with the `printf` builtin, so the code stays off every command line and out of the output. The script follows the agent-browser skill (Signed-in work): it returns false unless `location.origin` is `https://github.com`, sets the field through the input's value setter, submits the form, and returns only a boolean. The code changes every 30 s, so compute and submit it in one call.
  - A new sign-in also needs the password, which Chromium fills when Omer saved it in this browser (previous bullet).
  - After a new enrolment, update both records, because nothing copies one to the other.
- No agent here reaches Omer's Brave or the PCs' box browsers. Sign devbox's box browser in yourself as the agent-browser skill's Signed-in work section says, and ask Omer only for an emailed or texted code, or to sign in with `box-view devbox` when the site wants a passkey or a captcha.
- A public page needs no signed-in browser: `agent-browser --session <name> open <url>` starts a throwaway headless Chrome.

## Accounts and logins

- `claude-tools accounts names` lists the Claude Code accounts, each with its own `CLAUDE_CONFIG_DIR` (`claude-tools accounts dir NAME`) and its own login; a credentials file is never copied between machines. Omer runs Claude as `clauded`, the zshrc alias for `claude --dangerously-skip-permissions`. Start or resume an agent for him with that flag; a script or `claude-tools agent start` passes it itself, because the alias exists only in interactive shells.
- Sessions that `claude daemon` starts show "Auto-update channel: disabled (set by env: DISABLE_UPDATES)" and the full model ID in /config. The daemon sets that variable, so neither is config drift.
- The AWS profile `statuslantern` (`us-east-1`, the Status Lantern account) needs no login. It trades the host certificate in `~/.aws/rolesanywhere/` for 1-hour AdministratorAccess credentials of the IAM role `statuslantern-agent-devbox` through IAM Roles Anywhere (Status Lantern `docs/aws.md`, Access), and the Status Lantern repository's `aws-mcp` MCP server signs with it. The certificate expires 29-10-2027; nixos-config `docs/devbox.md#aws-certificate` has the renewal steps.
- Authenticate Infisical commands with the token that `infisical-agent.service` keeps for the `omer-machines` identity: `INFISICAL_TOKEN=$(<"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/infisical-agent/token") infisical run --domain https://eu.infisical.com --projectId <project-id> --env secrets --path /harness/<folder> -- <command>`. That identity reads, creates and edits records under `/harness/**` in `personal-secrets` (it cannot delete one) and reads the statuslantern project's `dev` environment, which is empty, so every `omer` process can read and write `/harness/**`. `infisical-describe` reads that token file by itself when `INFISICAL_TOKEN` is unset, so it takes no prefix and no `--domain`; it still needs `--projectId`, and its `check` covers only the records that identity reads.
- Enes (`<enes-email>`) has his own account `enes` here, with his own Core, Ovis, OpenChamber and logins (nixos-config `docs/devbox.md`, Enes's account); leave its files and services to him. Enes is a co-admin on purpose (Omer, 18-10-2026), with root through his key in `/etc/ssh/authorized_keys.d/root` and the tailnet `group:admins` SSH rule, and an AWS `Admins` user.
- git pushes over the SSH key `~/.ssh/id_ed25519`. gh is logged in as OmerFarukOruc through GitHub CLI's device-code login, with the scopes that `gh api -i user` lists in `X-Oauth-Scopes`, among them `repo`, `workflow`, `admin:org` and `delete_repo`. The token is in `~/.config/gh/hosts.yml`, because the box's Secret Service has no default collection. An organization that enforces SAML SSO or an OAuth app policy can still refuse it. To log in again:
  1. Check that the Secret Service answers: `timeout 5 busctl --user call org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.DBus.Peer Ping` exits 0.
  2. In a tmux pane, run `gh auth login -p ssh --web --skip-ssh-key --insecure-storage -s repo,workflow,write:packages,delete:packages,admin:org,admin:public_key,admin:repo_hook,admin:org_hook,gist,notifications,user,delete_repo,write:discussion,codespace,project,admin:gpg_key,admin:ssh_signing_key,audit_log,copilot` and press Enter at "Press Enter to open https://github.com/login/device in your browser...", because gh starts polling only after it.
  3. Omer enters the code at github.com/login/device in a browser signed in as OmerFarukOruc, which the box browser is not.
  4. The login is done when `gh api user --jq .login` prints `OmerFarukOruc` and `gh auth status` names `hosts.yml`.
- Codex, the Grok Build CLI (`grok`, with its Grok and Cursor sign-ins), amp, and linctl are logged in too.
- gcloud is signed in as Omer here too (his choice, 23-12-2026), so every `omer` process can change all his Google Cloud projects. The Search Console sign-in in `~/.config/gastrodili/seo-report/` is separate and read-only. Rules and renewal of both: gastrodili `docs/runbooks/google-access.md`.
- OpenCode holds API keys for OpenCode, OpenRouter, DeepSeek, Exa, Firecrawl, Parallel, Tavily, and TinyFish. Omer signs in to OpenAI, xAI, and Cursor himself in OpenChamber. A ChatGPT sign-in calls back to `127.0.0.1:<port>` on the machine with the browser, so from elsewhere use Codex device code, or run the callback URL with `curl` on the box while OpenChamber waits.
- Risoluto's domains (`risolu.to`, `risoluto.dev`) live in the Cloudflare account `risoluto`, not Omer's primary account. Before planning a DNS write from this box, verify access to the target zone with a read call using `STATUSLANTERN_CLOUDFLARE_DNS_API_TOKEN`.
