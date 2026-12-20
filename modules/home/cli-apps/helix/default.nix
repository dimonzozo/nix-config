{
  config,
  inputs,
  internal,
  lib,
  namespace,
  pkgs,
  ...
}:
with lib;
with internal;
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
  cfg = config.${namespace}.cli-apps.helix;
  # verible: formatter + language server for (System)Verilog. Not in the binary
  # cache for aarch64-darwin, so the first switch builds it (bazel, a while).
  verible = pkgs.unstable.verible;
  # .sv -> "systemverilog", .v -> "verilog"; both get the same setup.
  hdl = name: {
    inherit name;
    indent = {
      tab-width = 4;
      unit = "    ";
    };
    language-servers = [ "verible-verilog-ls" ];
    formatter = {
      command = "${verible}/bin/verible-verilog-format";
      args = [
        "--indentation_spaces=4"
        "-"
      ];
    };
    auto-format = true;
  };
  # Set by the catppuccin port when theming is on; the mkDefault below is the
  # fallback (helix's bundled theme).
  inherit (config.programs.helix.settings) theme;
in
{
  imports = [ inputs.helix-plugins.homeManagerModules.default ];

  options.${namespace}.cli-apps.helix = {
    enable = mkEnableOption "Helix - a post-modern modal text editor";
  };

  config = mkIf cfg.enable {
    xdg.configFile."helix/init.scm".text = ''
      (require "yank-flash/yank-flash.scm")
      (require "smooth-scroll/smooth-scroll.scm")
      (require "scooter/scooter.scm")
      (require "sv-electric/sv-electric.scm")
    '';

    # Our own cog: SystemVerilog indentation that works on half-typed code.
    # See the header of sv-electric/sv-electric.scm.
    xdg.dataFile."steel/cogs/sv-electric".source = ./sv-electric;

    # yank-flash.hx generates this theme on first yank, but fails with ENOENT
    # because ~/.config/helix/themes/yank_flash/ doesn't exist. Ship it instead.
    xdg.configFile."helix/themes/yank_flash/${theme}__yank_flash.toml".text = ''
      inherits = "${theme}"

      "ui.selection" = { bg = "bg", modifiers = ["reversed"] }
      "ui.selection.primary" = { bg = "bg", modifiers = ["reversed"] }
    '';

    programs.helix = {
      enable = true;
      package = pkgs.unstable.steelix;
      plugins = with pkgs.helixPlugins; [
        yank-flash-hx # flash the yanked region
        smooth-scroll-hx # animated half-page/page scrolling
        scooter-hx # interactive project-wide search and replace (native lib)
      ];
      settings = {
        theme = mkDefault "catppuccin_mocha";
        editor = {
          shell = [
            "fish"
            "-c"
          ];
          mouse = true;
          true-color = true;
          auto-save = true;
          idle-timeout = 0;
          bufferline = "never";
          cursorline = true;
          line-number = "relative";
          trim-trailing-whitespace = true;
          end-of-line-diagnostics = "hint";
          rainbow-brackets = true;
          color-modes = true;
          indent-guides.render = true;
          # default-yank-register = "*";
          soft-wrap = {
            enable = true;
          };
          cursor-shape = {
            insert = "bar";
            normal = "block";
            select = "underline";
          };
          statusline = {
            separator = "│";
            left = [
              "mode"
              "spinner"
              "file-name"
              "read-only-indicator"
              "file-modification-indicator"
              "separator"
              "total-line-numbers"
              "separator"
              "spacer"
              "version-control"
            ];
            right = [
              "register"
              "spacer"
              "diagnostics"
              "separator"
              "selections"
              "separator"
              "position"
              "position-percentage"
              "spacer"
              "separator"
              "file-encoding"
              "file-line-ending"
              "separator"
              "file-type"
            ];
          };
          inline-diagnostics = {
            # other-lines = "error";
            cursor-line = "warning";
          };
          lsp = {
            display-messages = true;
            display-inlay-hints = false;
          };
          gutters = [
            "diagnostics"
            "line-numbers"
            "spacer"
            "diff"
          ];
        };
        keys.normal = {
          "C-d" = ":half-page-down-smooth";
          "C-u" = ":half-page-up-smooth";
          pageup = ":page-up-smooth";
          pagedown = ":page-down-smooth";
          space.E = "file_explorer_in_current_buffer_directory"; # upstream moved it to <space>.
          space.w = ":w";
          space.q = ":q";
          space.l = [
            ":write-all"
            ":sh kitty @ launch --no-response --cwd=current --type=overlay --copy-env lazygit"
            ":reload-all"
          ];
          space.z = [
            ":write-all"
            ":sh kitty @ launch --no-response --cwd=current --type=overlay --copy-env yazi"
            ":reload-all"
          ];
          space.n = [
            (
              if isDarwin then ":sh echo \"%{buffer_name}\" | pbcopy" else ":sh echo \"%{buffer_name}\" | wl-copy"
            )
          ];
          "C-e" = [
            ":sh rm -f /tmp/files2open"
            ":set mouse false"
            ":insert-output yazi \"%{buffer_name}\" --chooser-file=/tmp/files2open"
            ":redraw"
            ":set mouse true"
            ":open /tmp/files2open"
            "select_all"
            "split_selection_on_newline"
            "goto_file"
            ":buffer-close! /tmp/files2open"
          ];
        };
        keys.select = {
          space.E = "file_explorer_in_current_buffer_directory";
        };
        keys.insert = {
          "C-[" = "normal_mode";
        };
      };
      # Language-specific configurations
      languages = {
        language-server = {
          clangd = {
            command = "clangd";
            config = {
              compilationDatabase = "compile_commands_fixed.json";
            };
          };
          gopls = {
            command = "gopls";
            config = {
              # "diagnostics.disable" = [ "depguard" ];
            };
          };
          qmlls = {
            command = "qmlls";
            args = [ "-E" ];
          };
          verible-verilog-ls = {
            command = "${verible}/bin/verible-verilog-ls";
          };
        };

        language = [
          {
            name = "go";
            formatter = {
              command = pkgs.writeScript "go-formatter" ''
                #!${pkgs.bash}/bin/bash
                ${pkgs.gotools}/bin/goimports | \
                ${pkgs.gofumpt}/bin/gofumpt
              '';
            };
            language-servers = [ "gopls" ];
            auto-format = true;
          }
          {
            name = "rust";
            auto-format = true;
          }
          {
            name = "c";
            auto-format = true;
            language-servers = [ "clangd" ];
          }
          {
            name = "ruby";
            auto-format = true;
          }
          {
            name = "nix";
            auto-format = true;
            formatter.command = lib.getExe pkgs.nixfmt;
          }
          {
            name = "lua";
            auto-format = true;
          }
          {
            name = "html";
          }
          {
            name = "qml";
            language-servers = [ "qmlls" ];
          }
          (hdl "systemverilog")
          (hdl "verilog")
        ];
      };
    };
  };
}
