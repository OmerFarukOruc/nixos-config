{ config, ... }:
let
  secretFile = name: config.oruc.secretFiles."devbox-${name}.yaml";
  settings = secretFile "services";
  inherit (config.sops) placeholder;
  user = config.oruc.machine.user;
  userSetting = {
    sopsFile = settings;
    owner = user;
  };
  userSecret = key: {
    sopsFile = secretFile key;
    owner = user;
  };
  cliproxySecret = key: {
    sopsFile = secretFile "cliproxy-${key}";
    inherit key;
    owner = user;
  };
  harnessEnvFile = folder: {
    template-content = ''
      {{- with listSecrets "${placeholder.infisical-project-id}" "secrets" "/harness/${folder}" }}{{ range . }}
      {{ .Key }}={{ .Value }}
      {{- end }}{{ end -}}
    '';
    destination-path = "${folder}.env";
  };
  threadsiftUser = config.users.users.threadsift.name;
  threadsiftSecret = key: {
    sopsFile = secretFile "threadsift-${key}";
    inherit key;
    owner = threadsiftUser;
  };
in
{
  imports = [ ./factory-resources.nix ];

  sops = {
    secrets = {
      openchamber-ui-password.sopsFile = secretFile "openchamber-ui-password";
      opencode-server-password.sopsFile = secretFile "opencode-server-password";
      herdr-web-token = userSecret "herdr-web-token";
      rex-owner-login.sopsFile = settings;
      cliproxy-api-key-omer = cliproxySecret "api-key-omer";
      cliproxy-api-key-friend = cliproxySecret "api-key-friend";
      cliproxy-api-key-omer-old = cliproxySecret "api-key-omer-old";
      cliproxy-api-key-friend-old = cliproxySecret "api-key-friend-old";
      cliproxy-management-key = cliproxySecret "management-key";
      cliproxy-cloudflare-dns-token = cliproxySecret "cloudflare-dns-token";
      cliproxy-ts-authkey = cliproxySecret "ts-authkey";
      cliproxy-share-host = cliproxySecret "share-host";
      threadsift-connector-token = threadsiftSecret "connector-token";
      threadsift-secret-key = threadsiftSecret "secret-key";
      threadsift-setup-code = threadsiftSecret "setup-code";
      threadsift-claude-code-oauth-token = threadsiftSecret "claude-code-oauth-token";
      infisical-client-id = userSetting;
      infisical-client-secret = userSecret "infisical-client-secret";
      infisical-project-id = userSetting;
    };
    templates."infisical-agent.yaml" = {
      owner = user;
      content = builtins.toJSON {
        infisical.address = "https://eu.infisical.com";
        auth = {
          type = "universal-auth";
          config = {
            client-id = config.sops.secrets.infisical-client-id.path;
            client-secret = config.sops.secrets.infisical-client-secret.path;
            remove_client_secret_on_read = false;
          };
        };
        sinks = [
          {
            type = "file";
            config.path = "token";
          }
        ];
        templates = map harnessEnvFile [
          "openrouter-guardrail"
          "openchamber"
          "update-fixer"
        ];
      };
    };
    templates."cliproxy-config.yaml" = {
      owner = user;
      content = builtins.toJSON {
        host = "";
        port = 8317;
        auth-dir = "/root/.cli-proxy-api";
        api-keys = [
          placeholder.cliproxy-api-key-omer
          placeholder.cliproxy-api-key-friend
          # The replaced keys stay valid until every client has the new one,
          # at the latest until 2027-01-31.
          placeholder.cliproxy-api-key-omer-old
          placeholder.cliproxy-api-key-friend-old
        ];
        debug = false;
        logging-to-file = false;
        ws-auth = true;
        request-retry = 3;
        routing.strategy = "round-robin";
        remote-management = {
          allow-remote = true;
          secret-key = placeholder.cliproxy-management-key;
          disable-control-panel = false;
        };
      };
    };
    templates."cliproxy.env" = {
      owner = user;
      content = ''
        CLIPROXY_SHARE_HOST=${placeholder.cliproxy-share-host}
        CLIPROXY_TS_AUTHKEY=${placeholder.cliproxy-ts-authkey}
      '';
    };
    templates."threadsift.env" = {
      owner = threadsiftUser;
      content = ''
        TUNNEL_TOKEN=${placeholder.threadsift-connector-token}
        THREADSIFT_SECRET_KEY=${placeholder.threadsift-secret-key}
        SETUP_CODE=${placeholder.threadsift-setup-code}
        CLAUDE_CODE_OAUTH_TOKEN=${placeholder.threadsift-claude-code-oauth-token}
      '';
    };
    templates."openchamber.env" = {
      owner = user;
      content = ''
        OPENCHAMBER_UI_PASSWORD=${placeholder.openchamber-ui-password}
        OPENCODE_SERVER_PASSWORD=${placeholder.opencode-server-password}
      '';
    };
  };
}
