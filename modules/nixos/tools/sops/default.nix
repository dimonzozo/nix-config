{
  config,
  lib,
  internal,
  namespace,
  inputs,
  ...
}:
with lib;
with internal;
let
  cfg = config.${namespace}.tools.sops;
in
{
  options.${namespace}.tools.sops = with types; {
    enable = mkBoolOpt false "Whether or not to enable sops-nix.";
  };

  config = mkIf cfg.enable {
    sops = {
      age = {
        sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
      };
      # The sops files and their recipients live in the private flake. Keep
      # this inside the mkIf: hosts without sops must not need that input.
      defaultSopsFile = inputs.nix-private.lib.sopsFiles.hosts;

      secrets.users_dima_hashed_password.neededForUsers = true;
    };
  };
}
