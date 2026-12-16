# Jarvis: network speaker + mic, voice assistant, web search, music.
# Put next to configuration.nix and add  ./jarvis.nix  to its imports.
{ config, lib, pkgs, ... }:

let
  # reachable ONLY through Tailscale / NetBird:
  # SSH, audio, Home Assistant, Music Assistant
  vpnPorts = [ 22 4713 8123 8095 ];

  # web search tool for the LLM. Newer versions need a newer Home Assistant,
  # so pick the one that matches yours.
  newHA = lib.versionAtLeast pkgs.home-assistant.version "2026.10";
  pin = if newHA then {
    version = "1.14.0";
    rev = "89a23b3219638678c042d355996861a099088879";
    sha256 = "sha256-S+oXuETamcljl/MlA+JpLVqRED16tucFKln47UT4yXo=";
  } else {
    version = "1.8.3";
    rev = "1e4d323c4489141d689998df9693440580632b65";
    sha256 = "sha256-WqPemaBKTiOiO3nT0PDQqhRMjvLAA3WNOGM1stbapBE=";
  };
  toolsForAssist = pkgs.buildHomeAssistantComponent {
    owner = "skye-harris";
    domain = "llm_intents";
    inherit (pin) version;
    src = builtins.fetchTarball {
      url = "https://github.com/skye-harris/llm_intents/archive/${pin.rev}.tar.gz";
      inherit (pin) sha256;
    };
    dependencies = lib.optional (!newHA) pkgs.home-assistant.python3Packages.sympy;
  };
in
{
  # own service account: your users and hostname stay untouched
  users.users.jarvis-service = {
    isNormalUser = true;
    uid = 1500;
    extraGroups = [ "audio" ];
    linger = true;   # audio starts at boot, no login needed
  };

  ##### Audio: speaker + mic over the network #####
  security.rtkit.enable = lib.mkDefault true;
  services.pipewire = {
    enable = lib.mkDefault true;
    alsa.enable = lib.mkDefault true;
    pulse.enable = lib.mkDefault true;
    extraConfig.pipewire-pulse."30-network"."pulse.properties"."server.address" = [
      "unix:native"
      { address = "tcp:4713"; "client.access" = "allowed"; }
    ];
  };
  systemd.user.services.pipewire-pulse.wantedBy = [ "default.target" ];

  ##### VPN (log in to whichever you want) #####
  services.tailscale = {
    enable = true;
    openFirewall = true;
    extraSetFlags = [ "--netfilter-mode=off" ];
  };
  services.netbird.enable = true;

  networking.nftables.enable = lib.mkDefault true;
  networking.firewall = {
    enable = lib.mkDefault true;
    interfaces."tailscale0".allowedTCPPorts = vpnPorts;
    interfaces."wt0".allowedTCPPorts = vpnPorts;
  };
  services.openssh = {
    enable = lib.mkDefault true;
    openFirewall = lib.mkDefault false;
  };

  ##### LLM and speech #####
  services.ollama = {
    enable = true;
    loadModels = [ "qwen3:4b" ];
  };
  services.wyoming.faster-whisper.servers.main = {
    enable = true;
    model = "small-int8";
    language = "en";
    uri = "tcp://127.0.0.1:10300";
  };
  services.wyoming.piper.servers.main = {
    enable = true;
    voice = "en_GB-alan-medium";
    uri = "tcp://127.0.0.1:10200";
  };

  ##### Web search #####
  services.searx = {
    enable = true;
    settings = {
      server = {
        bind_address = "127.0.0.1";
        port = 8888;
        secret_key = "change-me-to-any-random-text";
      };
      search.formats = [ "html" "json" ];
      use_default_settings = true;
      # extra engines, for when the usual ones block us (no Bing)
      engines = [
        { name = "bing"; disabled = true; }
        { name = "google"; disabled = false; }
        { name = "qwant"; disabled = false; }
        { name = "yahoo"; disabled = false; }
        { name = "wikipedia"; disabled = false; }
      ];
    };
  };

  ##### Music #####
  services.music-assistant = {
    enable = true;
    providers = [ "hass" "hass_players" "spotify" "ytmusic" "radiobrowser" ];
  };

  ##### Home Assistant #####
  services.home-assistant = {
    enable = true;
    extraComponents = [
      "default_config" "esphome" "wyoming" "ollama" "music_assistant" "met"
    ];
    customComponents = [ toolsForAssist ];
    config.default_config = { };
  };

  ##### Voice satellite: wake word "Hey Jarvis" #####
  virtualisation.oci-containers.containers.jarvis-voice = {
    serviceName = "jarvis-voice";
    image = "ghcr.io/ohf-voice/linux-voice-assistant:latest";
    user = "1500:100";
    environment = {
      LVA_COMPOSE_VERSION = "2";
      CLIENT_NAME = "Jarvis";
      HOST = "127.0.0.1";      # Home Assistant connects locally
      ENABLE_ZEROCONF = "0";
      WAKE_MODEL = "hey_jarvis";
      XDG_RUNTIME_DIR = "/run/user/1500";
      PULSE_SERVER = "/run/user/1500/pulse/native";
      PULSE_COOKIE = "/tmp/pulse-cookie";
    };
    volumes = [
      "/run/user/1500/pulse:/run/user/1500/pulse"
      "/var/lib/jarvis-voice/config:/app/configuration"
      "/var/lib/jarvis-voice/wakewords:/app/wakewords/downloaded"
    ];
    extraOptions = [ "--network=host" "--group-add=audio" "--cap-add=SYS_NICE" ];
  };
  systemd.services.jarvis-voice = {
    after = [ "user@1500.service" ];
    wants = [ "user@1500.service" ];
    serviceConfig.RestartSec = 10;
  };
  systemd.tmpfiles.rules = [
    "d /var/lib/jarvis-voice 0755 jarvis-service users"
    "d /var/lib/jarvis-voice/config 0755 jarvis-service users"
    "d /var/lib/jarvis-voice/wakewords 0755 jarvis-service users"
  ];

  environment.systemPackages = with pkgs; [ alsa-utils pulseaudio ];
}