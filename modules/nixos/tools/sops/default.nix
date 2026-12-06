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
        # A native post-quantum key (age-keygen -pq), not derived from the SSH
        # host key. Impermanence hosts override the path, because secrets
        # are decrypted before /var/lib is bind-mounted from /persist.
        keyFile = mkDefault "/var/lib/sops-nix/key.txt";
        sshKeyPaths = [ ];
      };
      # The sops files and their recipients live in the private flake. Keep
      # this inside the mkIf: hosts without sops must not need that input.
      defaultSopsFile = inputs.nix-private.lib.sopsFiles.hosts;

      secrets.users_dima_hashed_password.neededForUsers = true;
    };
  };
}
