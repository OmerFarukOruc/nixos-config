{
  bash,
  coreutils,
  findutils,
  gnugrep,
  gnused,
  jq,
  lib,
  makeWrapper,
  python3Packages,
  util-linux,
}:
python3Packages.buildPythonApplication {
  pname = "claude-tools";
  version = "0";
  pyproject = true;
  src = ./claude-tools;
  build-system = [ python3Packages.setuptools ];
  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ bash ];
  postPatch = ''
    substituteInPlace src/claude_tools/settings.py --replace-fail @libexec@ $out/libexec/claude-tools
    substituteInPlace libexec/claude-accounts share/claude-tools.sh --replace-fail @bin@ $out/bin
  '';
  postInstall = ''
    install -Dm755 -t $out/libexec/claude-tools libexec/claude-accounts libexec/login-browser libexec/rotate-on-limit
    install -Dm644 -t $out/libexec/claude-tools libexec/config-lock.sh
    wrapProgram $out/libexec/claude-tools/claude-accounts --prefix PATH : ${
      lib.makeBinPath [
        coreutils
        findutils
        gnugrep
        gnused
        jq
        util-linux
      ]
    }
    install -Dm644 -t $out/share/claude-tools share/claude-tools.sh README.md
  '';
  doInstallCheck = true;
  nativeInstallCheckInputs = [ jq ];
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME=$TMPDIR
    export PYTHONPATH="$out/${python3Packages.python.sitePackages}''${PYTHONPATH:+:$PYTHONPATH}"
    python3 tests/recovery.py
    python3 tests/watch_events.py
    tools=$out/bin/claude-tools
    $tools --help >/dev/null
    for c in $($tools --complete-words); do
      case $c in accounts | rotate) continue ;; esac
      $tools "$c" --help >/dev/null
      for s in $($tools --complete-words "$c"); do
        case $s in -*) ;; *) $tools "$c" "$s" --help >/dev/null ;; esac
      done
    done
    $tools usage --json | jq -e '[.accounts[].state] == ["logged-out"]' >/dev/null
    HOME=$TMPDIR/wrong-login
    mkdir -p $HOME/.claude $HOME/.config/claude-tools
    echo '{"claudeAiOauth":{"refreshToken":"x","refreshTokenExpiresAt":99999999999999}}' >$HOME/.claude/.credentials.json
    echo '{"oauthAccount":{"emailAddress":"other@example.invalid","organizationName":"o"}}' >$HOME/.claude.json
    echo '{"accounts":{"main":{"email":"main@example.invalid","org":"o"}}}' >$HOME/.config/claude-tools/accounts.json
    $tools usage --json | jq -e '[.accounts[].state] == ["wrong-login"]' >/dev/null
    if grep -rn --exclude=README.md '@bin@\|@libexec@' $out/libexec $out/share $out/lib; then
      echo "a store path placeholder was left in place" >&2
      exit 1
    fi
    runHook postInstallCheck
  '';
}
