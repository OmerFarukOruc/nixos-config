# One test of fastmcp 3.4.7 fails with mcp 1.30.0 of cdaea04, because the stored
# client record then has one more field, issuer, and mcp-nixos needs fastmcp
# (https://github.com/NixOS/nixpkgs/issues/607352). Drop this once nixpkgs
# builds fastmcp again.
_final: prev: {
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (_: previous: {
      fastmcp = previous.fastmcp.overridePythonAttrs (old: {
        disabledTests = old.disabledTests or [ ] ++ [ "test_storage_data_structure" ];
      });
    })
  ];
}
