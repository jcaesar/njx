# This is based on a mix of
# - https://gitlab.com/K900/nix/-/blob/fa6dd56dda3582e4c69f95c63986a2c92ada5734/shared/platform/bpi-r4.nix
# - https://github.com/nakato/nixos-sbc/blob/816476f7c151d6170c74d655759f77641411372a/modules/boards/bananapi/bpir4/sd-image-mt7988.nix
# The former wants to install uboot to spi and then boot like it's just any other efi. Neat, but I never managed to get that to work (It's described at https://github.com/nim65s/dotfiles/tree/374ca7d361cc1aa2ba4f2e5bc47c58c83b15f672/machines/bpi-r4 but the SPI is split into two parts when I look at it and the uboot image won't fit.)
# The latter is out of date, doesn't build on master, and the resulting sd image doesn't boot even with an old commit
# Personally, I prefer the "create an sd card once, it boots" thing. I know it's at odds with the "treat u-boot as firmware, like efi on x86" stance.
# In the off case I do want nvme, I can just move the root partition later.
{
  pkgs,
  config,
  lib,
  ...
}: let
  pkgsCross = config.system.build.argsCross.x86_64-linux.pkgs;
  pkgsBuild = pkgsCross.pkgsBuildBuild;

  tfA = let
    f = {
      bootDevice ? "sdmmc",
    }: let
      uboot = pkgsCross.buildUBoot {
        src = pkgs.fetchFromGitHub {
          owner = "K900";
          repo = "u-boot";
          # ref = "refs/heads/2026.07-bpi-r4";
          rev = "64203d2b0099aa6f18ab98ad7aeadd91a65202e8";
          hash = "sha256-zsbjJaTTLnreAR1/F2HK+/CFWAIZQskqP6MQs2Yt3Ag=";
          # these were produced from git clone + git archive + nix flake prefetch
          # should be correct when there's no submodule
        };
        version = "2026.07-bpi-r4";
        defconfig = "mt7988a_bananapi_bpi-r4-bootstd_defconfig";
        filesToInstall = ["u-boot.bin"];
        extraConfig = ''
          CONFIG_AUTOBOOT=y
          CONFIG_BOOTDELAY=1
          CONFIG_USE_BOOTCOMMAND=y
          CONFIG_BOOTSTD_DEFAULTS=y
          CONFIG_BOOTSTD_FULL=y
          CONFIG_CMD_BOOTFLOW_FULL=y
          CONFIG_BOOTCOMMAND="bootflow scan -lb"
          CONFIG_ENV_IS_NOWHERE=y
        '';
        postConfigure = ''
          sed -ri '/PXE|BOOTP/ d' .config
        '';
      };
      build = pkgsCross.buildArmTrustedFirmware {
        platform = "mt7988";
        extraMakeFlags = [
          "BL33=${uboot}/u-boot.bin" # FIP-ify our uboot
          "BOOT_DEVICE=${bootDevice}" # boot from SD
          "DRAM_USE_COMB=1" # you're supposed to use this one, sayeth mediatek
          "DDR4_4BG_MODE=0" # disable large RAM support, for some reason this breaks things
          "USE_MKIMAGE=1" # use uboot mkimage instead of vendor mtk tool
          "bl2"
          "fip"
        ];
        filesToInstall = [
          "build/mt7988/release/bl2.img"
          "build/mt7988/release/fip.bin"
        ];
      };
      patched = build.overrideAttrs (old: {
        src = pkgs.fetchFromGitHub {
          owner = "mtk-openwrt";
          repo = "arm-trusted-firmware";
          rev = "476cf6629f7675c9857b59458851dda64de88343";
          hash = "sha256-YYDu8seFAgpiO0NHIJ2xXmaSETJx0AB8F5jbC8fN52s=";
        };
        nativeBuildInputs =
          old.nativeBuildInputs
          ++ (with pkgs.pkgsBuildBuild; [
            dtc
            openssl
            ubootTools
            which
          ]);
      });
    in
      patched;
  in
    lib.makeOverridable f {};

  kernel = pkgsCross.buildLinux {
    version = "7.4.0-rc7";
    modDirVersion = "7.4.0";
    src = pkgs.fetchFromGitHub {
      owner = "K900";
      repo = "linux";
      # ref = "refs/heads/bpi-r4-74";
      rev = "06ba162384dac5ff7ff08f2cd62457eb32178304";
      hash = "sha256-VpgRghv8gA4jRxaetpRPz5ZcdYNdeGD8wR/gW6HN7RI=";
    };
    kernelPatches = [
     {
        name = "fix-build-with-phylink-builtin";
        patch = null;
        structuredExtraConfig = {
          FWNODE_PCS = lib.kernel.yes;
          PCS_MTK_USXGMII = lib.kernel.yes;
        };
      }
      {
        name = "enable-testmode";
        patch = null;
        structuredExtraConfig.NL80211_TESTMODE = lib.kernel.yes;
      }
    ];
  };

  nixos-sbc = fetchTree {
    type = "github";
    owner = "nakato";
    repo = "nixos-sbc";
    rev = "816476f7c151d6170c74d655759f77641411372a";
  };

  update-firmware-sd = pkgs.writeShellScriptBin "njx-write-uboot-sd" ''
    set -e
    dd conv=notrunc if=${config.system.build.tfa}/bl2.img of=/dev/disk/by-partlabel/bl2
    dd conv=notrunc if=${config.system.build.tfa}/fip.bin of=/dev/disk/by-partlabel/fip
  '';
  update-firmware-spi = let
    tfa = config.system.build.tfa.override {bootDevice = "spim-nand";};
  in
    pkgs.writeShellScriptBin "njx-write-uboot-spi" ''
      set -e
      f=$(mktemp)
      trap 'rm "$f"' exit
      dd conv=notrunc if=${tfa}/bl2.img of=$f
      dd conv=notrunc if=${tfa}/fip.bin of=$f bs=512 seek=$((0x580000 / 512))
      dd conv=notrunk if=$f of=/dev/mtdblock0
    '';
