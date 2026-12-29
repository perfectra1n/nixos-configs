# Host × module matrix

Which modules each host opts into (defined in `flake.nix`'s `mkHost` calls). `common`,
`facter`, `system-diff`, `nix-cache`, `hosts/<name>`, sops-nix, home-manager, and
`home/common.nix` are implicit on **every** host and omitted from the table.

| Module / home import | desktop | laptop | server | kanbot-1 |
|----------------------|:-------:|:------:|:------:|:--------:|
| `modules/desktop-base.nix` | ✅ | ✅ | — | — |
| `modules/hyprland.nix` | ✅ | ✅ | — | — |
| `modules/dms-djinn.nix` | ✅ | ✅ | — | — |
| `modules/gaming.nix` | ✅ | ✅ | — | — |
| `modules/nvidia.nix` | ✅ | — | — | — |
| `modules/amd.nix` | — | ✅ | — | — |
| `modules/laptop.nix` | — | ✅ | — | — |
| `modules/pentest.nix` | ✅ | ✅ | — | — |
| `modules/ios-tools.nix` | ✅ | ✅ | — | — |
| `modules/desktop-apps.nix` | ✅ | ✅ | — | — |
| `modules/zettel.nix` | ✅ | ✅ | — | — |
| `modules/cleanroom.nix` | ✅ | ✅ | — | — |
| `modules/peripherals.nix` | ✅ | ✅ | — | — |
| `modules/printing.nix` | ✅ | ✅ | — | — |
| `modules/rclone-mounts.nix` | ✅ | ✅ | — | — |
| `modules/ios-backup.nix` | ✅ | — | — | — |
| `modules/kanbot-runner.nix` | ✅ | — | — | ✅ |
| `inputs.chaotic.nixosModules.default` | ✅ | — | — | — |
| `modules/server.nix` | — | — | ✅ | ✅ |
| `modules/dotfiles.nix` | ✅ | ✅ | — | ✅ |
| `modules/git-credentials.nix` | ✅ | ✅ | — | ✅ |
| `modules/docker-credentials.nix` | ✅ | ✅ | — | ✅ |
| `modules/forge-cli.nix` | ✅ | ✅ | — | ✅ |
| `modules/rust-build-cache.nix` | ✅ | ✅ | — | ✅ |
| `modules/oomd.nix` | ✅ | ✅ | — | ✅ |
| `modules/earlyoom.nix` | — | — | — | ✅ |
| `modules/smb-mounts.nix` | ✅ | ✅ | — | ✅ |
| `modules/playwright.nix` | — | — | — | ✅ |
| `home/gui.nix` (homeModules) | ✅ | ✅ | — | — |
| `home/docker.nix` (homeModules) | ✅ | ✅ | — | ✅ |

Transitively, `modules/hyprland.nix` imports `modules/chromium-cm-fix.nix` and the DMS
modules, so those reach desktop + laptop too.

`modules/peripherals.nix` is physical-device management for the graphical hosts: gaming mice
(`ratbagd`/Piper), RGB (OpenRGB), QMK/VIA keyboards (Vial + the `plugdev` udev access), and the
Logitech receiver rules — it replaced Solaar. It also carries a `libratbag` overlay that builds
the package from upstream **git master** instead of nixpkgs' 0.18 release: the **G502 X PLUS**
(onboard-profile format `0x05`, wireless PID `046d:4099`) is only supported by libratbag commits
merged after v0.18 (#1693/#1728/#1799). Drop the overlay once nixpkgs ships libratbag > 0.18.

`modules/printing.nix` is the CUPS/SANE stack. Note it also declares `services.avahi` — the same
block `modules/miracast.nix` sets on laptop. Equal boolean definitions merge, so that's not a
conflict; it's declared in both because printer discovery and Chromecast discovery each genuinely
need mDNS, and desktop has no miracast.nix to inherit it from.

## Per-host notes

### desktop — bare-metal, NVIDIA
- Wayland + Hyprland + gaming + pentest + apps.
- `boot.kernelPackages = pkgs.linuxPackages_cachyos` (CachyOS kernel, via the `chaotic`
  input) — pairs with the `scx` scheduler.
- systemd-boot (UEFI); Bluetooth + Blueman.
- greetd `initial_session` autologin straight into Hyprland (the DMS greeter still handles relogin).
- NVIDIA driver pinned to `nvidiaPackages.latest` (see `modules/nvidia.nix`).
- Swap `modules/nvidia.nix` → `modules/amd.nix` if the box is AMD.
- Nightly Wi-Fi iOS device backups (`modules/ios-backup.nix`) — desktop-only because it is
  the machine the phones USB-pair with; the timer only exists once the `ios/backup_devices`
  sops secret is present (see the module header for the per-device runbook).
- The kanbot runner (`modules/kanbot-runner.nix`): a user service that hosts the Claude Code
  sessions of the kanbot daemon running in the cluster — one of two runners, with `kanbot-1`.
  Inert (skipped, not failed) until chezmoi lands `~/.config/kanbot/runner.token`.

### laptop — bare-metal, AMD
- Same desktop stack as `desktop`, with `modules/amd.nix` + `modules/laptop.nix` (power
  management, lid, backlight, fwupd).
- Runs `scx` on the **stock** kernel (no chaotic).
- systemd-boot (UEFI); Bluetooth + Blueman.

### server — headless
- `modules/server.nix` only: SSH key-only, sleep disabled, journald capped, ops CLI.
- No desktop, no `home/gui.nix`. Supports BIOS GRUB too (see the host file).

### kanbot-1 — headless kanbot runner, one PM9A3
- `modules/server.nix` + `modules/kanbot-runner.nix` + the dev stack cherry-picked from
  `graphical` (chezmoi, git/docker credentials, sccache, oomd, the SMB mount that holds kanbot's
  `evidence_root`) — but not `graphical` itself, so no Hyprland/Steam/Electron/CachyOS kernel.
- A second runner alongside the desktop's, with its **own** registered token: chezmoi's
  `runner.token` template picks `dotfiles/.kanbot-runner-tokens/<hostname>.token.age`, and renders
  nothing (runner stays skipped) for a host without one.
- Lingering is on (from the runner module), so the user unit starts at boot with nobody logged in.
- `modules/earlyoom.nix`: under memory pressure, kills the biggest single process (compilers first)
  so a runaway build fails without taking its session or the box with it; plus zram at 25% of RAM.
- Playwright + Chromium (`modules/playwright.nix`), the headless subset of what the desktop gets
  from `modules/desktop-apps.nix`: nix-built browsers via `PLAYWRIGHT_BROWSERS_PATH`, plus fonts.
- Everything — root, `/nix`, `$HOME`, Docker's data-root — on the single PM9A3. Bring-up runbook
  in `hosts/kanbot-1/default.nix`.

## Adding a host

`NAME=<name> mise run new-host`, then `mise run verify`.

That is the entire procedure. `flake.nix` derives `nixosConfigurations` from `hosts/` via
`readDir`, and the CI matrix is generated from `ls hosts`, so there is no `mkHost` entry to add
and no matrix to edit. The task scaffolds `hosts/<name>/{default.nix,spec.nix,hardware-configuration.nix}`;
edit `spec.nix` if the box is not a plain server.

One thing it cannot do: a new host still has to be added to the branch-protection
required-checks list by hand.
