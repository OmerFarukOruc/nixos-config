{ config, ... }:
{
  sops.secrets = {
    agents-private-values.sopsFile = config.oruc.secretFiles."agents.yaml";
    install-reports-app-id = {
      sopsFile = config.oruc.secretFiles."install-reports.yaml";
      key = "app_id";
    };
    install-reports-key = {
      sopsFile = config.oruc.secretFiles."install-reports-private-key.yaml";
      key = "private_key";
    };
  };

  oruc.autoUpgrade.issueReports = true;
}
