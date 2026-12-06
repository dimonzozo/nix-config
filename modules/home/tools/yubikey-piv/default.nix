{
  config,
  lib,
  namespace,
  internal,
  pkgs,
  ...
}:
with lib;
with internal;
let
  cfg = config.${namespace}.tools.yubikey-piv;

  provider = "${pkgs.yubico-piv-tool}/lib/libykcs11${pkgs.stdenv.hostPlatform.extensions.sharedLibrary}";
  sshAdd = getExe' config.services.ssh-agent.package "ssh-add";
in
{
  options.${namespace}.tools.yubikey-piv = with types; {
    enable = mkBoolOpt false "YubiKey PIV keys in ssh-agent through PKCS#11";
  };

  config = mkIf cfg.enable {
    home.packages = [ pkgs.yubico-piv-tool ];

    # ssh-agent only loads PKCS#11 libraries from an allowlist, which defaults
    # to /usr/lib and /usr/local/lib.
    services.ssh-agent.pkcs11Whitelist = [ "${pkgs.yubico-piv-tool}/lib/*" ];

    programs.fish.functions.ssh-piv = {
      description = "Load the PIV keys of the plugged-in YubiKey into ssh-agent";
      body = ''
        # Drop the keys of a previously plugged-in YubiKey first.
        ${sshAdd} -e ${provider} >/dev/null 2>&1
        ${sshAdd} -s ${provider}
      '';
    };
  };
}
