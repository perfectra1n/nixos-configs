# Architecture & design decisions

Why this repo is shaped the way it is. The root [`CLAUDE.md`](../CLAUDE.md) states the
rules; this explains the reasoning behind them.

## Plain `mkHost` factory — no framework

This is a hand-rolled flake: a small `mkHost` function in `flake.nix` and a flat directory
of single-concern modules. snowfall-lib and flake-parts were **deliberately rejected** —
for a handful of personal hosts they add a layer of indirection and magic that costs more
in "where does this come from?" than it saves in boilerplate. The whole control flow fits
on one screen of `flake.nix`, which is the point.

```nix
mkHost = hostName: { extraModules ? [ ], homeModules ? [ ] }:
  nixpkgs.lib.nixosSystem {
    specialArgs = { inherit inputs hostName username; };
    modules = [ common facter ./hosts/${hostName} sops home-manager { … } ] ++ extraModules;
  };
```

Every host gets `common` + `facter` + its `hosts/<name>` dir + sops + home-manager + the
base `home/common.nix`, then **opts into** features via `extraModules` (system) and
`homeModules` (home-manager, graphical hosts add `home/gui.nix`).

## Composition, not cross-import

Modules never `import` each other. A host gains a feature by listing the module in its
`hosts/<name>/spec.nix`, so the full feature set of a host is readable in one place. This avoids
hidden dependency graphs where enabling one module silently drags in others.

`spec.nix` is a plain function — `{ inputs, graphical } -> { extraModules, homeModules }` — that
`mkHost` consumes. It is **not** a NixOS module, which is why this is still composition rather than
cross-import, and why it is named `spec.nix` and not `modules.nix`: it sits next to `default.nix`,
which *is* a module, and a file called `modules.nix` that isn't one would be a trap.

Modules shared by BOTH graphical hosts live in the `graphical` list in `flake.nix`, so they are
declared once instead of being copy-pasted into two host lists (which had already drifted apart).

`flake.nix` discovers `hosts/*` with `readDir`, so there is no host list to keep in sync — not in
the flake, not in the CI matrix. One consequence to know: `readDir` sees only **git-tracked**
content, so an unstaged `hosts/<x>/` silently does not exist rather than erroring. `mise run verify`
runs `git add -A` first, which covers the normal path — but it is the same "flakes only see tracked
files" gotcha wearing a quieter disguise.

Allowed exceptions, all intentional:
- A host's `default.nix` imports its own `hardware-configuration.nix`.
- `modules/hyprland.nix` imports `modules/chromium-cm-fix.nix` and the DMS modules — these
  register a **nixpkgs overlay** and **NixOS module options**, which can't be supplied
  through `extraModules` the way a plain config module can, so they're pulled in by the one
  module that needs them.

## The chezmoi boundary

This is the load-bearing rule of the repo. **This flake owns** system packages, services,
state, and `/etc`. **chezmoi owns `~/.config/*`** — fish, neovim, hypr, waybar, pyprland,
etc. The two never write the same path.

**One repo, two peer tools.** The chezmoi source lives in this repo under `dotfiles/`; the
repo-root `.chezmoiroot` (one line, `dotfiles`) redirects chezmoi there, so it never scans the
Nix tree and the flake never renders `dotfiles/`. `modules/dotfiles.nix` pins chezmoi's
`sourceDir` to this checkout — the one load-bearing path the merge introduced (the repo must live
where `sourceDir` points). Merging buys atomic cross-boundary commits (change a fragment and the
`hyprland.lua` that requires it in one commit) and a single clone/bootstrap; it does NOT collapse
the tooling — chezmoi keeps live-editing + age encryption, sops-nix keeps system secrets. The old
standalone `chezmoi-dotfiles` repo is archived for history, and the `chezmoi/gitea_token` sops
secret that used to gate cloning it is retired (its now-orphaned ciphertext in `secrets.yaml` can
be pruned anytime via `mise run secrets:edit`).

