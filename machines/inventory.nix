{ inputs }:
let
  inherit (inputs.nixpkgs) lib;

  rawMachines = {
    nixos-latitude = {
      system = "x86_64-linux";
      kind = "workstation";
      formFactor = "laptop";
      sessions = [
        {
          desktop = "niri";
          shell = "noctalia";
        }
      ];
      launcher = "vicinae";
      kernel.profile = "cachyos-latest-lto-x86_64-v3";
      gpu = "intel";
      hasBattery = true;
      features = {
        remoteAccess = true;
        docker = true;
        diskSelfTests = true;
        audioEffects = true;
        alwaysOn = true;
      };
    };

    nixos-rog = {
      system = "x86_64-linux";
      kind = "workstation";
      formFactor = "laptop";
      sessions = [
        {
          desktop = "plasma";
          shell = "plasma";
        }
        {
          desktop = "niri";
          shell = "noctalia";
        }
        {
          desktop = "niri";
          shell = "dms";
        }
      ];
      launcher = "rofi";
      theme.plasmaLook = "glass";
      kernel.profile = "cachyos-latest-lto-zen4";
      bootloader = "limine";
      gpu = "hybrid";
      hasBattery = true;
      features = {
        remoteAccess = true;
        remoteDesktop = true;
        docker = true;
        diskSelfTests = false;
        audioEffects = true;
        gaming = true;
        lavdScheduler = true;
        boxBrowser = true;
      };
    };

    # Home desktop and the Deskflow server. It can be off or booted into
    # Windows, so nothing may count on it being up. features.alwaysOn below
    # only keeps it awake while it runs.
    nixos-desktop = {
      system = "x86_64-linux";
      kind = "workstation";
      formFactor = "desktop";
      sessions = [
        {
          desktop = "plasma";
          shell = "plasma";
        }
      ];
      launcher = "rofi";
      theme.plasmaLook = "glass";
      kernel.profile = "cachyos-latest-lto-zen4";
      bootloader = "limine";
      secureBoot = true;
      gpu = "amd";
      hasBattery = false;
      autoLogin = true;
      features = {
        remoteAccess = true;
        remoteDesktop = true;
        docker = true;
        diskSelfTests = true;
        alwaysOn = true;
        gaming = true;
        lavdScheduler = true;
        boxBrowser = true;
      };
    };

    devbox = {
      user = "omer";
      system = "x86_64-linux";
      kind = "server";
      formFactor = "desktop";
      kernel.profile = "nixos";
      bootloader = "limine";
      biosDevice = "/dev/vda";
      gpu = "unknown";
      hasBattery = false;
      deployLogin = "root";
      features = {
        boxBrowser = true;
        grokBotBox = true;
        streamedDesktop = true;
      };
    };
  };

  machineSchema = import ./schema.nix { inherit inputs lib; };
  validateMachine =
    name: machine:
    (lib.evalModules {
      modules = [
        {
          options.machine = machineSchema.machineOption;
          config.machine = machine // {
            inherit name;
          };
        }
      ];
    }).config.machine;
  machines = lib.mapAttrs validateMachine rawMachines;

  mkMachine =
    { machine, hostModules }:
    lib.nixosSystem {
      inherit (machine) system;
      specialArgs = { inherit inputs; };
      modules = [
        ../nixosModules/default.nix
        ../nixosModules/secrets.nix
        ../nixosModules/host-identity.nix
        ../nixosModules/secrets-readable.nix
        { oruc.machine = machine; }
      ]
      ++ hostModules;
    };
in
assert builtins.deepSeq machines true;
{
  nixosConfigurations.nixos-latitude = mkMachine {
    machine = machines.nixos-latitude;
    hostModules = [
      ./nixos-latitude/configuration.nix
      ./nixos-latitude/hardware-configuration.nix
    ];
  };

  nixosConfigurations.nixos-desktop = mkMachine {
    machine = machines.nixos-desktop;
    hostModules = [
      ./nixos-desktop/configuration.nix
      ./nixos-desktop/hardware-configuration.nix
    ];
  };

  nixosConfigurations.nixos-rog = mkMachine {
    machine = machines.nixos-rog;
    hostModules = [
      ./nixos-rog/configuration.nix
      ./nixos-rog/hardware-configuration.nix
    ];
  };

  nixosConfigurations.devbox = mkMachine {
    machine = machines.devbox;
    hostModules = [
      ./devbox/configuration.nix
      ./devbox/hardware-configuration.nix
    ];
  };

  # The VPS of the gastrodili website, which does not exist yet. It has no
  # machine record and none of the shared modules: those bring Tailscale's
  # closed firewall, Home Manager and an installer that needs 10 GiB of memory,
  # and this server has 2 GB and serves the public. It also reads no secret, and
  # every host in nixosConfigurations has a secrets snapshot. So it waits here,
  # outside nixosConfigurations, until its facts are known and that question is
  # settled (docs/gastrodili-web.md, Before the install).
  pendingConfigurations.gastrodili-web = lib.nixosSystem {
    modules = [
      inputs.disko.nixosModules.disko
      ./gastrodili-web/configuration.nix
      ./gastrodili-web/facts.nix
    ];
  };
}
