{ config, pkgs, lib, username, ... }:

# Bare-metal desktop (NVIDIA). Composes (from flake.nix): common + facter +
# desktop-base + hyprland + gaming + nvidia + pentest + desktop-apps + the chaotic
# module. Plus this host's hardware + identity below.
{
  imports = [ ./hardware-configuration.nix ];

  networking.hostName = "desktop";

  # CachyOS kernel (chaotic-nyx) — built-in sched_ext + gaming tuning, pairs with the scx
  # scheduler in modules/gaming.nix. The chaotic module (+ its binary cache) comes from
  # inputs.chaotic.nixosModules.default, added to this host's extraModules in flake.nix; do
  # NOT make chaotic follow nixpkgs (flake.nix comment) or this forces a local kernel build.
  # Use the -gcc variant, NOT the default linuxPackages_cachyos (= cachyos-lto, Clang+ThinLTO):
  # out-of-tree modules (vmware vmmon/vmnet, nvidia, v4l2loopback) inherit the kernel's stdenv,
  # so an LTO kernel builds them under pkgsLLVM — which drags in a Clang-built gnugrep-3.12 whose
  # gnulib float-h test is broken under Clang (FLT_IS_IEC_60559 undeclared; gnulib fix not yet in
  # nixpkgs). The -gcc kernel builds modules with GCC, all cached upstream. CachyOS itself defaults
  # to GCC for this reason; the ~1% LTO delta isn't worth a local kernel+toolchain rebuild here.
  boot.kernelPackages = pkgs.linuxPackages_cachyos-gcc;

  # No nixpkgs.config.cudaCapabilities pin: it existed solely for the blender cudaSupport
  # build (dropped 2026-07, home/gui.nix — the recurring uncached local rebuild wasn't worth
  # it; this host's blender is now the prebuilt blender-bin flake). Nothing on this host
  # builds CUDA kernels via nixpkgs now — and nothing needs CUDA at all since cleanroom
  # (wgpu/Vulkan) replaced NV Broadcast's prebuilt CUDA wheels. If a cudaSupport package ever
  # returns, bring the pin back: RTX 5090 = Blackwell, capability "12.0".

  # UEFI boot — adjust to match the real machine's firmware (see hosts/server for BIOS).
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # The spare SFP+ cage (enp5s0f0, 82599ES) holds an XGS-PON ONU stick, which is not on
  # Intel's SFP whitelist — without this, ixgbe refuses to bring the port up at all
  # ("unsupported SFP+ module"), and worse, the failed probe's error path leaks a zombie
  # mdio_bus sysfs entry that blocks ALL re-probes of the port until reboot. The param is
  # probe-time-only and module-wide (both ports share the ixgbe module), so it must be set
  # before boot loads the driver.
  boot.extraModprobeConfig = ''
    options ixgbe allow_unsupported_sfp=1
  '';

  # 4TB 990 PRO — bulk data. Now the Steam library ONLY: Docker's data-root and repos
  # moved off to /fast-u2 (below), leaving this drive to sequential game reads. One-time
  # formatted ext4 (uniform with root; xfs/btrfs perf is a wash on NVMe for Steam+git, and
  # ext4 keeps shrink/repartition open). nofail: a dead DATA drive must not drop boot to
  # emergency mode — the box still boots, just without /data. The Steam library is added
  # in Steam's own UI (libraryfolders.vdf is Steam-owned), so the flake's job ends here.
  fileSystems."/data" = {
    device = "/dev/disk/by-uuid/7e81b681-268c-47e6-99dc-93b2535c59c4";
    fsType = "ext4";
    options = [ "nofail" ];
  };

  # 1.92TB PM9A3 U.2 — Docker's data-root + repos (see both below). Split off /data so
  # overlay2's write churn stops sharing a device with the Steam library. This is an
  # enterprise part: power-loss protection and ~1 DWPD, against the 990 PRO's ~0.3 —
  # the right endurance profile for Docker's write amplification. Formatted ext4 -m 1,
  # NOT the mkfs default 5%: a root-only reserve buys nothing here because dockerd runs
  # as root and would write into it anyway, so the 1% is just fragmentation headroom.
  fileSystems."/fast-u2" = {
    device = "/dev/disk/by-uuid/5c61eeb5-4ff9-425d-9543-5f286faf3928";
    fsType = "ext4";
    options = [ "nofail" ];
  };

  # ~/repos lives on /fast-u2 but must APPEAR at its canonical home path — chezmoi's
  # sourceDir (modules/dotfiles.nix) bakes /home/<user>/repos/nixos-configs, and a bind
  # mount (unlike a symlink) is invisible to path-resolving tools. systemd orders this
  # after /fast-u2 automatically (RequiresMountsFor on the bind source).
  fileSystems."/home/${username}/repos" = {
    device = "/fast-u2/repos";
    fsType = "none";
    options = [ "bind" "nofail" ];
  };

  # Belt-and-braces: recreate both skeletons if ever lost (fresh disk, restore) — the repos
  # bind and Steam each need their dir to exist before they can populate it. Note these now
  # sit on DIFFERENT drives: repos on the U.2, Steam left behind on /data.
  systemd.tmpfiles.rules = [
    "d /fast-u2/repos 0755 ${username} users -"
    "d /data/steam 0755 ${username} users -"
    "d /fast-u2/cache/sccache 0755 ${username} users -"
    "d /fast-u2/cache/cargo-targets 0755 ${username} users -"
  ];

  # The shared Rust compile cache and scratch target dirs (modules/rust-build-cache.nix) go on
  # the U.2 next to the repos they serve: off the root disk (scratch targets alone once filled
  # it to 96%), and onto the part rated for write churn. Both are only caches, so a
  # nofail-degraded boot that recreates these dirs on / is harmless.
  environment.sessionVariables = {
    SCCACHE_DIR = "/fast-u2/cache/sccache";
    SCCACHE_CACHE_SIZE = "100G";
    CARGO_SCRATCH_TARGETS = "/fast-u2/cache/cargo-targets";
  };
  # The scratch root's ceiling. Agent branch builds burst here (466G in one day hit 99% of the
  # drive); 200G still holds a dozen-odd live branches, and an evicted one rebuilds from sccache.
  rustBuildCache.scratchBudgetGiB = 200;

  # Docker's data-root is on /fast-u2, and never the root NVMe: container volumes (tyrfing's
  # postgres in particular) burst-write hard enough to stall the root disk that also backs
  # $HOME — which presented as "the network drops under load" (it was app IO stalls, not the
  # network). It sat on /data until the U.2 arrived; moving it again gets overlay2's write
  # amplification onto a part actually rated for it (PM9A3, PLP, ~1 DWPD vs the 990 PRO's
  # ~0.3) and stops it competing with Steam reads. RequiresMountsFor keeps a nofail-degraded
  # boot (dead /fast-u2) from silently recreating an empty data-root on / — Docker just stays
  # down until the drive is back.
  virtualisation.docker.daemon.settings."data-root" = "/fast-u2/docker";
  systemd.services.docker.unitConfig.RequiresMountsFor = [ "/fast-u2/docker" ];

  # Bluetooth radio + GUI manager (no settings app on a WM-only desktop).
  hardware.bluetooth.enable = true;
  hardware.bluetooth.powerOnBoot = true;
  services.blueman.enable = true;

  # Astro A50: present ONLY "A50 Pro 1". The base station exposes two USB output endpoints
  # (its game/chat split), which PipeWire surfaces as two sinks — "A50 Pro" (pro-output-0,
  # 16-bit) and "A50 Pro 1" (pro-output-1, 24-bit). With both live, apps scatter across them
  # (CS2 in particular grabbed A50 Pro). Disable pro-output-0 so A50 Pro 1 is the only A50 sink
  # and everything converges on it — the Linux equivalent of disabling the device in Windows.
  # VERIFY the node name matches your unit: `wpctl status` (a mismatch just makes this a no-op).
  # After a wireplumber restart/relogin, `wpctl status` should list only "A50 Pro 1".
  services.pipewire.wireplumber.extraConfig."51-a50-single-output" = {
    "monitor.alsa.rules" = [
      {
        matches = [ { "node.name" = "alsa_output.usb-Logitech_A50-00.pro-output-0"; } ];
        actions.update-props."node.disabled" = true;
      }
    ];
  };

  # No mic pin here any more. The old DeepFilter filter-chain was a node in PipeWire's daemon
  # config, so it had to be told at BUILD time which mic to capture — the Scarlett's serial leaked
  # into this file, and a null target would have made the filter follow the default source, i.e.
  # itself, looping back. Cleanroom (modules/cleanroom.nix) is a PipeWire client that picks its
  # source at runtime, so the host-specific config went away with the coupling that forced it.

  # Autologin straight into Hyprland at boot. greetd's initial_session fires once with no
  # greeter; the DMS greeter default_session (modules/hyprland.nix) still handles later logins
  # (e.g. after logout). Single-user box convenience — anyone with physical access lands in
  # the session. Matches the greeter's `--cmd start-hyprland` so the session env is exported
  # identically (the wrapper programs.hyprland.enable installs).
  services.greetd.settings.initial_session = {
    command = "start-hyprland";
    user = username;
  };

  # Hyprland per-host Lua fragments the chezmoi hyprland.lua `require`s as nix.* (alongside
  # nix/gpu.lua from modules/nvidia.nix and nix/autostart.lua from modules/desktop-apps.nix). Kept here,
  # not in chezmoi, so the shared dotfile stays host-agnostic and each box owns its layout.
  # Both attrs live under ONE ${username} binding — Nix can't merge a dynamic key across
  # separate bindings in a module (see the note in modules/desktop-apps.nix).
  home-manager.users.${username}.xdg.configFile = {
    # Two-panel layout. Alienware AW3225QF (4K 240Hz) is the MAIN display, pinned to the
    # origin 0x0 — Hyprland gravitates default focus, new windows, and layer surfaces to the
    # monitor at 0,0, so origin = "primary" here. KTC U27T6 (4K 160Hz) sits physically to its
    # LEFT in PORTRAIT: `transform, 1` rotates it 90° clockwise (top edge → right), standing the
    # 3840x2160 mode up as 2160 wide × 3840 tall, which scale 1.5 renders as a 1440 × 2560
    # LOGICAL footprint — so a negative x of -1440 abuts the Alienware's left edge with no
    # gap/overlap. If the KTC comes out upside-down, swap transform 1 → 3.
    # Its y mirrors the PHYSICAL desk, so the cursor crosses straight across instead of jumping.
    # Baseline: y=-560 vertically CENTERS the two. NOTE the Alienware's scale 1.5 makes its
    # EFFECTIVE height 1440 (2160/1.5), not 2160 — so its midpoint is y=720, not 1080. The KTC
    # portrait is 2560 LOGICAL tall, so to put its midpoint at 720: y = 720 - 2560/2 = -560.
    # 2026-10: the Alienware was raised ~2" on the desk, i.e. the KTC now sits ~2" LOWER
    # relative to it. 31.5" 16:9 = 15.4" tall over 1440 logical px ≈ 93 px/in, so 2" ≈ 190px:
    # y = -560 + 190 = -370. Nudge to taste (more negative = KTC moves UP).
    #
    # MATCH BY `desc:`, NEVER BY PORT NAME. This box has TWO DRM cards — the RTX 5090 (nvidia)
    # and the Ryzen's Raphael iGPU (amdgpu) — sharing one DP-x name pool, and the split is not
    # stable across cold boots: the Alienware has been DP-6, then DP-1, now DP-4, while the
    # iGPU's own (permanently disconnected) outputs hold whichever names are left. A port-name
    # rule that loses that race silently binds to a DEAD iGPU connector, so both real panels
    # match no rule and fall back to Hyprland defaults (60Hz, scale 1, no transform, auto-placed
    # left-to-right) — the layout looks "smashed" and the HDR toggle pushes HDR at a phantom
    # output. `desc:` matches the EDID make/model/serial, which no probe order can renumber.
    # Strings come from the `description` field of `hyprctl monitors all`; re-check only when a
    # panel is actually replaced — re-cabling and port swaps no longer matter.
    #
    # The per-monitor workspace binds still care about ports: hyprland.lua namespaces workspaces
    # by Hyprland monitor *id* (id 0 -> ws 1-10, id 1 -> ws 11-20; the old hyprsome scheme), and
    # at COLD BOOT ids follow DRM connector order, so the lowest-numbered CONNECTED port wins id 0.
    # Keep the Alienware on the lower of the two good nvidia DPs so it stays id 0 = the primary
    # workspace set and new windows/games default to it
    # instead of the portrait KTC. NOTE: the old Dell would NOT link on the 5090's remaining DP
    # (DP-6 — dead/marginal); never retested with the KTC. Live hotplug can assign ids out of
    # connector order — only a cold boot is canonical.
    #
    # Alienware scale 1.5: at scale 1 a 31.5" 4K panel renders the full 3840x2160 logically,
    # so the UI (incl. DMS) is microscopic — DMS honours the Hyprland scale, the scale was
    # just wrong. 1.5 -> logical 2560x1440, which divides the mode into whole px (3840/1.5,
    # 2160/1.5 both integer) so Hyprland won't nudge + warn. Drop back to 1.25 (-> 3072x1728)
    # if the UI is now too big. The KTC runs the SAME 1.5, for the same whole-px reason
    # (3840/1.5, 2160/1.5) and because it makes the 2026-08 panel swap a pure drop-in: 4K
    # portrait at 1.5 is logically 1440x2560 — byte-identical to the 1440p Dell S2719DGF it
    # replaced at scale 1 — so the position math above needed NO change and apparent text size
    # is unchanged (both land at ~109 logical PPI). The win is 4× the physical pixels behind
    # the same layout, not more screen real estate.
    #
    # HDR10 on the AW3225QF (QD-OLED) only — unlocks the panel's high peak luminance that SDR
    # firmware-caps at ~250 nits. The KTC stays SDR *deliberately* — don't "fix" it by adding
    # cm, hdr. Its EDID does advertise HDR10 (SMPTE ST2084 + BT2020RGB/YCC, 10-bit), but at
    # 400 cd/m² desired peak with NO local dimming — the tell is that its max-luminance figures
    # WITH and WITHOUT local dimming are identical (417.7 both). On a panel like that HDR buys
    # raised blacks and tone-mapped SDR, not highlight headroom. Re-check with `edid-decode`
    # if the panel ever changes.
    #   bitdepth = 10   = 10-bit output (required for HDR)
    #   cm = "hdr"      = wide gamut + PQ/ST2084 transfer (HDR10; no Dolby Vision on Wayland)
    #   sdrbrightness   = brightness multiplier for SDR content in HDR mode — the dimness knob
    #   sdrsaturation   = SDR saturation in HDR mode (raise slightly if colors look pale)
    # Tune sdrbrightness live (no rebuild) — hl.monitor MERGES into the existing rule for that
    # output, so only the changed field is needed:
    #   hyprctl eval 'hl.monitor({ output = "desc:Dell Inc. AW3225QF 5K46YZ3", sdrbrightness = 10 })'
    # sdrbrightness 12.5 ~ near-peak SDR white; sdrsaturation 1.2 counters SDR-in-HDR washout.
    # Tuned by eye — drop sdrbrightness if too bright/fatiguing. Do NOT add the old
    # xx_color_management_v4 / ENABLE_HDR_WSI / cm_auto_hdr env vars — cm-v4 is stable now
    # and they break it.
    # The module RETURNS its spec list: hyprland.lua's HDR toggle (Super+Shift+B) re-applies the
    # `cm = "hdr"` entries from it, so this file stays the single source of truth for HDR.
    "hypr/nix/monitors.lua".text = ''
      -- Written by the flake (hosts/desktop/default.nix). Do not edit by hand.
      local monitors = {
        { output = "desc:Dell Inc. AW3225QF 5K46YZ3", mode = "3840x2160@240", position = "0x0", scale = 1.5,
          bitdepth = 10, cm = "hdr", sdrbrightness = 12.5, sdrsaturation = 1.2 },
        { output = "desc:Shenzhen KTC Technology Group U27T6 0000000000001", mode = "3840x2160@160",
          position = "-1440x-370", scale = 1.5, transform = 1 },
      }
      for _, m in ipairs(monitors) do hl.monitor(m) end

      -- Focus the Alienware at login so new windows open there by default. Belt-and-braces on
      -- top of its 0x0 placement. Lives here rather than in the chezmoi hyprland.lua because
      -- it names a specific panel: it was `focusmonitor DP-1` there, and once DP-1 became a
      -- disconnected iGPU connector it silently no-op'd for who knows how long. `desc:` can't
      -- rot that way.
      hl.on("hyprland.start", function()
        hl.dispatch(hl.dsp.focus({ monitor = "desc:Dell Inc. AW3225QF 5K46YZ3" }))
      end)

      return monitors
    '';
    # Mouse feel (host-specific). sensitivity 0 = no accel change; flat = raw 1:1 movement.
    "hypr/nix/input.lua".text = ''
      -- Written by the flake (hosts/desktop/default.nix). Do not edit by hand.
      hl.config({ input = { sensitivity = 0, accel_profile = "flat" } })
    '';
  };
}