Consequences baked into the code:
- No `programs.fish` / `programs.neovim` / generic `xdg.configFile` in home-manager —
  those generate files under `~/.config` and would fight chezmoi. fish-as-login-shell is
  set system-side (`modules/common.nix`); `mise` is installed as a bare package and
  activated by a chezmoi-managed `fish/conf.d` snippet.
- **Allowed flake-written fragments** — Lua modules under `hypr/nix/`, all `require`d (as
  `nix.*`) by the chezmoi `hyprland.lua`. The `nix/` directory is the ownership marker, mirroring
  DMS's `dms/`:
  - `hypr/nix/gpu.lua` — GPU env vars, written by `modules/{nvidia,amd}.nix` (hardware-specific,
    so the flake is the right owner).
  - `hypr/nix/monitors.lua` + `hypr/nix/input.lua` — per-host monitor layout and mouse/touchpad
    feel, written by `hosts/<name>/default.nix`. `monitors.lua` `return`s its spec list so the
    chezmoi config's HDR toggle can re-apply the `cm = "hdr"` entries without restating them.
  - `hypr/nix/autostart.lua` — the `hyprland.start` daemon list (Lua's `exec-once`), written by
    `modules/desktop-apps.nix`. The flake owns it because it autostarts daemons the *flake*
    installs (`dms`, `pypr`, `hyprshell`, …); keeping the list next to the packages stops the two
    drifting apart. **Requires** the chezmoi `hyprland.lua` to `require("nix.autostart")`.

## Secrets — sops-nix

**Single-key model:** one age identity decrypts every secret on every host. `sops-nix`
reads it from `sops.age.keyFile` (`/var/lib/sops-nix/key.txt`) at activation; the private
key lives in Bitwarden and a fresh box pulls it down via `mise run secrets:key-bootstrap`
(also invoked automatically by `mise run apply`). This deliberately trades per-host isolation for
zero-enrollment bootstrap — see the comment at the top of `.sops.yaml`. (`sshKeyPaths` stays
configured as a fallback.) Wiring lives in `modules/common.nix` but is **inert until you
declare a `sops.secrets.*` entry**, so a fresh checkout still evaluates (CI stays green). The
shipped `secrets/secrets.yaml` holds real sops-encrypted values (keys visible, values
ciphertext — safe in the public repo), and `validateSopsFiles = true` checks its sops
structure at every eval without needing the key. `.sops.yaml` is CLI-only (for the `sops`
tool), not read by Nix.

## Hardware detection — facter

`modules/facter.nix` uses nixpkgs' **built-in** `hardware.facter` module (the standalone
nixos-facter-modules flake was upstreamed and deprecated). It activates only when a
`hosts/<host>/facter.json` exists and exposes `config.detected.{isLaptop,nvidia,amd,wireless}`
for other modules to branch on — a stable replacement for the fragile
`nixos-generate-config` hardware scan.

## Out-of-tree pins — nvfetcher

Tools not in nixpkgs (or deliberately version-pinned) are declared in `nvfetcher.toml` with
`# renovate:` comments; `nvfetcher` resolves each to a prefetched source + SHA in
`_sources/generated.nix` (the lockfile for these), and Renovate bumps the versions and
refills hashes. Static Go binaries (`kubectl`, `talosctl`) are installed as-is via the
`mkBin` helper in `modules/common.nix`. **After editing `nvfetcher.toml` you must run `nvfetcher` and
`git add _sources/generated.nix`** or the new pin is invisible / breaks eval.

One pin sits outside both nvfetcher and Renovate: the Djinn DMS plugin (`djinn-pin.json`, read by
`modules/dms-djinn.nix`). It is a private repo on a forge whose hostname is a secret, so public CI
can neither reach nor name it — `nix run .#bump-djinn` (also run by `mise run bump`) looks up the
newest release tag locally, through the sops-rendered host and your git credentials.

## CI-green on a fresh checkout

