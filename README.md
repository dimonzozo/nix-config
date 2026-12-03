# nix-config

A [Nix flake](https://zero-to-nix.com/concepts/flakes) that configures my machines: NixOS hosts
(x86_64 and Apple Silicon) and Home Manager environments on macOS.

It is not a drop-in configuration for someone else's computer. It might be useful as a reference
for a small, hand-rolled flake layout that does not depend on a framework library.

## Design

The whole wiring lives in two files:

* `flake.nix` declares inputs and lists the hosts.
* `lib/internal.nix` provides `mkNixosSystem` and `mkHomeConfiguration`, plus a few helpers
  (`mkOpt`, `mkBoolOpt`, `mkNginxProxyPass`).

`mkNixosSystem { hostname; system; hmUsername; }` assembles a NixOS system from:

1. every `modules/nixos/**/default.nix` (auto-discovered, always imported, each guarded by its own
   `enable` option);
2. Home Manager as a NixOS module, loading every `modules/home/**/default.nix` and
   `homes/<system>/<user>@<host>/default.nix` for `hmUsername`;
3. `systems/<system>/<host>/default.nix` (the host itself, usually importing `hardware.nix`);
4. a small core: hostname, `allowUnfree`, the microvm overlay.

`mkHomeConfiguration { username; hostname; system; }` does the same for standalone Home Manager
(macOS), loading `modules/home/**` and `homes/<system>/<user>@<host>`.

All custom options live under the `internal` namespace, for example `internal.desktop.plasma.enable`
or `internal.tools.sops.enable`. A host is mostly a list of such switches plus host-specific
services. The module argument `namespace` is always `"internal"`; modules use it so the prefix is
defined in one place.

### Public and private split

Anything that describes my network or self-hosted services lives in a separate private flake,
consumed as the `nix-private` input (`git+ssh://git@github.com/dimonzozo/nix-config-private`).
It exports plain NixOS modules (`acme`, `lyria-network`, `smart-home`, `vault`, `mvm-gateway`,
`mvm-lasuite-meet`) which a host imports explicitly, see `systems/x86_64-linux/lyria/default.nix`.
Interface names, VLANs and addresses of the home network live there too.

The sops-encrypted files and their recipient list (`.sops.yaml`) live in the private flake as well.
This repo only carries the mechanism: the sops-nix modules, the age key locations and the
`internal.tools.sops.enable` switch, which point sops-nix at the paths the private flake exports as
`lib.sopsFiles` (see "Secrets"). A host that neither enables sops nor imports a private module
evaluates without access to the private repo.
To work on the private repo locally, switch the input to the commented-out `git+file://` URL.

## Layout

```
flake.nix                 inputs and host list
lib/internal.nix          mkNixosSystem, mkHomeConfiguration, option helpers

systems/<system>/<host>/  NixOS hosts: default.nix (services, switches) + hardware.nix
homes/<system>/<user>@<host>/default.nix
                          per-host Home Manager switches

scripts/                  bootstrap-persist.sh (new-host /persist preparation)

modules/nixos/            NixOS modules, all under internal.*
  apps/                   1password, firefox, steam, virtualbox
  desktop/                plasma, niri
  disko/                  the standard laptop disk layout (LUKS -> LVM -> btrfs subvolumes)
  hardware/               audio (pipewire)
  impermanence/           tmpfs root + persisted paths per host (hosts/<host>.nix)
  monitoring/             prometheus, node exporter, grafana
  nix/                    nix settings, lix, trusted users
  security/               gpg, keyring, privileges (sudo/doas), tpm2
  services/               printing, vnc, ssh (empty placeholder)
  system/                 env, locale, time, xkb
  tools/                  git, go, llm, sops
  user/                   the primary user account
  virtualization/         qemu, docker, podman, libvirt, vswitch

modules/home/             Home Manager modules, all under internal.*
  cli-apps/               fish (+ passage-otp), helix, tmux, zellij, lazygit
  desktop/                firefox, mpv, qutebrowser, plasma, theme, iwgtk, macos defaults
  tools/                  common (package suites), git, kitty, sops
  user/                   username and home directory

shells/                   dev shells, exported as devShells (kernel-build, kernel-dev, verilog-sim)
```

## Hosts

| Host           | System         | What it is                                                                  |
|----------------|----------------|-----------------------------------------------------------------------------|
| `lyria`        | x86_64-linux   | Home server. ZFS mirror via disko, GRUB on both ESPs, impermanence, microvm host, restic, private smart-home/acme modules |
| `lyria-testvm` | x86_64-linux   | QEMU twin of lyria for testing the disko layout and impermanence            |
| `bootstrap-testvm` | x86_64-linux | QEMU host for rehearsing the staged new-host install end to end         |
| `toussaint`    | x86_64-linux   | Framework 13 (AMD) laptop. LUKS unlocked via TPM2 + PIN, Plasma, impermanence |
| `vizima`       | aarch64-linux  | Apple Silicon Mac running NixOS via nixos-apple-silicon, LUKS, Plasma. Peripheral firmware is read from `/boot/asahi`, never committed |
| `vizima`       | aarch64-darwin | The same Mac on the macOS side, Home Manager only                           |
| `cintra`       | aarch64-darwin | Work Mac, Home Manager only                                                 |
| `pine`         | aarch64-linux  | Parallels VM                                                                |

Linux hosts use `nixosConfigurations.<host>`. macOS hosts use `homeConfigurations."<user>@<host>"`.
nix-darwin is not used.

## Day to day

Fish defines `sw` for the common case:

```bash
sw                      # Linux:  nh os switch ~/.config/nix-config
sw                      # macOS:  nh home switch ~/.config/nix-config
```

Equivalent plain commands:

```bash
sudo nixos-rebuild switch --flake ~/.config/nix-config#<host>
home-manager switch -b backup --flake ~/.config/nix-config#<user>@<host>
nix flake update        # bump all inputs
nix flake update nix-private
nix develop .#kernel-dev   # also: kernel-build, verilog-sim
```

## Bootstrapping a machine

### NixOS

The install is staged on purpose: the machine first comes up as an ordinary mutable system from
the btrfs `root` subvolume, accumulates its state and keys, and only then flips to sops + tmpfs
root. The host is assumed to be already declared in the repo (see "Adding a host") with
`tools.sops.enable` and `impermanence.enable` still commented out and `users.mutableUsers = true`.

Stage one, from the installer ISO:

1. Get online. Wired just works; for WiFi use `nmtui` (graphical ISO) or `wpa_cli` (minimal ISO).
2. `git clone https://github.com/dimonzozo/nix-config` (https: the installer has no ssh keys).
3. Partition from the host's disko declaration (`internal.disko.laptop` in its `hardware.nix`,
   `disko.devices` for lyria):

   ```bash
   sudo nix run github:nix-community/disko/latest -- --mode destroy,format,mount --flake .#<host>
   ```

   It prompts for the LUKS passphrase and leaves everything mounted under `/mnt`.
