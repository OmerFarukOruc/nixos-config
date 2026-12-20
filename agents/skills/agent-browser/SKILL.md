---
name: agent-browser
description: Drives a real browser with the agent-browser CLI on Omer's machines, including his signed-in sessions. Use for a page that needs clicking, typing, a login, JavaScript rendering, or a dashboard (Cloudflare, Tailscale, Linear, ChatGPT, GitHub settings), an image upload to a GitHub pull request or comment, and for screenshots. Not for a public page a plain fetch can read.
allowed-tools: Bash(agent-browser:*), Bash(box-browser:*), Bash(login-code:*), Bash(scp devbox:*)
---

# agent-browser

agent-browser is a browser CLI: `open <url>`, `snapshot -i` (the page's controls as `@e1`, `@e2` refs), `click @e2`, `fill @e3 "text"`, `get text`, `eval <js>`, `screenshot`. Learn the commands from the installed version first:

```bash
agent-browser skills get core                  # the loop, waits, common tasks, troubleshooting
agent-browser skills get core --ref commands   # one reference from the table in the core guide
```

Load a reference with `--ref` when the core guide's table names one the task needs. `--full` prints every reference at once, several times the size of the core guide.

`agent-browser skills list` names the specialised guides, such as `electron` and `slack`.

## Pick the browser

Each session drives its own **session**, pinned to its own tab, so sessions never move each other's page. `box-browser` takes the session name from `--session`, else `AGENT_BROWSER_SESSION`, else `CLAUDE_CODE_SESSION_ID`, else `CODEX_THREAD_ID`. A subagent uses a browser only when its prompt names its session, `<parent session>-<agent name>`, which it passes with `--session`.

| Need | Browser | Command prefix |
|---|---|---|
| any signed-in page, on a PC | that PC's box browser: Chromium on a hidden display, running while Omer is logged in, signed in to his Google account | `box-browser` |
| any signed-in page, on devbox, or a login that lives only there | devbox's box browser: running at all times, signed in to his Google account | `box-browser` on devbox, `box-browser --on devbox` from a PC |
| a Grok Bot chat, Page or usage screen | the Grok Bot app on devbox, one per account (`personal`, `company`), one shared window each | `box-browser --app <account>` on devbox, with `--on devbox` from a PC |
| a passkey-only site, with Omer at his PC | Omer's Brave Origin on the PC you run on | `box-browser --brave` |
| a public page only | a throwaway headless browser | `agent-browser --session <name>` |

Every session of a box browser shares one cookie jar, so `cookies clear` signs Omer out of every site in it, Google and Cloudflare included. To start a site's test signed out, call that site's own sign-out route from a page on its origin, or open the site in a throwaway browser.

The throwaway browser stops at Cloudflare's `Just a moment...` check, which store.kde.org shows. Open such a page with the box browser, or use the site's API.

A box browser comes first because it never waits for Omer, while each new Brave session waits for his Allow click (below), so a Brave call while he is away fails. Chromium offers only the on-or-off policy `RemoteDebuggingAllowed` (chromeenterprise.google/policies/remote-debugging-allowed), and the request to remember an approval, ChromeDevTools/chrome-devtools-mcp#825, was open with no fix on 2026-11-04 (`gh issue view 825 -R ChromeDevTools/chrome-devtools-mcp`).

With `--on devbox`, `box-browser` sends the command to devbox over SSH with each argument quoted, so a URL with `?` or spaces needs only the local shell's quotes, and stdin reaches the remote command. A file the box browser writes, such as a screenshot, stays on devbox; copy it back with `scp devbox:<path> <local scratch path>`.

Omer's Brave asks him to click Allow once for each new session. The first `box-browser --brave` call of a session waits up to 10 minutes for it. In a Claude Code main session, run that call with `run_in_background` and end the turn with a line that names the machine where Omer must click Allow. A subagent or another CLI runs it in the foreground with its longest tool timeout. When a call is cut short, the next call waits again. Pass `--brave` on every command of the session, because it passes `--cdp` each time: a session that never attached then fails instead of opening a local browser. Keep `AGENT_BROWSER_DEFAULT_TIMEOUT` and the other daemon settings the same for the whole session, because a changed setting restarts the session's daemon, and Brave asks again.

## Signed-in work

- Do signed-in work yourself, in the box browser and in Omer's Brave: sign in, click, fill, submit, change settings, and create what the task needs, on GitHub, AWS, Cloudflare, Tailscale or any other site, without asking Omer first. Deleting anything this task did not create, a purchase or other billed change, and sending mail stay hard gates. Opening a mailbox is limited too, because a mailbox holds the reset links of every other account: open Gmail or another mailbox only when Omer's request asks you to read or act in his mail. Gmail sits in the Google account of every box browser, devbox's included, so the mail rule binds there too.
- A box browser lacks a login when its page lands on a sign-in form. A redirect can put another site's form in front of you, so the script that enters a password, a TOTP code or a sign-in code first compares `location.origin` with the site the credential belongs to, or the identity provider that site sends you to, such as `https://github.com` for "Sign in with GitHub", and returns false without typing when they differ. A box browser may have the password saved, so let Chromium fill it first. Otherwise sign it in yourself from the secret store this session reads: pipe the password, and the TOTP code computed from its seed in the same pipe, into `box-browser eval --stdin` as a script that sets the field through the input's value setter and returns only a boolean, so the value never reaches a command line or the output. When the site sends a code by email or SMS, run `login-code --after <time>` on a PC (nixos-config `docs/box-browser.md`, Login codes) when the caller's docs list the sender as forwarded to the login-code mailbox; otherwise ask Omer for it in one line that names the site and the address or phone the code went to. Either way, pipe it into `box-browser eval --stdin` the same way as a password, so it stays out of the agent-browser and SSH command lines. Reading a code is not reading his mail. Ask Omer to sign in himself only when no stored password exists or the site wants a passkey or a captcha: for devbox's box browser, ask him to run `box-view devbox` on his PC and sign in to the page and account you name, because a login made there stays for every later agent; with Omer at a PC, an agent there copies a passkey-only site's cookies from his Brave instead (`cookies get --url <site>` on the Brave session, `cookies set` on the box session; print cookie names and counts, never values, and never copy a Google site's cookies).
- Print no cookie, token, secret, or signed URL. Mask a URL's query and fragment when you report it.
- Cloudflare API calls, reads and writes, use an API token from the caller's secret store, the way the caller's docs name it, instead of a dashboard form or the dashboard's cookies, because a token works headless and its rights are written down.
- On a page that shows a secret, read no page text (`get text`, `snapshot`, an `eval` that returns text), even with the value replaced, because the page can repeat part of it elsewhere. Cloudflare's new-token dialog repeats the token's first characters in its example `curl`, and `snapshot -i` prints the value of every input. Find elements with an `eval` that returns only a count or a boolean, or mark one with a `data-` attribute as below. Compare the value across reads by hash (`eval` that returns the first 8 hex digits of its SHA-256), save it with `download <sel> <path>` into a 0700 directory, or, when the page has no download control, run `(umask 077; <browser command> eval '<expression that returns only the value>' | jq -j . > "$d/token")`, with the session's command from the table, and print only `wc -c < "$d/token"`. Store the file in its target, such as Infisical through a file or stdin, then delete it.

