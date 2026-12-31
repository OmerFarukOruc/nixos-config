{
  llm-agents,
  python3,
}:
# The patch lets `box-browser --brave` wait for a click on Allow. Drop this file
# once the llm-agents package reads AGENT_BROWSER_CONNECT_TIMEOUT itself:
# https://github.com/vercel-labs/agent-browser/pull/3013
llm-agents.agent-browser.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./agent-browser/connect-timeout.patch ];
  # Upstream compiles the crate as one unit, which took 10 minutes on nixos-rog.
  # These settings took 3, for a binary of 42 MB instead of 30 MB.
  env = (old.env or { }) // {
    CARGO_PROFILE_RELEASE_LTO = "off";
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16";
  };
  doInstallCheck = true;
  nativeInstallCheckInputs = (old.nativeInstallCheckInputs or [ ]) ++ [ python3 ];
  installCheckPhase = ''
    runHook preInstallCheck
    PATH=$out/bin:$PATH python3 ${./agent-browser/late-allow-test.py} agent-browser --cdp {ws} wait --fn true
    runHook postInstallCheck
  '';
})
