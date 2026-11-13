{
  hlib,
  config,
  lib,
  ...
}:
{
  options.hl1-io.automoton.smtpPasswordSecret = lib.mkOption {
    type = lib.types.str;
    default = "mailbox/noreply@${config.hl1-io.domains.primary}";
    description = "Password-store path holding the SMTP password n8n uses to send mail";
  };

  config = {
    hl1-io.consul.services."n8n" = {
      enable = true;
      label = "N8N Automation Engine";
      port = 5678;
      subdomain = "n8n";
    };

    services.n8n = {
      enable = true;
      openFirewall = true;
    };
    systemd.services.n8n.serviceConfig = {
      LoadCredential = "smtp-pass:/run/keys/n8n-smtp-pass";
      Environment = "N8N_SMTP_PASS_FILE=%d/smtp-pass";
    };

    systemd.services.n8n.environment = {
      WEBHOOK_URL = "https://n8n.${config.hl1-io.domains.primary}/";
      N8N_PERSONALIZATION_ENABLED = "false";
      N8N_DIAGNOSTICS_ENABLED = "false";
      N8N_HIRING_BANNER_ENABLED = "false";
      N8N_EMAIL_MODE = "smtp";
      N8N_SMTP_HOST = "smtp.${config.hl1-io.domains.primary}";
      N8N_SMTP_USER = "noreply@${config.hl1-io.domains.primary}";
      N8N_SMTP_SENDER = "HL1 N8N <noreply@${config.hl1-io.domains.primary}>";

      # TODO: https://docs.n8n.io/hosting/configuration/environment-variables/external-data-storage/
    };
    deployment.keys."n8n-smtp-pass" = {
      user = "nobody";
      group = "nobody";
      permissions = "0444";
      keyCommand = hlib.readPass config.hl1-io.automoton.smtpPasswordSecret;
    };
  };
}
