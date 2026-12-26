# nixpkgs looks up a Python package's metadata by its pname since cdaea04. This
# one's metadata says pywalfox, so its build fails. Drop this once nixpkgs
# builds pywalfox-native again.
_final: prev: {
  pywalfox-native = prev.pywalfox-native.overridePythonAttrs { pname = "pywalfox"; };
}
