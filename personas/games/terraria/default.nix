{ ... }:
{
  hl1-io.backup.paths = [
    "/etc/terraria"
  ];

  hl1-io.ingress.requestedEntrypoints.terraria = {
    port = 7777;
    public = false;
  };

  hl1-io.consul.services."terraria" = {
    enable = true;
    label = "terraria";
    port = 20777;
    routerType = "tcp";
    entrypoint = "terraria";
  };

  systemd.tmpfiles.rules = [ "d /etc/terraria 0755 terraria terraria" ];

  services.terraria = {
    enable = true;
    port = 20777;
    openFirewall = true;
    autoCreatedWorldSize = "large";
    secure = true;
    worldPath = /etc/terraria/multi.wrld;
  };
}