## Images on GitHub

GitHub takes an image only through a signed-in page; `gh` and the API have no upload. Upload only images fit to publish, because on a public repository anyone with a link sees them. Use a box browser signed in to GitHub: on the pull request page, `<browser command> eval '!!document.querySelector("meta[name=user-login]")?.content'` returns true. devbox's is signed in; when a PC's returns false, use devbox's. Copy the files to that machine (`scp <files> devbox:<absolute folder>` for devbox), open the pull request, and for each batch:

1. Before the click, in the same page, `<browser command> eval` a script that replaces `HTMLInputElement.prototype.click` with a function that keeps a file input instead of opening a dialog: it sets a `data-` attribute of your choice on the input and appends the input to the page. Then click "Paste, drop, or click to add files".
2. Send the files to that input with `<browser command> upload '[data-<the attribute from step 1>]' <absolute paths on that machine>`. A later batch needs a new click and a new input.
3. Read the comment textarea until no `Uploading` placeholder remains and each file has its `https://github.com/user-attachments/assets/…` link, then set the textarea's value to an empty string. Never press Comment.

Put the links in the body with `gh pr edit --body-file`.

## When an action does nothing

- When `fill` or `click` reports success and the page stays the same, count the matches and act on the visible one, because a page can render a hidden copy of a dialog per table row. Mark it with `eval` that sets a `data-` attribute on the element with a non-zero `getBoundingClientRect()`, then target that attribute.
- On the box browser, a page that a click changed can stay undrawn until a screenshot is taken: after clicking Linear's "Enter code manually", `eval` found 0 inputs until `box-browser screenshot <file>` ran, then found 1 (agent-browser box browser on nixos-desktop, 2026-11-09). Take a screenshot to a scratch file and delete it before you look for the new element.
- On the box browser, a page that calls a port on the machine itself can stop at a Chromium prompt that waits with no sign on the page. During `infisical login`, whose page calls the CLI's callback on localhost, the prompt read "eu.infisical.com wants to: Access other apps and services on this device" with the buttons Block and Allow (Chromium 158.0.8127.36, box browser on nixos-rog, 2026-11-21). The prompt is browser UI, so `snapshot` and `eval` do not see it, and the page's `navigator.permissions.query` returned `prompt`. Granting `localNetworkAccess`, `localNetwork` and `loopbackNetwork` through CDP `Browser.grantPermissions` and `Browser.setPermission`, also in the tab's own browser context, left the prompt open. Click Allow on the browser's X display instead: `DISPLAY=<display> XAUTHORITY=$HOME/.Xauthority import -window root <file>` (ImageMagick) shows where the button is, and `xdotool mousemove <x> <y> click 1` clicks it; the caller's docs name the display (`:20` in nixos-config `docs/box-browser.md`). Chromium then saved the Allow as a `loopback_network` exception for the site in the profile's `Default/Preferences`. Whether it still applies after a box-browser restart is unverified, because no restart ran.
- In a browser that agent-browser launches itself, `clipboard read` and `clipboard write` fail with `NotAllowedError`, also on a `http://127.0.0.1` page that has focus. CDP `Browser.grantPermissions` with `clipboardReadWrite` answers `{}` and leaves `clipboard-read` at `prompt` (Chrome 158.0.8127.88, nixos-rog, 2026-12-04). A check that moves text between the browser's clipboard and a page needs another browser; whether `--headed` or the box browser passes is untested. When a plan or spec promises such a check, name that browser, or the person who runs it, in the plan.
- Clear a field with `press Control+a` and `press Backspace`, then enter text with `fill` or `keyboard type`; `type` garbled the text in Tailscale's fields.
- Screenshot the element you need, `screenshot <selector> <path>`, because a full page on a HiDPI Brave is 3841x1840 and costs far more to read.
- Tailscale trust-credential descriptions allow 50 characters; above that, Continue stays disabled with no message.
- For Tailscale's "Sign in with GitHub", use a box browser signed in to GitHub ([Images on GitHub](#images-on-github) has the check), which holds one GitHub account: from a Brave signed in to two, GitHub's account picker leads to `https://tailscale.com/a/oauth_response`, a 404, with no login (seen 2026-11-05).
- When a button's `click` does nothing on a sign-in or OAuth page (Tailscale's provider buttons, GitHub's account picker), submit its form with `eval` and `button.form.requestSubmit(button)`. A button with no form, such as Save in Tailscale's JSON policy editor, ignored `click @ref` and `find role button click` on 2026-11-08 and sent no request; `eval` that calls the visible button's `.click()` saved it. Confirm a save by reloading the page and comparing what it shows.

## Mail links

Check a `mailto:` link by reading its target, `get attr <selector> href`, and leave it unclicked. In Omer's Brave a click opens Thunderbird on his screen. A throwaway browser on his workstations lands on "This page is blocked" instead, because nixos-config `nixosModules/chromium.nix` blocks `mailto:` in Chromium; that page is the machine's policy, not a fault of the site.

## When done

End every browser task by closing what it opened, as its last browser step. On the box browser, close each extra tab your session opened by its CDP target id (`tab list --json`), then run `box-browser close`, which closes the session's own tab, or blanks it when it is the browser's last, and ends the session. In Omer's Brave, note the target id of each tab you open and close those (`box-browser --brave tab close <targetId>`), never a tab he had open, then run `box-browser --brave close` with `close` as the first word of the command, because the wrapper skips the wait for Allow only then. A throwaway browser ends with `agent-browser --session <name> close`.
