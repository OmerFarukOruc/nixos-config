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
      threadsift-connector-token = threadsiftSecret "connector-token";
      threadsift-secret-key = threadsiftSecret "secret-key";
      threadsift-setup-code = threadsiftSecret "setup-code";
      threadsift-claude-code-oauth-token = threadsiftSecret "claude-code-oauth-token";
      threadsift-backup-endpoint = threadsiftSecret "backup-endpoint";
      threadsift-backup-access-key-id = threadsiftSecret "backup-access-key-id";
      threadsift-backup-secret-access-key = threadsiftSecret "backup-secret-access-key";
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
    templates."threadsift.env" = {
      owner = threadsiftUser;
      content = ''
        TUNNEL_TOKEN=${placeholder.threadsift-connector-token}
        THREADSIFT_SECRET_KEY=${placeholder.threadsift-secret-key}
        SETUP_CODE=${placeholder.threadsift-setup-code}
        CLAUDE_CODE_OAUTH_TOKEN=${placeholder.threadsift-claude-code-oauth-token}
        THREADSIFT_BACKUP_ENDPOINT=${placeholder.threadsift-backup-endpoint}
        THREADSIFT_BACKUP_ACCESS_KEY_ID=${placeholder.threadsift-backup-access-key-id}
        THREADSIFT_BACKUP_SECRET_ACCESS_KEY=${placeholder.threadsift-backup-secret-access-key}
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
