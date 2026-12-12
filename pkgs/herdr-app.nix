{
  callPackage,
  lib,
  llm-agents,
}:
let
  core = callPackage ./herdr-core.nix { };
  upstream = "--suffix PATH : ${llm-agents.herdr-core}/bin";
in
llm-agents.herdr-app.overrideAttrs (old: {
  # The app otherwise tries settings.json, PATH and local installs before its
  # packaged Core. Only the host's Core creates isolated terminal scopes.
  postPatch = (old.postPatch or "") + ''
    substituteInPlace src/core_bin.rs \
      --replace-fail 'Ok(find_host(configured))' 'Ok(Some(PathBuf::from("${core}/bin/hc")))'
  '';
  postFixup =
    assert lib.hasInfix (builtins.unsafeDiscardStringContext upstream) old.postFixup;
    lib.replaceStrings [ upstream ] [ "--prefix PATH : ${core}/bin" ] old.postFixup;
})