Eval must never hard-require a decrypted secret or a real machine: not-yet-installed
hosts ship a placeholder `hardware-configuration.nix` (currently `server`), and
secret-consuming modules gate on key *presence* in `secrets.yaml` (sops keeps YAML keys
plaintext), so `nix build --dry-run` works on a fresh checkout. The rule: don't add
anything that hard-requires a real secret or hardware report at **eval** time. (Build
time is fine — e.g. the CachyOS kernel and DMS's quickshell only build on a real switch.)

## Flake inputs and why each exists

| Input | Why it's here | Used by |
|-------|---------------|---------|
| `nixpkgs` (nixos-unstable) | Package set. | everything |
| `home-manager` | Per-user config; follows nixpkgs. | `flake.nix` |
| `sops-nix` | Activation-time secret decryption. | `modules/common.nix` |
| `hyprswitch` | GUI Alt+Tab switcher (`hyprshell`); not in nixpkgs. | `modules/hyprland.nix` |
| `dms` + `dms-plugin-registry` | DankMaterialShell (Quickshell Wayland shell) + declarative plugins. | `modules/hyprland.nix` |
| `chaotic` | CachyOS kernel + its binary cache. **Does not follow nixpkgs** — following it would force a local kernel compile and miss the chaotic cache. | `desktop` host only |
| `trilium` | Trilium Notes from upstream's own flake; nixpkgs only repacks the release zip and trails main. Builds from source (pnpm2nix), so it is **uncached and uses IFD** — eval now touches the network. | `modules/chromium-cm-fix.nix` |
| `cleanroom` | Our webcam/mic effects daemon (blur + DeepFilterNet denoise) — replaced NV Broadcast, the pinned v4l2loopback node, and the DeepFilter filter-chain. A Rust workspace over an `ort` FOD: **uncached upstream**, so CI compiles it once per nixpkgs bump; our attic cache covers the LAN. | `modules/cleanroom.nix` |

> `scx` (the sched_ext gaming scheduler in `modules/gaming.nix`) is a **stock nixpkgs**
> option and needs only a kernel with sched_ext (≥6.12) — it does *not* require chaotic.
> Chaotic is added solely for the CachyOS kernel on the NVIDIA desktop; the laptop runs scx
> on the stock kernel.

## LAN binary cache (`modules/nix-cache.nix`)

Every host pulls from — and pushes its own builds to — a self-hosted
[attic](https://github.com/zhaofengli/attic) cache on the homelab LAN (think
`nixcache.example.internal`; the real hostname is deliberately not in this repo).

- **Pull**: the substituter URL is a private hostname, and this repo is public with a
  gitleaks gate — so the URL is a sops secret, rendered at activation into a nix.conf
  fragment that the committed config pulls in via a constant `!include` line. Only the
  cache's *public key* is committed. Gotcha: Nix orders substituters by **priority, not
  config order** (cache.nixos.org = 40), so the URL carries `?priority=10` to put the LAN
  cache first.
- **Push**: an `attic watch-store` systemd service uploads new store paths as they
  appear. It skips anything signed by upstream keys (cache.nixos.org, chaotic), so only
  local builds land in the cache.
- **Degradation**: off-LAN, `connect-timeout = 5` bounds the stall, Nix disables the
  unreachable substituter for the invocation, and `fallback = true` converts a broken
  download into a local build. A missing fragment (fresh install, secrets not yet
  pulled) is byte-identical to stock behavior — the module is inert until
  `mise run secrets:pull` lands the `nix/*` keys.

## Why `modules/chromium-cm-fix.nix` exists

Chromium ≥141 declares its SDR UI as sRGB over `wp_color_manager_v1`, so Hyprland renders
it at ~80-nit reference brightness on an HDR output and skips the `sdrbrightness` boost —
Chrome/VSCode/Brave/Trilium/Slack look dim. Until the proper upstream fix (hyprwm/Hyprland
#14999) lands, this overlay appends `--disable-features=WaylandWpColorManagerV1` to those
apps (binary + `.desktop` Exec). It's harmless on non-HDR/AMD outputs — it just turns off
one Chromium feature — so it's applied on both Hyprland hosts. Delete the file once #14999
ships.
