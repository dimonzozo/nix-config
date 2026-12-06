{
  inputs,
  config,
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  # Members of the ZFS mirror, in order: the first carries /boot, the second
  # /boot2. With a single entry the pool is a plain single-disk pool, which
  # is how the cutover starts; the second disk comes back after `zpool attach`.
  disks = [
    "/dev/nvme0n1"
    "/dev/nvme1n1"
  ];

  pool = "rpool";

  espMountpoint = i: if i == 0 then "/boot" else "/boot${toString (i + 1)}";

  # 64 GiB of RAM; leave the rest to the VMs and services.
  arcMaxGiB = 16;
in
{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
    inputs.disko.nixosModules.disko
  ];

  boot = {
    initrd = {
      availableKernelModules = [
        "xhci_pci"
        "ahci"
        "nvme"
        "usbhid"
        "usb_storage"
        "uas"
        "sd_mod"
      ];
      kernelModules = [ ];
    };

    kernelModules = [ "kvm-intel" ];
    # ZFS is an out-of-tree module: stay on an LTS kernel it supports.
    kernelPackages = pkgs.linuxPackages_6_12;
    kernelParams = [ "zfs.zfs_arc_max=${toString (arcMaxGiB * 1024 * 1024 * 1024)}" ];
    extraModulePackages = [ ];
    supportedFilesystems.zfs = true;
    # Never force-import: the pool must have been exported cleanly (or last
    # used by this hostId). After an install, run `zpool export -a`.
    zfs.forceImportRoot = false;

    loader = {
      timeout = 1;
      # Nothing is registered in NVRAM: every ESP gets EFI/BOOT/BOOTX64.EFI,
      # which the firmware boots from whichever disk is present.
      efi.canTouchEfiVariables = false;

      grub = {
        enable = true;
        efiSupport = true;
        efiInstallAsRemovable = true;
        configurationLimit = 30;
        # GRUB, its config, kernels and initrds are written to every ESP on
        # each rebuild.
        mirroredBoots = lib.imap0 (i: _: {
          path = espMountpoint i;
          devices = [ "nodev" ];
        }) disks;
      };
    };
  };

  # Interface, VLAN and address layout lives in the private flake:
  # inputs.nix-private.nixosModules.lyria-network (imported from default.nix).
  systemd.network = {
    enable = true;
    wait-online.enable = false;
  };

  networking.useDHCP = false;
  networking.useNetworkd = true;

  # Required by ZFS; ties the pool to this machine.
  networking.hostId = "3d050ed9";

  services.zfs = {
    autoScrub.enable = true;
    trim.enable = true;
  };

  disko.devices = {
    disk = lib.listToAttrs (
      lib.imap0 (i: device: {
        name = "nvme${toString i}";
        value = {
          type = "disk";
          inherit device;
          content = {
            type = "gpt";
            partitions = {
              boot = {
                size = "1G";
                type = "EF00";
                content = {
                  type = "filesystem";
                  format = "vfat";
                  mountpoint = espMountpoint i;
                  # nofail: the machine has to come up with either disk gone.
                  mountOptions = [
                    "umask=0077"
                    "nofail"
                    "x-systemd.device-timeout=10"
                  ];
                };
              };
              zfs = {
                size = "100%";
                content = {
                  type = "zfs";
                  inherit pool;
                };
              };
            };
          };
        };
      }) disks
    );

    zpool.${pool} = {
      type = "zpool";
      mode = if lib.length disks > 1 then "mirror" else "";
      options = {
        ashift = "12";
        autotrim = "on";
      };
      rootFsOptions = {
        mountpoint = "none";
        canmount = "off";
        compression = "zstd";
        acltype = "posixacl";
        xattr = "sa";
        atime = "off";
      };

      # Mounted through fstab (legacy), so neededForBoot and the
      # impermanence bind mounts order exactly as they did on btrfs.
      datasets = {
        "home" = {
          type = "zfs_fs";
          options.mountpoint = "legacy";
          mountpoint = "/home";
        };
        "nix" = {
          type = "zfs_fs";
          options.mountpoint = "legacy";
          mountpoint = "/nix";
        };
        "persist" = {
          type = "zfs_fs";
          options.mountpoint = "legacy";
          mountpoint = "/persist";
        };
        "log" = {
          type = "zfs_fs";
          options.mountpoint = "legacy";
          mountpoint = "/var/log";
        };
      };
    };
  };

  systemd.tmpfiles.rules = [
    "d /mnt/external 0755 root root"
  ];

  fileSystems."/" = {
    device = "none";
    fsType = "tmpfs";
    options = [
      "defaults"
      "size=25%"
      "mode=755"
    ];
  };
  fileSystems."/mnt/external" = {
    device = "/dev/disk/by-partuuid/e19d5735-91b1-e244-b4b0-83d4b8014866";
    fsType = "btrfs";
    options = [
      "defaults"
      "nofail"
      "x-systemd.device-timeout=10"
      "x-systemd.automount"
      "compress=zstd"
      "noatime"
      "space_cache=v2"
      "autodefrag"
    ];
  };
  fileSystems."/persist".neededForBoot = true;
  fileSystems."/var/log".neededForBoot = true;

  environment.systemPackages = with pkgs; [
    btrfs-progs # /mnt/external
    jellyfin-ffmpeg
    libva-utils
    virtiofsd
  ];

  # Fixes an issue that normally causes nixos-rebuild to fail.
  # https://github.com/NixOS/nixpkgs/issues/180175
  systemd.services.NetworkManager-wait-online.enable = false;

  systemd.services.ethtool-settings = {
    description = "Configure ethtool options";
    after = [ "NetworkManager.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.ethtool ];
    script = ''
      ethtool -K eno1 tso off gso off
    '';
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
  };

  services.smartd.enable = true;

  services.udev.extraRules = ''
    KERNEL=="renderD128", GROUP="video", MODE="0660"
    KERNEL=="card0", GROUP="video", MODE="0660"
  '';

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

  hardware = {
    cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

    graphics = {
      enable = true;
      extraPackages = with pkgs; [
        # Intel's media driver for hardware video acceleration
        intel-media-driver
        # OpenCL runtime for Intel GPUs
        intel-compute-runtime
        # VA-API (Video Acceleration API) drivers
        intel-vaapi-driver
        libva-vdpau-driver
        libvdpau-va-gl
      ];
    };
  };
}
