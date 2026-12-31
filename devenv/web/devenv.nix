{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.web;
  pinned = (lib.importJSON cfg.packageJson).devDependencies."@playwright/test";
  shipped = pkgs.playwright-driver.version;
  nixpkgsSource = toString pkgs.path;
in
{
  options.web = {
    packageJson = lib.mkOption {
      type = lib.types.path;
      description = "The package.json whose devDependencies pin @playwright/test.";
    };
    browsers = lib.mkOption {
      type = lib.types.package;
      default = pkgs.playwright-driver.browsers.override {
        withFirefox = false;
        withWebkit = false;
      };
      defaultText = lib.literalMD "Chromium from `pkgs.playwright-driver`";
      description = "The browsers that Playwright starts.";
    };
  };

  config = {
    env = {
      # A browser that Playwright downloads cannot start on NixOS, and Playwright starts only the build that its own
      # version names, so the two versions must match.
      PLAYWRIGHT_BROWSERS_PATH = "${cfg.browsers}";
      PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD = "1";
      # Evaluating the shell needs devenv's patched copy of nixpkgs, and nothing else in the shell refers to it.
      # Without this reference, garbage collection deletes the copy and the next evaluation makes it again.
      NIXPKGS_GC_ROOT = builtins.appendContext nixpkgsSource { ${nixpkgsSource}.path = true; };
    };
    assertions = [
      {
        assertion = pinned == shipped;
        message = "package.json pins @playwright/test ${pinned}, but the browsers in devenv.lock's nixpkgs are for Playwright ${shipped}; set @playwright/test to ${shipped} and install again.";
      }
    ];
  };
}
