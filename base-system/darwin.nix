{ config, pkgs, ... }:
{
  fonts.packages = with pkgs.nerd-fonts; [ hack ];
  users.users."${config.hl1-io.profile.username}" = {
    uid = 501;
    home = "/Users/${config.hl1-io.profile.username}";
    shell = pkgs.fish;
  };
  users.users.root.home = "/var/root";
  users.knownUsers = [ "${config.hl1-io.profile.username}" ];
}
