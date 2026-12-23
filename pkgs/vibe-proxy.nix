# Our fork's branch of https://github.com/pinion05/vibe-proxy/pull/5, which no
# upstream release holds yet. The file names no release source on purpose:
# with one, scripts/update-app.sh would replace this commit with the newest
# upstream release. docs/updates.md (Apps) says how to return to upstream.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
}:
rustPlatform.buildRustPackage {
  pname = "vibe-proxy";
  version = "0.2.1-unstable-2026-12-23";

  src = fetchFromGitHub {
    owner = "OmerFarukOruc";
    repo = "vibe-proxy";
    rev = "f286b8916b700ed8422d4d5c7a98e842f04d0cf1";
    hash = "sha256-HWE+kQgFnVPj48sBrab/XQgAbSP85oJlETGsH44FOn8=";
  };

  cargoHash = "sha256-PtC6DCv4oNTtNuytRUsPMEXE1LJV0g/XZ/VsYW5Tgoc=";

  meta = {
    description = "Local reverse proxy that sends Mistral API requests as the Vibe CLI";
    homepage = "https://github.com/pinion05/vibe-proxy";
    license = lib.licenses.mit;
    mainProgram = "vibe-proxy";
  };
}
