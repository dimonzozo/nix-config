{
  lib,
  osConfig ? { },
  ...
}:
{
  home.stateVersion = lib.mkDefault (osConfig.system.stateVersion or "24.11");

  # Export XDG_*_HOME and make home-manager modules use the XDG base directories
  # on macOS too (otherwise some, e.g. lazygit, write to ~/Library/Application Support).
  xdg.enable = true;
}
