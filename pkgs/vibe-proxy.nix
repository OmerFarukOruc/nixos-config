{
  lib,
  rustPlatform,
  fetchFromGitHub,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "vibe-proxy";
  version = "0.2.1";

  src = fetchFromGitHub {
    owner = "pinion05";
    repo = "vibe-proxy";
    tag = "v${finalAttrs.version}";
    hash = "sha256-W4nkXOiPmPgra9hPo3zvAgqhZcSdWRI8jEG6u7em4us=";
  };

  cargoHash = "sha256-PtC6DCv4oNTtNuytRUsPMEXE1LJV0g/XZ/VsYW5Tgoc=";

  passthru.githubRepo = "pinion05/vibe-proxy";

  meta = {
    description = "Local reverse proxy that sends Mistral API requests as the Vibe CLI";
    homepage = "https://github.com/pinion05/vibe-proxy";
    license = lib.licenses.mit;
    mainProgram = "vibe-proxy";
  };
})
