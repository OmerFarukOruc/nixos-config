{ config, ... }:
let
  uid = toString config.users.users.sl-factory.uid;
in
{
  # Keep the existing UID stable. logind names the account slice by UID.
  users.users.sl-factory.uid = 1000;

  # Protect the rest of the host even when several independent jobs grow.
  systemd.slices."user-${uid}" = {
    overrideStrategy = "asDropin";
    sliceConfig = {
      MemoryMax = "48G";
      MemorySwapMax = "10G";
      TasksMax = 16384;
    };
  };

  # The warmup and the agent run in separate transient scopes.
  systemd.user.units = builtins.listToAttrs (
    map
      (prefix: {
        name = "factory-${prefix}-.scope";
        value = {
          overrideStrategy = "asDropin";
          text = ''
            [Scope]
            MemoryMax=32G
            MemorySwapMax=8G
            TasksMax=4096
            OOMPolicy=kill
          '';
        };
      })
      [
        "agent"
        "warm"
      ]
  );
}
