{ lib, ... }:

# https://github.com/nix-community/home-manager/blob/master/modules/programs/ssh.nix
# Host-specific entries belong in the consumer's configuration via
# `programs.ssh.settings.<host>`.
{
  programs.ssh.enable = true;
  programs.ssh.enableDefaultConfig = false;
  programs.ssh.settings."*" = lib.mapAttrs (_: lib.mkDefault) {
    AddKeysToAgent = "yes";
    Compression = "no";
    ControlMaster = "no";
    ControlPath = "~/.ssh/master-%r@%n:%p";
    ControlPersist = "no";
    ForwardAgent = "no";
    HashKnownHosts = "no";
    ServerAliveCountMax = "3";
    ServerAliveInterval = "0";
    UserKnownHostsFile = "~/.ssh/known_hosts";
  };
}
