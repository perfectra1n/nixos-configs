{ config, pkgs, lib, username, ... }:

# Old School RuneScape clients (graphical hosts). Its own module only because the RuneLite UI
# scale is per-host (panel size/DPI), so it needs an option a host can set — see `osrs.uiScale`.
let
  cfg = config.osrs;

  # Bolt — open-source Jagex Launcher stand-in. Jagex Accounts became mandatory (Nov 2026), so
  # RuneLite/HDOS can no longer log in standalone; they must be started by a launcher that does
  # the Jagex OAuth and hands the client a session. The official launcher is Windows/macOS only.
  # Scaling: RuneLite is Java Swing on XWayland and hyprland.lua sets
  # xwayland.force_zero_scaling, so it renders 1:1 on the panel — microscopic text on 4K. Bolt
  # runs its OWN downloaded RuneLite jar with its own JDK (nixpkgs' runelite wrapper is
  # bypassed), so the scale goes in JAVA_TOOL_OPTIONS, which every JVM reads and Bolt's FHS env
  # passes through to both the RuneLite launcher and the client it spawns. (Don't rely on
  # RuneLite's `--configure` dialog: it writes settings.json to the CWD, not ~/.runelite.)
  # The .desktop entry is `Exec=bolt-launcher` (PATH lookup), so app-launcher starts get this too.
  bolt-scaled = pkgs.symlinkJoin {
    name = "bolt-launcher-scaled";
    paths = [ pkgs.bolt-launcher ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/bolt-launcher --set JAVA_TOOL_OPTIONS "-Dsun.java2d.uiScale=${cfg.uiScale}"
    '';
  };
in
{
  options.osrs.uiScale = lib.mkOption {
    type = lib.types.str;
    # 2 suits the desktop's 4K@1.5 panels. Integers keep Swing text crisp; fractional values
    # work but can leave rendering artifacts — only go fractional where 1 and 2 are both wrong.
    default = "2";
    example = "1.5";
    description = "RuneLite's Java2D UI scale (sun.java2d.uiScale), set per host to suit the panel.";
  };

  config.home-manager.users.${username}.home.packages = [
    bolt-scaled   # Bolt: Jagex-Account launcher for RuneLite/HDOS — standalone RuneLite logins are
                  #   dead; Bolt downloads + launches RuneLite itself. Wrapped for the UI scale above
    pkgs.hdos     # HDOS — alternative Old School RuneScape client (unfree)
  ];
}
