# envfs 1.3.1 searched the caller's PATH for every lookup, with about 17 system
# calls for each store directory that lacks the name. The kernel handles
# concurrent lookups of one name one at a time, so under load every
# `#!/usr/bin/env` script waited in one queue, for up to 20 s on devbox.
# The patch makes two changes:
# - A name in the fallback dir (env, sh, ldd) resolves there first. That answer
#   is the same for every process, so the kernel caches it.
# - A store directory on PATH that lacks the name costs one system call.
_final: prev: {
  envfs = prev.envfs.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./envfs-lookup-cost.patch ];
  });
}
