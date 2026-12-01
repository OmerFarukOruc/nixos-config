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

  versionCheckHook,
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
    install -Dm644 src/overlay/font/OFL.txt $out/share/licenses/whisrs/OFL.txt
    installManPage contrib/whisrs.1 contrib/whisrsd.1
  '';

  postFixup = ''
    for program in whisrs whisrsd; do
      wrapProgram $out/bin/$program \
        --prefix PATH : ${lib.makeBinPath [ wl-clipboard ]}
    done
  '';

  versionCheckProgram = "${placeholder "out"}/bin/whisrsd";
  nativeInstallCheckInputs = [ versionCheckHook ];
  doInstallCheck = true;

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
