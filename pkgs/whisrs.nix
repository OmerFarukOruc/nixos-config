{
  lib,
  rustPlatform,
  fetchFromGitHub,

  cmake,
  installShellFiles,
  llvmPackages,
  makeWrapper,
  pkg-config,
  shaderc,

  alsa-lib,
  libxkbcommon,
  vulkan-headers,
  vulkan-loader,
  wl-clipboard,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "whisrs";
  version = "0.2.3";

  __structuredAttrs = true;

  src = fetchFromGitHub {
    owner = "y0sif";
    repo = "whisrs";
    tag = "v${finalAttrs.version}";
    hash = "sha256-66QvyoFIEbU9iNqJMzvb+Pnt8cvgY1ViNI7nuxukdCk=";
  };

  cargoHash = "sha256-fAKjGQUKnYQGL07jHCNqkHXHDInY1xAjAuUAXmFFfaw=";

  buildFeatures = [ "vulkan" ];

  nativeBuildInputs = [
    cmake
    installShellFiles
    makeWrapper
    llvmPackages.clang
    pkg-config
    rustPlatform.bindgenHook
    shaderc
  ];

  buildInputs = [
    alsa-lib
    libxkbcommon
    vulkan-headers
    vulkan-loader
  ];

  postInstall = ''
    substituteInPlace contrib/whisrs.service \
      --replace-fail 'ExecStart=whisrsd' "ExecStart=$out/bin/whisrsd"
    installManPage contrib/whisrs.1 contrib/whisrsd.1
    install -Dm644 contrib/whisrs.service -t $out/lib/systemd/user
  '';

  postFixup = ''
    for program in whisrs whisrsd; do
      wrapProgram $out/bin/$program \
        --prefix PATH : ${lib.makeBinPath [ wl-clipboard ]}
    done
  '';

  passthru.githubRepo = "y0sif/whisrs";

  meta = {
    description = "Dictation daemon that types what you say into the focused window";
    homepage = "https://github.com/y0sif/whisrs";
    license = with lib.licenses; [
      mit
      ofl
    ];
    mainProgram = "whisrs";
    platforms = lib.platforms.linux;
  };
})
