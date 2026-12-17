# The flake checks of pkgs/recovery-kit: the whole path on synthetic domains (recovery-kit/test.py), and in a VM a USB
# stick that is pulled out during a write (recovery-kit/stick.py).
{ inputs }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  toolchain = import ../secrets-toolchain { inherit pkgs; };
  recovery-kit = pkgs.callPackage ../pkgs/recovery-kit.nix { };
in
{
  recovery-kit =
    pkgs.runCommand "recovery-kit-check"
      {
        nativeBuildInputs = [
          toolchain.package
          recovery-kit
          pkgs.bubblewrap
          pkgs.cups
          pkgs.dbus
          pkgs.git
          pkgs.poppler-utils
          pkgs.python3
          pkgs.strace
          pkgs.zbar
          pkgs.zip
        ];
        # The whole user space of a computer without Nix.
        BUSYBOX = "${pkgs.pkgsStatic.busybox}/bin";
        KIT_PYTHON = pkgs.lib.getExe recovery-kit.python;
        RECOVERY_KIT_LIB = "${recovery-kit}/lib/recovery-kit";
      }
      ''
        bwrap --unshare-all --ro-bind /nix/store /nix/store --ro-bind /bin /bin --ro-bind /etc /etc --bind /build /build \
          --dev /dev --proc /proc --tmpfs /run --tmpfs /tmp \
          --size $((300 << 20)) --tmpfs /build/stick --size $((20 << 20)) --tmpfs /build/small \
          python3 ${./recovery-kit}/test.py
        touch $out
      '';

  recovery-kit-stick = pkgs.testers.runNixOSTest {
    name = "recovery-kit-stick";
    globalTimeout = 1200;
    nodes.machine = {
      environment.systemPackages = [
        recovery-kit
        toolchain.package
        pkgs.dosfstools
        pkgs.exfatprogs
        pkgs.python3
      ];
      users.users.owner = {
        isNormalUser = true;
        uid = 1000;
        linger = true;
      };
      virtualisation = {
        memorySize = 2048;
        # The contents of a slow stick, so that the test can pull it out in the middle of a write. The test plugs it in.
        qemu.options = [
          "-device qemu-xhci,id=xhci"
          "-object throttle-group,id=slow,x-bps-write=8000000"
          "-blockdev driver=file,filename=stick.img,node-name=stick-file"
          "-blockdev driver=raw,file=stick-file,node-name=stick-raw"
          "-blockdev driver=throttle,throttle-group=slow,file=stick-raw,node-name=stick"
        ];
        emptyDiskImages = [ 256 ];
      };
    };
    testScript = ''
      terminal = "${./recovery-kit/terminal.py}"
      ${builtins.readFile ./recovery-kit/stick.py}
    '';
  };
}
