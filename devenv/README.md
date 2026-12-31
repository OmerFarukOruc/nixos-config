# Shared devenv modules

Other repositories import these folders into their dev shells. Each folder
holds one module and works alone. The importing repository keeps its own
nixpkgs, so a module changes no tool version by itself.

## web

For a repository that tests with Playwright. It gives the shell:

- Chromium from nixpkgs, in `PLAYWRIGHT_BROWSERS_PATH`, and
  `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD`, so an install downloads no browser.
- An error at shell start when `@playwright/test` differs from the Playwright
  version of those browsers. `package.json` must pin it to an exact version in
  `devDependencies`.
- `NIXPKGS_GC_ROOT`, which keeps devenv's copy of nixpkgs through Nix garbage
  collection, so the next shell start does not make it again.

In `devenv.yaml`, pin a commit, so a change here reaches the repository only
when it moves the pin:

```yaml
inputs:
  nixos-config:
    url: github:OmerFarukOruc/nixos-config/<commit>
    flake: false
imports:
  - nixos-config/devenv/web
```

In `devenv.nix`:

```nix
web.packageJson = ./package.json;
```

Set `web.browsers = pkgs.playwright-driver.browsers;` for Firefox and WebKit
as well. Remove the repository's own settings of the three variables above.
