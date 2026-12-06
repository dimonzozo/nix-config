{ inputs, ... }:
{
  internal = {
    user = {
      enable = true;
      name = "dima";
      fullName = "Dmitrii Miaskovskii";
      email = inputs.nix-private.lib.emails.work;
    };

    cli-apps = {
      fish.enable = true;
      helix.enable = true;
      tmux.enable = true;
      home-manager.enable = true;
      default-editor.editor = "hx";
    };

    desktop.macos.enable = true;

    tools = {
      git.enable = true;
      common.enable = true;
    };
  };

  home.sessionPath = [ "$HOME/bin" ];

  home.stateVersion = "24.11";
}