4. `sudo nixos-install --flake .#<host>`, set the root password when asked. Optionally copy the
   clone to `/mnt/home/<user>/.config/nix-config` so the post-reboot clone becomes a `git pull`.
5. Reboot into stage one: btrfs root, no secrets, no persistence. Log in with
   `internal.user.initialPassword` and rotate it with `passwd`.

Stage two, on the running system:

6. Get online again - this time through the final stack (`iwctl station wlan0 connect <ssid>`);
   the PSK lands in `/var/lib/iwd`, which is on the persist list.
7. Clone (or pull) the repo to `~/.config/nix-config` and do the first rebuild from it:
   `sudo nixos-rebuild switch --flake ~/.config/nix-config#<host>`. From here on `sw` works.
8. `sudo ./scripts/bootstrap-persist.sh` - derives the persist layout from the host's
   `environment.persistence` declaration, copies current state and generates SSH host keys into
   `/persist/system`, and prints the host age recipient.
9. Generate the user key: `age-keygen -o ~/.config/sops/age/keys.txt`.
10. On a trusted machine, in the private repo: add both keys to `.sops.yaml`, `sops updatekeys`
    both secrets files, commit, push. Then `nix flake update nix-private` here, commit, push.
11. The final run: pull, enable `tools.sops` (system and home) and `impermanence` for the host,
    then

    ```bash
    sudo nixos-rebuild boot --flake ~/.config/nix-config#<host>   # boot, not switch
    reboot
    ```

    First boot lands on tmpfs `/` with declarative passwords (`users.mutableUsers` is forced off
    by the impermanence host file). Verify with `findmnt /`.

