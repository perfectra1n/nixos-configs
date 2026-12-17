{ pkgs, ... }:

# Fluxer — fluxerapp/fluxer desktop client (Electron, AGPL-3): an open Discord-style chat app.
# Graphical hosts only. Not in nixpkgs; version pinned in nvfetcher.toml (see the WHY there for the
# custom Renovate datasource — the newest `fluxer-desktop-stable@` tag is NOT always a shipped build).
#
# Why the prebuilt tarball and not a source build: upstream's PACKAGING.md source build is a whole
# monorepo (pnpm web app + three wasm crates + 11 napi Rust modules + Node 26 + pinned
# wasm-bindgen). That's a nixpkgs-grade package to maintain, for one chat client.
#
# Why nixpkgs' electron_44 and not the bundled Chromium: PACKAGING.md documents starting a system
# Electron on resources/app.asar with ELECTRON_FORCE_IS_PACKAGED=1. Without that variable the app
# thinks it's a dev run and skips its native-module check and fluxer:// registration. So the
# tarball's Electron (the bulk of the 180 MiB) is never patched or installed. The only thing we
# keep from upstream's Electron is the major version: their build refuses an Electron with a
# different major, so bump electron_44 here when upstream's package.json moves to 45. The one
# upstream Chromium patch we lose is a VA-API fallback fix, which doesn't matter here: VA-API
# video decode isn't wired up on the NVIDIA desktop.
let
  sources = pkgs.callPackage ../_sources/generated.nix { };

  fluxer = pkgs.stdenv.mkDerivation {
    inherit (sources.fluxer) pname version src;

    nativeBuildInputs = with pkgs; [ autoPatchelfHook makeWrapper copyDesktopItems ];
    # What the napi .node modules in app.asar.unpacked link against (readelf'd from 2026.1213):
    # libstdc++/libgcc_s (all), libpipewire (screenshare audio), libudev (evdev push-to-talk).
    # webauthn vendors its own libfido2/libcbor/libcrypto/libz/libudev next to it with an $ORIGIN
    # RUNPATH, so autoPatchelf resolves those from $out and they need no buildInputs.
    buildInputs = with pkgs; [ stdenv.cc.cc.lib pipewire systemd ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall
      # Ship only resources/: app.asar + its .unpacked natives + the icons/badges the app looks up
      # NEXT TO app.asar at runtime (so they must stay siblings, not move under share/icons).
      mkdir -p $out/share/fluxer
      cp -r resources $out/share/fluxer/

      for size in 16 24 32 48 64 128 256 512; do
        install -Dm644 resources/icons/''${size}x''${size}.png \
          $out/share/icons/hicolor/''${size}x''${size}/apps/fluxer.png
      done

      # /run/opengl-driver/lib: the optional hardware-encoder module dlopens libcuda +
      # libnvidia-encode for NVENC screenshare. On the AMD laptop it simply finds nothing and
      # falls back to software encoding, which upstream marks as optional, not fatal.
      #
      # --disable-features=WaylandWpColorManagerV1: the HDR dimming fix, same flag and same WHY as
      # modules/chromium-cm-fix.nix (Electron 44 tags its UI sRGB, so Hyprland's HDR mode renders
      # it at ~80 nits with no sdrbrightness boost). It's applied here and not in that overlay
      # because the overlay wraps `prev.<pkg>`, and Fluxer isn't in nixpkgs. Drop the flag when
      # that file goes. It has to come BEFORE app.asar: Electron passes argv after the app path
      # to the app untouched.
      #
      # FLUXER_DISABLE_DESKTOP_FILE: left alone, a packaged run writes its own
      # ~/.local/share/applications entry with Exec=process.execPath. Here that's the bare
      # electron-unwrapped binary, with no app.asar and no env, so the launcher started an
      # empty Electron and nothing showed up. This is upstream's documented switch for a
      # package that ships its own entry.
      makeWrapper ${pkgs.electron_44}/bin/electron $out/bin/fluxer \
        --add-flags --disable-features=WaylandWpColorManagerV1 \
        --add-flags $out/share/fluxer/resources/app.asar \
        --set ELECTRON_FORCE_IS_PACKAGED 1 \
        --set FLUXER_DISABLE_DESKTOP_FILE 1 \
        --prefix LD_LIBRARY_PATH : /run/opengl-driver/lib
      runHook postInstall
    '';

    desktopItems = [
      (pkgs.makeDesktopItem {
        # Named after the app_id, not "fluxer": the app finds "the system entry" only by this
        # exact filename (for xdg-mime fluxer:// registration), and the Wayland app_id →
        # .desktop lookup that docks/DMS use for icons wants the same name.
        name = "app.fluxer.FluxerDesktop";
        desktopName = "Fluxer";
        exec = "fluxer %U";
        icon = "fluxer";
        comment = "Chat with friends and communities";
        categories = [ "Network" "InstantMessaging" "Chat" ];
        mimeTypes = [ "x-scheme-handler/fluxer" ]; # invite/login deep links
        # The app_id its windows actually report (`hyprctl clients`). The app sets it itself,
        # so unlike Trilium on the shared electron it does NOT come up as "electron".
        startupWMClass = "app.fluxer.FluxerDesktop";
      })
    ];

    meta.mainProgram = "fluxer";
  };
in
{
  environment.systemPackages = [ fluxer ];
}
