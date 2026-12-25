{
  pkgs,
  lib,
  flakes,
  config,
  ...
}: {
  nix.channel.enable = false;
  documentation.doc.enable = false; # TODO python doc failure workaround NixOS/nixpkgs#499166
  system.configurationRevision =
    flakes.self.rev or flakes.self.dirtyRev or "nogit";
  system.nixos.version = let
    r = flakes.self.shortRev or flakes.self.dirtyShortRev or "nogit";
  in "j_${r}_${flakes.self.lastModifiedDate}";

  nixpkgs.overlays = lib.attrValues flakes.njx.overlays;
  nix.settings.experimental-features = ["nix-command" "flakes"];
  nix.settings.keep-outputs = !config.njx.slim; # don't throw away build dependencies.
  programs.command-not-found.enable = false; # doesn't work anyway
  njx.source-flakes = lib.mkDefault true;
  njx.njx-cache = lib.mkDefault true;

  home-manager.sharedModules = [./home/generation-cleanup.nix ./home/nushell.nix];
  system.activationScripts.nochannels = ''
    rm -rf /nix/var/nix/profiles/per-user/root/channels /root/.nix-defexpr
  '';
  system.userActivationScripts.nochannels = ''
    (
      set -u
      rm -rf "$HOME/.nix-defexpr"
    )
  '';

  boot.loader = {
    systemd-boot = {
      enable = lib.mkDefault true;
      configurationLimit = 15;
      editor = false;
    };
    efi.canTouchEfiVariables = true;
  };
  time.timeZone = "Asia/Tokyo";
  i18n.defaultLocale = "en_US.UTF-8";
  services.smartd.enable = lib.mkDefault true;
  services.smartd.notifications.wall.enable = true;
  networking.networkmanager.enable = false;

  nix.settings.allowed-users = lib.pipe config.users.users [
    (lib.filterAttrs (_: v: v.isNormalUser))
    builtins.attrNames
    lib.mkDefault
  ];
  boot.extraModprobeConfig = let
    noload = mod: "install ${mod} ${pkgs.writeScript "noload-${mod}" ''
      #!${pkgs.runtimeShell} -eu
      ${lib.getExe' pkgs.systemd "systemd-cat"} -t modprobe-noload -p alert <<EoF
      Forbidden module load attempted: ${mod}
      EoF
      exit 1
    ''}";
  in ''
    # dirty frag
    ${noload "esp4"}
    ${noload "esp6"}
    ${noload "rxrpc"}
    # copy fail
    ${noload "algif_aead"}
  '';

  environment.systemPackages = with pkgs;
    [
      pv
      jq
      rq
      wget
      xh # "better" httpie
      screen
      lls # better ss -loptun
      nload
      ripgrep # better grep -R
      fd # better find
      htop # better top
      zenith-nvidia # combined htop/nload/iotop
      dust # better du
      iftop
      iotop
      smartmontools
      efibootmgr
      openssl
      nvd
      nix-diff
      miniserve # better python -m http.server
      inotify-tools
      tcpdump
      lshw
      cyme # better lsusb
      libtree # better ldd
      njx
      helix # better vim
      rsync # better scp
      wireguard-tools
    ]
    ++ (lib.optional config.services.pipewire.enable wiremix)
    ++ (lib.optional config.services.pulseaudio.enable pulsemixer);
  programs.tmux = {
    # better screen
    enable = true;
    extraConfig = builtins.readFile ../dot/tmux.conf;
  };
  programs.nh.enable = true; # better nixos-rebuild
  services.openssh = {
    settings.PasswordAuthentication = false;
    settings.KbdInteractiveAuthentication = false;
    settings.PermitRootLogin = lib.mkForce "prohibit-password";
    openFirewall = true;
    ports = lib.mkDefault [2222];
  };
  networking.firewall.allowedTCPPorts = [9418 1337];
  networking.useDHCP = lib.mkDefault false;

  services.displayManager.gdm.autoSuspend = false;

  zramSwap = lib.mkDefault {
    enable = true;
    memoryMax = 8 * 1024 * 1024 * 1024;
    memoryPercent = 30;
  };
  systemd.services."systemd-zram-setup@" = {
    restartIfChanged = false;
    stopIfChanged = false;
  };

  programs.ssh.knownHostsFiles = [./github.keys];
}
