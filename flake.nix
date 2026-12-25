{
  description = "NixOS hosts of Omer's desktop and laptops";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    nodepkgs.url = "github:NixOS/nixpkgs/nixos-unstable-small";
    nix-cachyos-kernel.url = "github:xddxdd/nix-cachyos-kernel/release";
    base16.url = "github:SenchoPens/base16.nix";
    base16-schemes = {
      url = "github:tinted-theming/schemes/spec-0.11";
      flake = false;
    };
    # The VS Code and Neovim themes of the warm-burnout-* schemes in
    # assets/schemes, which color syntax beyond the 16 Base16 slots. The
    # schemes copy this revision's palette, so a commit pin keeps
    # scripts/move-inputs.sh from moving the themes away from them.
    warm-burnout = {
      url = "github:felipefdl/warm-burnout/6e1f75fd769adf2ecd45ac1e46f7c7e705b2356c";
      flake = false;
    };
    # The VS Code theme template that home-manager/modules/theme.nix renders
    # with the scheme for every scheme but the warm-burnout-* ones. A commit
    # pin keeps scripts/move-inputs.sh from changing the template.
    tinted-vscode = {
      url = "github:tinted-theming/tinted-vscode/0169b7613a4855c26fd5693278e28a91c8501853";
      flake = false;
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    dms = {
      url = "github:AvengeMedia/DankMaterialShell/v2.2.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # No nixpkgs follows, because cache.numtide.com holds builds for its own nixpkgs.
    llm-agents.url = "github:numtide/llm-agents.nix";
    rex = {
      url = "https://pkgs.superlogical.com/rex/nix/preview.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nvf = {
      url = "github:NotAShelf/nvf";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    # Most Glass fixes land on main after its latest tag, so this pins a commit.
    kwin-effects-glass = {
      url = "github:4v3ngR/kwin-effects-glass/a589608d036b3742b3cbae1632428419ededadb3";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The Qt style and window decoration that match the Glass effect. The
    # repository has no tags, so this pins a commit.
    glass-style = {
      url = "github:4v3ngR/Glass/7f3ec7c5f2759cece144e6513047bfd5cafe4080";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The launcher, dock task manager and OLED pixel shift of the macOS Tahoe
    # Plasma theme. Its task manager is a compiled applet that loads only into
    # the Plasma it was built for, so the modules build it with lib.mkPackages
    # and our pkgs. A commit pin keeps scripts/move-inputs.sh from moving
    # it, and the hosts from rebuilding it, for every upstream move.
    mac-tahoe = {
      url = "github:lestercorderomurillo/macos-tahoe-liquid-kde/40524cf0f8cbf23700f687ac85108127850f5a8d";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    # HushMic builds from source with no binary cache, so a commit pin keeps
    # scripts/move-inputs.sh from moving it, and the hosts from rebuilding it,
    # for every upstream move.
    hushmic = {
      url = "github:Fovty/hushmic-nix/200488f60ec76a341c7541735821c4eeaf707f84";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Superwhisper's release tags lag its Nix package by a commit, so this
    # follows its main branch.
    superwhisper = {
      url = "github:superultrainc/superwhisper-linux-releases";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pods = {
      url = "github:superultrainc/pods/v1.0.12";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs-spotify.url = "github:nixos/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6";
    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix/67e42004ace9d2f0b7ced130b0ee7ffd40ea88a9";
      inputs.nixpkgs.follows = "nixpkgs-spotify";
    };
    # The encrypted secrets, one folder per host. The default holds none; a
    # caller overrides it with a verified snapshot or the public fixtures
    # (secrets-snapshot/README.md).
    secrets = {
      url = "path:./secrets-snapshot/placeholder";
      flake = false;
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    vscode-vibrancy = {
      url = "github:illixion/vscode-vibrancy-continued/v1.7.1";
      flake = false;
    };
    stay-green = {
      url = "github:OmerFarukOruc/stay-green";
      flake = false;
    };
    skills-herdr = {
      url = "github:herdrdev/herdr";
      flake = false;
    };
    skills-ub-mode = {
      url = "github:unclebob/ub-mode";
      flake = false;
    };
    skills-improve = {
      url = "github:shadcn/improve";
      flake = false;
    };
    skills-compound-engineering = {
      url = "github:EveryInc/compound-engineering-plugin";
      flake = false;
    };
    skills-stop-slop = {
      url = "github:hardikpandya/stop-slop";
      flake = false;
    };
    skills-humanizer = {
      url = "github:blader/humanizer";
      flake = false;
    };
    skills-oh-my-opencode-slim = {
      url = "github:alvinunreal/oh-my-opencode-slim";
      flake = false;
    };
    skills-security-audit = {
      url = "github:cloudflare/security-audit-skill";
      flake = false;
    };
    skills-mattpocock = {
      url = "github:mattpocock/skills";
      flake = false;
    };
    skills-flyer-carousel = {
      url = "github:KyaniteHQ/flyer-carousel";
      flake = false;
    };
    skills-impeccable = {
      url = "github:pbakaus/impeccable";
      flake = false;
    };
    skills-avoid-ai-writing = {
      url = "github:conorbronsdon/avoid-ai-writing";
      flake = false;
    };
    skills-grill-for-unknowns = {
      url = "github:nicobailon/grill-for-unknowns";
      flake = false;
    };
    skills-diagram-design = {
      url = "github:cathrynlavery/diagram-design";
      flake = false;
    };
    skills-archify = {
      url = "github:tt-a1i/archify";
      flake = false;
    };
    skills-gh-stack = {
      url = "github:github/gh-stack/v0.3.0";
      flake = false;
    };
    skills-caldoai = {
      url = "github:caldoai/skills";
      flake = false;
    };
    skills-modern-web-guidance = {
      url = "github:GoogleChrome/modern-web-guidance";
      flake = false;
    };
    skills-demolab = {
      url = "github:google-gemini/demolab";
      flake = false;
    };
    skills-refero = {
      url = "github:referodesign/refero_skill";
      flake = false;
    };
    skills-modern-seo = {
      url = "github:KyaniteHQ/modern-seo";
      flake = false;
    };
    skills-warpdotdev = {
      url = "github:warpdotdev/common-skills";
      flake = false;
    };
    update-canary = {
      url = "github:OmerFarukOruc/nixos-config/update-canary";
      flake = false;
    };
  };

  outputs =
    inputs:
    let
      inventory = import ./machines/inventory.nix { inherit inputs; };
      tooling = import ./tooling.nix { inherit inputs; };
      box = inventory.nixosConfigurations.devbox;
    in
    {
      inherit (inventory) nixosConfigurations;
      inherit (tooling) formatter;
      checks.x86_64-linux =
        import ./ci/server-boot.nix {
          inherit inputs;
          host = box;
        }
        // import ./ci/deploy-script.nix { inherit inputs; }
        // import ./ci/gastrodili-web.nix {
          inherit inputs;
          host = inventory.nixosConfigurations.gastrodili-web;
        }
        // import ./ci/work-scopes.nix {
          inherit inputs;
          inherit (inventory) nixosConfigurations;
        }
        // import ./ci/scheme-catalogue.nix { inherit inputs; }
        // import ./ci/secrets-toolchain.nix { inherit inputs; }
        // import ./ci/secrets-fixture.nix { inherit inputs; }
        // import ./ci/secrets-snapshot.nix { inherit inputs; }
        // import ./ci/public-ciphertext.nix { inherit inputs; }
        // import ./ci/recovery-kit.nix { inherit inputs; }
        // import ./ci/hybrid-secrets.nix {
          inherit inputs;
          host = box;
        }
        // import ./ci/host-identity.nix { inherit inputs; }
        // import ./ci/theme-contrast.nix {
          inherit inputs;
          host = inventory.nixosConfigurations.nixos-rog;
        }
        // import ./ci/core-check.nix { inherit (inventory) nixosConfigurations; }
        // import ./ci/upgrade-command.nix { inherit (inventory) nixosConfigurations; }
        // import ./ci/patches.nix {
          inherit (inventory) nixosConfigurations;
          inherit (inputs) update-canary;
        };
    };
}