Rollback at any stage: boot the previous generation - it mounts the btrfs `root` subvolume again.
Everything that must survive a reboot is listed in `modules/nixos/impermanence/hosts/<host>.nix`;
the persistence bind mounts are live from the first rebuild (by design - state accumulates while
still on btrfs root), the enable flag only arms the tmpfs root. The whole flow can be rehearsed
end to end in a VM against the `bootstrap-testvm` host.

### macOS

```bash
HOSTNAME=cintra
sudo scutil --set HostName "$HOSTNAME"
sudo scutil --set LocalHostName "$HOSTNAME"
sudo scutil --set ComputerName "$HOSTNAME"

xcode-select --install
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install

git clone git@github.com:dimonzozo/nix-config ~/.config/nix-config
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt        # or: nix shell nixpkgs#age --command ...
# add the public key to .sops.yaml in the private repo, rekey (see Secrets)
nix run home-manager -- switch -b backup --flake ~/.config/nix-config#dima@$HOSTNAME
```

## Adding a host

1. `systems/<system>/<host>/default.nix` and `hardware.nix`. Copy the closest existing host.
2. `homes/<system>/<user>@<host>/default.nix`.
3. Add the host to `flake.nix` under `nixosConfigurations` (or `homeConfigurations` for macOS).
4. If impermanence is on: `modules/nixos/impermanence/hosts/<host>.nix`. The module asserts that
   a file exists for the hostname.
5. Secrets: in the private repo, add the host and user age keys to `.sops.yaml` and run
   `sops updatekeys` on both sops files; then `nix flake update nix-private` here.
6. Private modules: import what the host needs from `inputs.nix-private.nixosModules.*`.

## Adding a module

Drop a `default.nix` under `modules/nixos/<group>/<name>/` or `modules/home/<group>/<name>/`.
It is imported automatically. Follow the existing shape:

```nix
{ config, lib, internal, namespace, pkgs, ... }:
with lib;
with internal;
let
  cfg = config.${namespace}.group.name;
in
{
  options.${namespace}.group.name = {
    enable = mkBoolOpt false "What this enables.";
  };

  config = mkIf cfg.enable {
    # ...
  };
}
```

Everything must be behind `enable` because every module is loaded on every host.

## Secrets

Secrets are managed with [sops-nix](https://github.com/Mic92/sops-nix) and age. The encrypted
files and `.sops.yaml` are kept in the private flake, which exports their paths as
`lib.sopsFiles`; nothing encrypted is committed here. There are two files:

* the hosts file, decrypted by the host at boot using the age key derived from its SSH host key.
  Holds the user's hashed password and credentials consumed by private modules.
* the user file, decrypted by the user with `~/.config/sops/age/keys.txt`. Holds the SSH client
  config, atuin sync key and private fish aliases, which sops-nix places into the home directory
  on activation.

What stays here is the wiring. `modules/nixos/tools/sops` and `modules/home/tools/sops` set the key
locations and the default file; the first also declares the user password secret, and
`modules/home/cli-apps/fish` declares the three user secrets. Every other secret is declared by
the private module that uses it.

Recipients are listed in the private repo's `.sops.yaml`. The comment block at the top of that file
has the exact commands for editing and rekeying; run them from inside that repo. The public keys
to add there come from:

```bash
# host key (run on the host)
nix shell nixpkgs#ssh-to-age --command \
  ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub          # on impermanence hosts: /persist/system/etc/ssh/...

# user key
age-keygen -y ~/.config/sops/age/keys.txt
```

After any change to the secrets or recipients, `nix flake update nix-private` here and rebuild.

Never commit a sops file or `.sops.yaml` to this repo.

## Inspirations

* [Wimpy's NixOS, nix-darwin & Home Manager Configurations](https://github.com/wimpysworld/nix-config)
* [Plus Ultra](https://github.com/jakehamilton/config) and its `snowfall-lib`, which this repo used to be built on

## Resources

* [Nix Installer](https://github.com/DeterminateSystems/nix-installer)
* [Home Manager options](https://home-manager-options.extranix.com)
* [nixos-apple-silicon](https://github.com/nix-community/nixos-apple-silicon)
* [impermanence](https://github.com/nix-community/impermanence)
* [disko](https://github.com/nix-community/disko)

## License

Apache 2.0, see `LICENSE`.
