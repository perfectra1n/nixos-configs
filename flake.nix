{
  description = "NixOS + Home Manager — multi-host (desktop / laptop / server)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Secrets: age/PGP-encrypted secrets decrypted at activation time.
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # hyprswitch — GUI Alt+Tab window switcher for Hyprland (not in nixpkgs). Passed to
    # modules via specialArgs `inputs`; used in modules/hyprland.nix.
    hyprswitch = {
      url = "github:h3rmt/hyprswitch";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # chaotic-nyx — CachyOS kernel + bleeding-edge gaming pkgs (not in nixpkgs). Do NOT add
    # inputs.nixpkgs.follows: chaotic builds against its own nixpkgs pin so its binary cache
    # (auto-added by chaotic.nixosModules.default) actually hits; following nixpkgs would
    # force a local kernel compile. Used on the `desktop` and `laptop` hosts (CachyOS kernel).
    chaotic.url = "github:chaotic-cx/nyx/nyxpkgs-unstable";

    # DankMaterialShell (DMS) — Quickshell-based Wayland desktop shell (bar + dock +
    # notifications + launcher). Pin the `stable` branch; follow our nixpkgs per upstream
    # docs so its bundled (pinned) quickshell builds against the same nixpkgs. Imported by
    # modules/hyprland.nix → both Hyprland hosts only. See programs.dank-material-shell there.
    dms = {
      url = "github:AvengeMedia/DankMaterialShell/stable";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # DMS plugin registry — declarative install of DankMaterialShell plugins (prefetched
    # hashes, updated daily upstream). `modules.default` exposes every plugin under
    # programs.dank-material-shell.plugins.<id> (disabled by default); we enable the Hyprland
    # submap indicator in modules/hyprland.nix.
    dms-plugin-registry = {
      url = "github:AvengeMedia/dms-plugin-registry";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # DMS greeter (greetd login screen, Quickshell) — split out of the dms repo into its own;
    # dms' `nixosModules.greeter` is now an empty stub that only warns. Follows nixpkgs so its
    # Go build + quickshell come from the same package set as dms. modules/hyprland.nix.
    dank-greeter = {
      url = "github:AvengeMedia/dank-greeter";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Network Indicator DMS plugin — OUR FORK's branch, not the registry's gemb0-0 pin.
    # `flake = false` because the plugin is plain QML (plugin.json at repo root — exactly
    # the layout `plugins.<id>.src` expects); modules/hyprland.nix mkForce-overrides the
    # registry's src with this input. Tracked like every other input: Renovate bumps the
    # branch HEAD via flake-inputs.txt, so pushed commits land on the next Renovate PR.
    network-indicator = {
      url = "github:perfectra1n/Network-Indicator/reliability-hardening";
      flake = false;
    };

    # blender-bin — upstream's OFFICIAL Blender binaries (edolstra's nix-warez), CUDA/OptiX/HIP
    # Cycles backends baked in. The NVIDIA desktop's blender (home/gui.nix): the only zero-compile
    # route to GPU Cycles, since a nixpkgs cudaSupport build can never be cached (CUDA EULA keeps
    # it off Hydra, community caches key on their own nixpkgs rev) and rebuilding blender +
    # opensubdiv + openusd locally on every bump was rejected. Trade-off, accepted deliberately:
    # it trails nixpkgs (5.0.1 vs 5.1.2 when added). Follows our nixpkgs safely — it uses nixpkgs
    # only for the unpack/patchelf wrapper (no compilation, no binary cache to miss).
    blender-bin = {
      url = "github:edolstra/nix-warez?dir=blender";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Trilium Notes — upstream's OWN flake instead of nixpkgs' `trilium-desktop`, which merely
    # repacks the prebuilt release zip and trails main (0.104.0 vs 0.104.1). Price of the swap:
    # this builds the whole pnpm monorepo + Electron locally — one FOD per npm tarball, cached
    # nowhere upstream — and pnpm2nix reads the lockfile through IFD, so `nix flake check` and
    # CI's --dry-run now hit the network at EVAL time. Follows nixpkgs because nothing caches
    # this build either way: a second nixpkgs would buy only a duplicate eval, and our pin
    # already has the nodejs_24 / pnpm_11 / electron_43 it wants. Consumed by
    # modules/chromium-cm-fix.nix (the overlay that also adds the HDR flag) — NOT by
    # systemPackages directly, so that `pkgs.trilium-desktop` stays the one name to refer to.
    # ⚠️ Tracks main, so a bump is not routine: launching a newer build migrates
    # ~/.local/share/trilium-data one-way (dbVersion 238 → 239 as of this commit) and a NixOS
    # generation rollback does NOT un-migrate it. Sync version must also stay in step with the
    # Trilium server. Back up document.db before switching onto a bump.
    # Pinned to the worker-processes branch (TriliumNext/Trilium#12282) to run it before it
    # merges; point back at main once it lands.
    trilium = {
      url = "github:TriliumNext/Trilium/worker-processes";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Cleanroom — OUR webcam/mic effects daemon (background blur + DeepFilterNet denoise), the
    # vendor-neutral replacement for NV Broadcast + the DeepFilter filter-chain + the pinned
    # v4l2loopback node. Imported by modules/cleanroom.nix → both Hyprland hosts. Follows nixpkgs
    # for the blender-bin/trilium reason: nothing upstream caches a Rust workspace built against an
    # `ort` FOD, so a second nixpkgs would buy only a duplicate eval — and our attic cache
    # (modules/nix-cache.nix) keys on OUR nixpkgs, which is what lets the desktop's build serve the
    # laptop. CI has no route to that substituter, so it pays the compile once per nixpkgs bump.
    cleanroom = {
      # No ref = the repo's default branch (main), so `nix flake update cleanroom` tracks releases.
      url = "github:perfectra1n/cleanroom";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # NOTE: hardware detection uses nixpkgs' built-in `hardware.facter` module
    # (the standalone nixos-facter-modules flake was upstreamed into nixpkgs and
    # is deprecated). A per-host facter.json replaces the fragile
    # `nixos-generate-config` scan — see modules/facter.nix.
  };

  outputs = { self, nixpkgs, home-manager, ... }@inputs:
    let
      # ── EDIT ME ───────────────────────────────────────────────────────────
      # Your login name. Used for the system user (modules/common.nix) and the
      # home-manager user (home/common.nix). Create the SAME name at install
      # time so the install-seeded password survives the first flake switch.
      username = "perf3ct";
      # ──────────────────────────────────────────────────────────────────────

      # Which secrets actually exist in secrets/secrets.yaml, read ONCE here instead of five
      # modules each re-reading and substring-searching the raw file. sops keeps YAML keys in
      # plaintext, so this needs no age identity — a fresh checkout still evaluates. Modules use
      # `secrets.has "group/key"`; see lib/secrets.nix for why the group qualifier is load-bearing.
      secrets = import ./lib/secrets.nix { inherit (nixpkgs) lib; }
        (builtins.readFile ./secrets/secrets.yaml);

      # Factory: every host gets common.nix + its own hosts/<name> dir +
      # home-manager + sops + facter, then opts into whatever extra modules it
      # needs (desktop stack, gaming, gpu, …). `homeModules` are extra
      # home-manager imports for graphical hosts (home/gui.nix).
      mkHost = hostName: { extraModules ? [ ], homeModules ? [ ] }:
        nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit inputs hostName username secrets; };
          modules = [
            ./modules/common.nix
            ./modules/facter.nix
            ./modules/system-diff.nix
            ./modules/node-exporter.nix # node + smartctl exporters, every host (metrics land in the homelab's vmetrics)
            ./modules/nix-cache.nix # LAN attic binary cache: sops-rendered substituter + watch-store push (inert until secrets land)
            ./modules/regclient-fix.nix # stdenv array refactor vs regclient unsetting outputBin (regctl is on every host via home/common.nix)
            ./hosts/${hostName}
            inputs.sops-nix.nixosModules.sops
            home-manager.nixosModules.home-manager
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.extraSpecialArgs = { inherit inputs username; };
              # Base home for every host (CLI/dev). Graphical hosts add
              # home/gui.nix via `homeModules` below.
              home-manager.users.${username}.imports = [ ./home/common.nix ] ++ homeModules;
            }
          ] ++ extraModules;
        };

      # The stack BOTH graphical hosts share. This was duplicated verbatim — trailing comments and
      # all — in each host's list, and the two copies had already drifted apart. Per-host GPU and
      # portable extras live in hosts/<name>/spec.nix.
      graphical = [
        ./modules/desktop-base.nix
        ./modules/hyprland.nix
        ./modules/dms-djinn.nix # Djinn chat drawer DMS plugin — fetched at switch time (private repo), not a flake input
        ./modules/djinn-remote.nix # `djinn` account Djinn's agents SSH into as a remote workspace (bash shell, no sudo)
        ./modules/gaming.nix
        ./modules/oomd.nix # PSI-based systemd-oomd on user slices — kill a runaway build, not the session
        ./modules/pentest.nix
        ./modules/ios-tools.nix # iPhone/iPad debug + connection CLIs (libimobiledevice, go-ios, ifuse); desktop's backup SERVICE is ios-backup.nix
        ./modules/rust-build-cache.nix # every repo's cargo shares one sccache compile cache; daily sweep of stale + over-budget target dirs
        ./modules/sigma-crowdstrike-fix.nix # stale nixpkgs pname breaks sigma-cli's build (pentest.nix); drop when nixpkgs renames it
        ./modules/rustdesk-retag-fix.nix # upstream moved the 1.5.0 tag after nixpkgs hashed it (desktop-apps.nix)
        ./modules/desktop-apps.nix
        ./modules/snapx.nix # SnapX (ShareX fork) — on trial next to flameshot; FHS-sandboxed .NET app
        ./modules/fluxer.nix # Fluxer chat client — upstream tarball's app.asar on nixpkgs electron_44
        ./modules/zettel.nix # Zettel notes client — built from source, on nixpkgs electron_45
        ./modules/cleanroom.nix # webcam blur + DeepFilterNet mic denoise (v4l2loopback + PipeWire client); replaced nvbroadcast + virtual-camera + noise-suppression
        ./modules/peripherals.nix # gaming mice (Piper/ratbagd), RGB (OpenRGB), QMK/VIA keyboards (Vial)
        ./modules/printing.nix # CUPS + cups-browsed/Avahi discovery + ipp-usb + vendor drivers, and SANE scanning
        ./modules/rclone-mounts.nix # rclone files-on-demand mounts: Nextcloud + Google Drive (activate once chezmoi deploys ~/.config/rclone/rclone.conf)
        ./modules/smb-mounts.nix # CIFS mount of //192.168.2.155/main_smb (on-demand automount; activates once the sops creds land)
        ./modules/dotfiles.nix # chezmoi bootstrap: sops token + chezmoi.toml (orchestration in mise.toml — `mise run apply`)
        ./modules/git-credentials.nix # sops-rendered ~/.git-credentials for GitHub + both Gitea + Forgejo (helper line lives in chezmoi gitconfig)
        ./modules/docker-credentials.nix # sops-rendered ~/.docker/config.json for both Gitea + ghcr.io (symlink lives in home/docker.nix)
        ./modules/forge-cli.nix # sops-rendered gea + fjo hosts.toml from the same git/* tokens (gea symlink in chezmoi; fjo seeded, then writable)
        inputs.chaotic.nixosModules.default # CachyOS kernel + chaotic cache (see boot.kernelPackages in hosts/<name>)
      ];

      # hosts/ is the single source of truth. It already was for gen-manifests.sh, host.sh and mise's
      # verify — all three glob it — and flake.nix was the last place still hand-listing the hosts.
      # Adding a host is now `mise run new-host`, with no edit here and none to the CI matrix.
      # CAVEAT: readDir sees only GIT-TRACKED content, so an unstaged hosts/<x>/ silently does not
      # exist (it used to be a loud error). `mise run verify` does `git add -A` first, which covers it.
      hostNames = nixpkgs.lib.attrNames
        (nixpkgs.lib.filterAttrs (_: t: t == "directory") (builtins.readDir ./hosts));
    in
    {
      # Each hosts/<name>/spec.nix returns { extraModules, homeModules } — a plain function consumed
      # by mkHost, NOT a NixOS module, so this is still composition rather than cross-import.
      nixosConfigurations = nixpkgs.lib.genAttrs hostNames
        (name: mkHost name (import (./hosts + "/${name}/spec.nix") { inherit inputs graphical; }));

      # Unit tests for lib/. These `throw` at EVAL time rather than failing in a builder, so they
      # fire during evaluation itself — a runCommand full of assertions would be silently skipped
      # by any caller that only evaluates. Keep this derivation trivial: `mise run verify` runs a
      # BARE `nix flake check`, which REALIZES checks. (It can't pass --no-build: that flag's
      # read-only mode blocks the IFD the graphical closures need — see the trilium input above.)
      checks.x86_64-linux.lib-secrets =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          inherit (nixpkgs) lib;
          cases = import ./lib/secrets-test.nix { inherit lib; };
          failures = builtins.filter (c: c.actual != c.expected) cases;
        in
        if failures == [ ] then pkgs.runCommand "lib-secrets-ok" { } "touch $out"
        else throw "lib/secrets.nix FAILED: ${lib.generators.toPretty { } failures}";

      # mise's [tools] pins vs nixpkgs. mise.toml pins the leak-gate tools (lefthook/gitleaks/
      # trufflehog) that home/common.nix ALSO installs, and mise's install dir SHADOWS
      # ~/.nix-profile/bin on PATH — so mise's copy is what the git hooks actually execute. If the
      # two ever disagreed, manifests/ would advertise one gitleaks while a different one gated
      # every commit. Renovate's mise manager is off and flake-input PRs run sync-mise-pins, so
      # this should never fire from a bot — it catches a hand edit, and the `flake checks` CI job
      # makes it a red run rather than a local-only failure. Same eval-time `throw` as lib-secrets above, and for the same reason: it has
      # to fire during evaluation, not in a builder, or a caller that only evaluates would skip it.
      checks.x86_64-linux.mise-nixpkgs-versions =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          inherit (nixpkgs) lib;
          pinned = (builtins.fromTOML (builtins.readFile ./mise.toml)).tools or { };
          drift = lib.filterAttrs (name: want: (pkgs.${name}.version or "<no such package>") != want) pinned;
          fmt = name: want: "  ${name}: mise.toml pins ${want}, nixpkgs has ${pkgs.${name}.version or "<no such package>"}";
        in
        if drift == { } then pkgs.runCommand "mise-nixpkgs-versions-ok" { } "touch $out"
        else throw ''
          mise.toml [tools] has drifted from nixpkgs:
          ${lib.concatStringsSep "\n" (lib.mapAttrsToList fmt drift)}
          mise SHADOWS the Nix profile on PATH, so the pinned version is the one the leak gate runs.
          Fix: align mise.toml with nixpkgs (or bump the flake so nixpkgs catches up), then re-run.
        '';

      # scripts/uncached-delta.py's name normalization decides whether the cache-coverage
      # step in check.yaml can see anything at all, and it fails SILENTLY when wrong: a
      # store name must keep its output suffix through normalization, so
      # `hyprland-0.56.1_fish-completions` becomes `hyprland_fish-completions` and NOT
      # `hyprland`. That derivation is generated locally and is therefore uncached on every
      # commit — fold it onto the bare name and `hyprland` sits in the base's uncached set
      # forever, so the real hyprland losing cache coverage diffs to nothing. Unlike its two
      # neighbours this can't be an eval-time `throw` (the logic is Python), so it's a
      # runCommand — fine because `mise run verify` runs a BARE `nix flake check`, which
      # realizes checks rather than merely evaluating them.
      # claude-cred's guarantee suite (mcpOAuth preservation, exchange-at-use atomicity,
      # placeholder semantics — see the 2026-08-06 spec). Same runCommand pattern as
      # uncached-delta below: stdlib-only unittest, so a bare python3 is the whole harness.
      # The test file imports the tool as a module, hence the copy into one directory.
      checks.x86_64-linux.claude-cred-tests =
        let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "claude-cred-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          cp ${./scripts/claude_cred.py} claude_cred.py
          cp ${./scripts/claude_cred_test.py} claude_cred_test.py
          python3 claude_cred_test.py
          touch $out
        '';

      # The opencode generator's pure translation tests (${VAR}->{env:VAR}, frontmatter
      # splitting, agent/command conversion). Filesystem-free on purpose so it passes in the
      # build sandbox, where $HOME has no Claude install to read.
      checks.x86_64-linux.gen-opencode-tests =
        let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "gen-opencode-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          python3 ${./scripts/gen_opencode.py} --self-test
          touch $out
        '';

      checks.x86_64-linux.uncached-delta =
        let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "uncached-delta-selftest" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          python3 ${./scripts/uncached-delta.py} --self-test
          touch $out
        '';

      # Ops tooling as flake apps: shellcheck-gated at build time, runtime deps pinned,
      # runnable from anywhere via `nix run github:perfectra1n/nixos-configs#<name>`.
      # Scripts are BODIES only — writeShellApplication injects the shebang + set -euo pipefail.
      packages.x86_64-linux =
        let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        {
          # Not ops tooling like its neighbours — it's the user-facing Claude Code account
          # switcher — but packaged here too so `nix run` works and CI realizes (and
          # flake8-gates) it. home/common.nix installs the same derivation into PATH.
          claude-cred = import ./pkgs/claude-cred.nix { inherit pkgs; };
          # WireGuard tunnels in their own network namespace; same two-consumer pattern.
          wg-ns = import ./pkgs/wg-ns.nix { inherit pkgs; };

          # Also here (not just modules/airplay.nix) so `nix flake check` realizes the Go build
          # on every CI run — a silent vendorHash/upstream drift then fails loudly rather than
          # waiting to break the next laptop rebuild.
          doubletake = import ./pkgs/doubletake.nix { inherit pkgs; };

          # Here as well as modules/ios-backup.nix so CI COMPILES it every run (-Werror, plus
          # a --help smoke test) — it's the only C in the repo, built against libimobiledevice's
          # API, so a nixpkgs bump that changes that API must fail here and not on a rebuild.
          idevice-wifi-sync = import ./pkgs/idevice-wifi-sync.nix { inherit pkgs; };

          # Regenerates dotfiles/dot_config/opencode/ from the tracked Claude config. Run it
          # after enabling/disabling a Claude plugin or changing mcp.json — the skill FARM
          # self-heals on every chezmoi apply, but agents/commands/MCP are committed output.
          gen-opencode = import ./pkgs/gen-opencode.nix { inherit pkgs; };

          gen-manifests = pkgs.writeShellApplication {
            name = "gen-manifests";
            runtimeInputs = with pkgs; [ nix gnused gnugrep coreutils findutils ];
            text = builtins.readFile ./scripts/gen-manifests.sh;
          };
          whatchanged = pkgs.writeShellApplication {
            name = "whatchanged";
            runtimeInputs = with pkgs; [ nix gnused gnugrep coreutils ];
            text = builtins.readFile ./scripts/whatchanged.sh;
          };
          suspects = pkgs.writeShellApplication {
            name = "suspects";
            runtimeInputs = with pkgs; [ nix gnused gnugrep coreutils ];
            text = builtins.readFile ./scripts/suspects.sh;
          };
          # Keeps mise.toml's [tools] pins equal to the locked nixpkgs (the mise-nixpkgs-versions
          # check's invariant). Renovate runs it on every flake-input PR — see the script header.
          sync-mise-pins = pkgs.writeShellApplication {
            name = "sync-mise-pins";
            runtimeInputs = with pkgs; [ nix gnused gawk ];
            text = builtins.readFile ./scripts/sync-mise-pins.sh;
          };
          # Djinn's pin (djinn-pin.json) can't ride Renovate — private repo, secret forge host —
          # so this is its bumper, run locally where the sops-rendered host + git creds exist.
          bump-djinn = pkgs.writeShellApplication {
            name = "bump-djinn";
            runtimeInputs = with pkgs; [ git jq gawk gnugrep coreutils ];
            text = builtins.readFile ./scripts/bump-djinn.sh;
          };
          # The commit/push tail four mise tasks used to repeat verbatim. Here rather than as a
          # loose script so it gets the same shellcheck gate as the others.
          commit-push = pkgs.writeShellApplication {
            name = "commit-push";
            runtimeInputs = with pkgs; [ git ];
            text = builtins.readFile ./scripts/commit-push.sh;
          };
        };
    };
}
