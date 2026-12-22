{
  lib,
  buildGoLatestModule,
  fetchFromGitHub,
  installShellFiles,
}:
# Nixpkgs packages the release binary about one to two weeks after its release.
buildGoLatestModule (finalAttrs: {
  pname = "infisical";
  version = "0.46.4";

  src = fetchFromGitHub {
    owner = "Infisical";
    repo = "cli";
    tag = "v${finalAttrs.version}";
    hash = "sha256-GZWS+sxW6eIJUl7XfUZ6jl0ld6NdkANlm9UcgMH6hfA=";
  };

  vendorHash = "sha256-taTqczUj18h0YIOwWw5+ORA4E3j18FmgrtX2dtyptCU=";

  subPackages = [ "." ];

  # Upstream builds its Linux binary with the rdp tag, which links a Rust
  # library for remote desktop sessions. Without the tag only that is missing.
  env.CGO_ENABLED = 0;

  ldflags = [
    "-s"
    "-w"
    "-X github.com/Infisical/infisical-merge/packages/util.CLI_VERSION=${finalAttrs.version}"
  ];

  nativeBuildInputs = [ installShellFiles ];

  postInstall = ''
    mv $out/bin/infisical-merge $out/bin/infisical
    export HOME=$TMPDIR INFISICAL_DISABLE_UPDATE_CHECK=true
    installShellCompletion --cmd infisical \
      --bash <($out/bin/infisical completion bash) \
      --fish <($out/bin/infisical completion fish) \
      --zsh <($out/bin/infisical completion zsh)
    [[ $($out/bin/infisical --version) == "infisical version ${finalAttrs.version}" ]]
  '';

  passthru.githubRepo = "Infisical/cli";

  meta = {
    description = "Infisical CLI";
    homepage = "https://infisical.com";
    changelog = "https://github.com/Infisical/cli/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    mainProgram = "infisical";
  };
})
