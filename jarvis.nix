# Jarvis: network speaker + mic, voice assistant, web search, music.
# Put next to configuration.nix and add  ./jarvis.nix  to its imports.
{ config, pkgs, ... }:

let
  # reachable ONLY through Tailscale / NetBird:
  # SSH, audio, Home Assistant, Music Assistant
  vpnPorts = [ 22 4713 8123 8095 ];

  # web search tool for the LLM, pinned to one commit
  toolsForAssist = pkgs.buildHomeAssistantComponent {
    owner = "skye-harris";
    domain = "llm_intents";
    version = "1.14.0";
    src = builtins.fetchTarball {
      url = "https://github.com/skye-harris/llm_intents/archive/89a23b3219638678c042d355996861a099088879.tar.gz";
      sha256 = "sha256-S+oXuETamcljl/MlA+JpLVqRED16tucFKln47UT4yXo=";
    };
  };
in
{
  networking.hostName = "jarvis";

  users.users.jarvis = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "wheel" "audio" ];
    linger = true;
  };

  ##### Audio: speaker + mic over the network #####
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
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

  networking.nftables.enable = true;
  networking.firewall = {
    enable = true;
    interfaces."tailscale0".allowedTCPPorts = vpnPorts;
    interfaces."wt0".allowedTCPPorts = vpnPorts;
  };
  services.openssh = {
    enable = true;
    openFirewall = false;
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
  virtualisation.oci-containers.containers.voice = {
    image = "ghcr.io/ohf-voice/linux-voice-assistant:latest";
    user = "1000:100";
    environment = {
      LVA_COMPOSE_VERSION = "2";
      CLIENT_NAME = "Jarvis";
      WAKE_MODEL = "hey_jarvis";
      XDG_RUNTIME_DIR = "/run/user/1000";
      PULSE_SERVER = "/run/user/1000/pulse/native";
      PULSE_COOKIE = "/tmp/pulse-cookie";
    };
    volumes = [
      "/run/user/1000/pulse:/run/user/1000/pulse"
      "/var/lib/voice/config:/app/configuration"
      "/var/lib/voice/wakewords:/app/wakewords/downloaded"
    ];
    extraOptions = [ "--network=host" "--group-add=audio" "--cap-add=SYS_NICE" ];
  };
  systemd.services.podman-voice = {
    after = [ "user@1000.service" ];
    wants = [ "user@1000.service" ];
    serviceConfig.RestartSec = 10;
  };
  systemd.tmpfiles.rules = [
    "d /var/lib/voice 0755 jarvis users"
    "d /var/lib/voice/config 0755 jarvis users"
    "d /var/lib/voice/wakewords 0755 jarvis users"
  ];

  environment.systemPackages = with pkgs; [ alsa-utils pulseaudio ];
}