{ pkgs, ... }:

# Zettel — zettelorg/zettel desktop client (Electron, MIT): a window, tray icon and quick capture for
# a self-hosted Zettel server. Graphical hosts only. Not in nixpkgs; version pinned in nvfetcher.toml.
# It asks for the server's address on first start and keeps it in ~/.config/Zettel, so no hostname
# belongs in here.
#
# Why from source and not the release's .deb (cf. modules/fluxer.nix): see nvfetcher.toml, a release
# can exist without its packages. The source build is also tiny: the app has no runtime npm
# dependencies, and its scripts/build.ts imports only `esbuild` and THROWS if anything outside src/
# ends up in a bundle. So there's no node_modules and no pnpm hash to keep in step, which means a
# Renovate bump of the version alone is enough.
#
# What running on nixpkgs' electron gives up: upstream flips Electron's "fuses" in its own copy of the
# binary (no run-as-node, asar integrity, cookie encryption). Those live in the executable, so having
# them here would mean a private ~300 MB Electron. The renderer sandbox is unaffected.
let
  sources = pkgs.callPackage ../_sources/generated.nix { };

  zettel = pkgs.stdenvNoCC.mkDerivation {
    pname = "zettel-desktop";
    inherit (sources.zettel) version src;

    nativeBuildInputs = with pkgs; [ nodejs esbuild jq makeWrapper copyDesktopItems ];

    dontConfigure = true;

    # nixpkgs' esbuild is only the Go binary, and build.ts wants the JS API. That API refuses a binary
    # of any other version, so bundle it from the same source (the command is esbuild's own, from
    # buildNativeLib in its scripts/esbuild.js) instead of pinning an npm tarball that would break on
    # the next nixpkgs bump.
    buildPhase = ''
      runHook preBuild
      esbuild ${pkgs.esbuild.src}/lib/npm/node.ts \
        --outfile=desktop/node_modules/esbuild/lib/main.js \
        --bundle --target=node18 --format=cjs --platform=node \
        --define:WASM=false --define:ESBUILD_VERSION='"${pkgs.esbuild.version}"' \
        --external:esbuild
      echo '{"name":"esbuild","main":"lib/main.js"}' > desktop/node_modules/esbuild/package.json

      ESBUILD_BINARY_PATH=${pkgs.lib.getExe pkgs.esbuild} node desktop/scripts/build.ts
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      # The version in the repo's package.json is a placeholder that upstream's packaging fills in.
      mkdir -p $out/share/zettel-desktop
      cp -r desktop/dist $out/share/zettel-desktop/
      jq --arg v "$version" '.version = $v' desktop/package.json \
        > $out/share/zettel-desktop/package.json

      for icon in desktop/build/icons/*.png; do
        size=$(basename "$icon" .png)
        install -Dm644 "$icon" $out/share/icons/hicolor/$size/apps/zettel-desktop.png
      done

      # --disable-features: the HDR dimming fix, here for the same reason as in modules/fluxer.nix;
      # drop it when modules/chromium-cm-fix.nix goes. It has to come BEFORE the app's path, because
      # Electron passes everything after that to the app.
      # ELECTRON_FORCE_IS_PACKAGED: only a "packaged" app refuses --remote-debugging-port.
      makeWrapper ${pkgs.electron_45}/bin/electron $out/bin/zettel-desktop \
        --add-flags --disable-features=WaylandWpColorManagerV1 \
        --add-flags $out/share/zettel-desktop \
        --set ELECTRON_FORCE_IS_PACKAGED 1
      runHook postInstall
    '';

    # Mirrors the entry in upstream's desktop/scripts/packaging.ts.
    desktopItems = [
      (pkgs.makeDesktopItem {
        name = "zettel-desktop"; # must match `desktopName` in package.json, the windows' app_id
        desktopName = "Zettel";
        exec = "zettel-desktop";
        icon = "zettel-desktop";
        comment = "A window for the notes on your own server";
        categories = [ "Office" ];
        keywords = [ "notes" "wiki" ];
        startupWMClass = "zettel-desktop";
        actions.Capture = {
          name = "Quick capture";
          exec = "zettel-desktop --capture";
        };
      })
    ];

    meta.mainProgram = "zettel-desktop";
  };
in
{
  environment.systemPackages = [ zettel ];
}
