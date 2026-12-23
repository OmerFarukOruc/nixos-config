# The folder of a sweep's report. /tmp/agents is shared, so a second person on
# the machine writes to a folder of their own.
{
  config,
  lib,
  osConfig,
}:
name:
let
  user = config.home.username;
in
"/tmp/agents/${name}${lib.optionalString (user != osConfig.oruc.machine.user) "-${user}"}"