in {
  nixpkgs.system = "aarch64-linux";

  system.boot.loader.kernelFile = "Image";
  boot = {
    kernelPackages = pkgsCross.linuxPackagesFor kernel;
    kernelParams = ["clk_ignore_unused" "cma=256M" "mt7996e.wed_enable=1"];
    consoleLogLevel = 7;

    initrd.kernelModules = [
      "mmc_block"
      "pcie-mediatek-gen3"
      "mii"
    ];
    initrd.availableKernelModules = ["nvme" "mtk_eth" "mt7530_mmio" "tag_mtk" "nls_cp437" "nls_iso8859_1"]; # insufficient for networking, but I'll figure that out later

    loader = {
      grub.enable = false;
      systemd-boot.enable = false;
      generic-extlinux-compatible.enable = true;
    };

    extraModprobeConfig = ''
      softdep sfp pre: pcs_mtk_usxgmii pcs_mtk_lynxi mtk_eth
    '';
  };
  njx.leakrets = true;

  hardware = {
    firmware = [pkgs.linux-firmware];
    deviceTree.filter = "mt7988a-bananapi-bpi-r4.dtb";
    deviceTree.overlays = lib.singleton {
      name = "bpi-r4-emmc";
      dtsFile = "${nixos-sbc}/modules/boards/bananapi/bpir4/mt7988a-bananapi-bpi-r4-sd.dts";
      # depending on how you set the dip switches, the internal emmc or the sd card appears at the hardware address, and you can't have both (I think. dipswitchdipshit)
      # anyway, make sure this is the dts for the sd card. the k900 one has the emmc one.
    };
  };

  fileSystems."/" = {
    fsType = "btrfs";
    device = "/dev/mapper/sdnixroot";
    options = ["discard" "compress=zstd:12"];
  };
  fileSystems."/boot" = {
    fsType = "vfat";
    device = "/dev/disk/by-label/sdnixboot";
  };
  njx.protect-boot = true;
  boot.initrd.luks.devices.sdnixroot = {
    device = "/dev/disk/by-label/sdnixcrypt";
    allowDiscards = true;
  };

  systemd.network.links = lib.genAttrs ["end0" "end1" "end2"] (ifc: {
    matchConfig.Name = ifc;
    linkConfig.TransmitChecksumOffload = false;
    linkConfig.GenericReceiveOffload = false;
  });

  environment.systemPackages = [update-firmware-sd update-firmware-spi];
  system.build.tfa = tfA;
  system.build.formatSd = pkgsBuild.writeShellApplication {
    name = "format-bpir4-sd";
    runtimeInputs = with pkgsBuild; [coreutils btrfs-progs cryptsetup gptfdisk e2fsprogs util-linux nix coreutils dosfstools systemd shadow];
    inheritPath = false;
    text = ''
      dst="''${1?Specify target mmcblk as first argument}"
      mnt="''${2?Specify root mount target as second argument}"
      bl2="$(uuidgen)"
      fip="$(uuidgen)"
      boot="$(uuidgen)"
      root="$(uuidgen)"
      bpu=/dev/disk/by-partuuid
      chroot=${lib.getExe' pkgs.coreutils "chroot"}
      emu=${pkgs.stdenv.hostPlatform.emulator pkgsBuild}
      sys=/nix/var/nix/profiles/system
      export LC_ALL=C.UTF-8
      set -x
      sgdisk --clear --zap-all "$dst" || true
      dd if=/dev/zero of="$dst" bs=4M count=5
      # wat's a disco?
      sgdisk --set-alignment=2 \
        -n 1:34:+500k -c 1:bl2 -A 1:set:2:1 -u 1:"$bl2" \
        -n 2::+2M -c 2:fip -u 2:"$fip" \
        -n 5:4M:699M -c 5:boot -A 5:set:2 -u 5:"$boot" \
        -n 6:700M: -c 6:root -u 6:"$root" \
        "$dst"
      udevadm settle
      if ! test -e "$bpu/$root"; then
        echo Creating paritions succeded but the kernel doesn\'t show them.
        echo If you losetup\'d this, pass -P
        exit 1
      fi
      bl2="$(realpath "$bpu/$bl2")"
      fip="$(realpath "$bpu/$fip")"
      boot="$(realpath "$bpu/$boot")"
      root="$(realpath "$bpu/$root")"
      dd conv=notrunc if=${config.system.build.tfa}/bl2.img of="$bl2"
      dd conv=notrunc if=${config.system.build.tfa}/fip.bin of="$fip"
      cryptsetup luksFormat "$root" --label sdnixcrypt --verify-passphrase \
      || echo Did not luksFormat - will try to open it anyway, maybe it already exists
      cryptsetup luksOpen "$root" sdnixroot --allow-discards
      mkfs.btrfs /dev/mapper/sdnixroot \
      || echo Making btrfs failed, likely because luksFormat was skipped and it already exist. Continuing.
      mount /dev/mapper/sdnixroot "$mnt" -ocompress=zstd:19,discard
      mkdir -p "$mnt"/boot
      mkfs.fat -F32 -nsdnixboot "$boot"
      mount "$boot" "$mnt"/boot
      nix-env --extra-substituters auto?trusted=1 --store "$mnt" -p "$mnt/$sys" --set ${config.system.build.toplevel}
      # shellcheck disable=SC2174
      mkdir -p -m755 "$mnt"/etc
      $emu $chroot "$mnt" "$sys"/activate # creates os-release and other stuff that the bootloader installer requires
      $emu $chroot "$mnt" "$sys"/sw/bin/passwd root
      $emu $chroot "$mnt" "$sys"/bin/switch-to-configuration boot
      umount -R "$mnt"
      cryptsetup luksClose /dev/mapper/sdnixroot
    '';
  };
}
