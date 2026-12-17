# No secrets here

The default of the flake input `secrets`. It holds no snapshot. Once
`secrets-snapshot/lock.json` exists, a host evaluates only when the caller
overrides the input with verified files. Until then, a host with this default
reads the files tracked in `secrets/`
([The flake input](../README.md#the-flake-input)).
