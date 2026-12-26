# The documentation of Python 3.14.11 does not build in nixpkgs cdaea04, because
# Sphinx looks for Doc/tools in the source root. This is the fix of
# https://github.com/NixOS/nixpkgs/commit/12ac6567e2. Drop it once the nixpkgs
# input contains that commit. It changes no build of Python itself.
_final: prev: {
  python314 = prev.python314.overrideAttrs (old: {
    passthru =
      old.passthru
      // prev.lib.optionalAttrs (prev.python314.version == "3.14.11") {
        doc = old.passthru.doc.overrideAttrs { preBuildSphinx = "ln -s Doc/tools tools"; };
      };
  });
}
