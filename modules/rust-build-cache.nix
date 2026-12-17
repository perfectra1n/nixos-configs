{ config, pkgs, lib, username, ... }:

# Machine-wide Rust build sharing for every repo the user builds (mise's cargo, rust-analyzer,
# agent worktrees). Two parts, each picked over a tempting alternative:
#
# - sccache as cargo's rustc-wrapper — ONE compiled-crate cache across all projects, so
#   serde/tokio/syn compile once machine-wide, not once per repo. NOT a shared
#   `build.build-dir`: that dedups disk too, but on stable cargo it holds a single lock for the
#   whole build, so every cargo/rust-analyzer run on the box queues behind every other one
#   (fine-grain locking is nightly-only and still deadlocks — rust-lang/cargo#17508).
#   Incremental stays ON: sccache can't cache incremental crates, but those are only your own
#   workspace members in debug builds; dependencies never build incrementally, and they're the
#   part worth sharing.
# - NO linker override (mold was tried and dropped): since Rust 1.90 this target already links
#   with the bundled rust-lld, and rustc appends its own `-fuse-ld=lld` after any linker shim's
#   flag. Getting mold back needs the `-Clinker-features=-lld` rustflag, and a global
#   target.<triple>.rustflags silently REPLACES each project's own build.rustflags (e.g.
#   `--cfg tokio_unstable`) — too sharp an edge for mold's small win over lld.
# - a scratch root for one-off CARGO_TARGET_DIRs ($CARGO_SCRATCH_TARGETS/<name>). Agent sessions
#   isolate builds that way.
# - a daily sweep of target dirs (prune-cargo-targets, below) — sccache caps its own dir
#   (SCCACHE_CACHE_SIZE, LRU), but target dirs grow until something deletes them.
let
  cfg = config.rustBuildCache;

  # $CARGO_HOME/config.toml — the lowest-precedence config file, so any repo's own
  # .cargo/config.toml (or a RUSTC_WRAPPER env, e.g. a devShell) still overrides it.
  cargoConfig = (pkgs.formats.toml { }).generate "cargo-config.toml" {
    build.rustc-wrapper = lib.getExe pkgs.sccache;
  };

  home = config.users.users.${username}.home;
  scratchTargets = config.environment.sessionVariables.CARGO_SCRATCH_TARGETS;

  # A target unbuilt this long is deleted whole; it rebuilds mostly from sccache.
  keepDays = 14;

  # Replaced a weekly `cargo clean-all --keep-days 30`, which logged "Nothing to clean." every
  # week while the U.2 filled to 99%. Three gaps, each closed here:
  # - DISCOVERY: clean-all finds projects by Cargo.toml and only looks at their `target/`, so a
  #   bare CARGO_TARGET_DIR is invisible (310G of agent targets sat in ~/repos, unbuilt since
  #   October). This keys on cargo's own <profile>/.fingerprint dir instead, under every root.
  # - AGE: 30 days was too long for the churn. 14, and daily, not weekly.
  # - BURSTS: one day of agent branch builds wrote 466G of scratch targets, all of it "recent",
  #   so no age rule can bound it. The scratch root gets a size budget (LRU, like sccache's),
  #   since every scratch dir is disposable by definition. In-repo targets get no budget: those
  #   belong to someone's working tree.
  # Whole-dir granularity on purpose: deleting only the old files inside a live target dir
  # would leave fingerprints pointing at missing artifacts.
  pruneCargoTargets = pkgs.writeShellApplication {
    name = "prune-cargo-targets";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils pkgs.gnused pkgs.gawk ];
    text = ''
      shopt -s nullglob
      scratch=${lib.escapeShellArg scratchTargets}
      roots=(${lib.escapeShellArg "${home}/repos"} ${lib.escapeShellArg "${home}/.cache"} "$scratch")
      now=$(date +%s)
      freed=0

      # Last build = newest mtime in the top 4 levels. Every build renames into <profile>/deps
      # or opens an incremental session, so on all 15 scratch dirs this matched a full-tree
      # walk exactly, without stat-ing every artifact.
      built_at() {
        { find "$1" -maxdepth 4 -printf '%T@\n' 2>/dev/null || true; } | sort -n | tail -n1 | cut -d. -f1
      }

      # Never fatal: a container build can leave root-owned files this user can't delete, and
      # one stuck dir must not stop the rest of the sweep.
      remove() {
        freed=$({ du -sk "$1" 2>/dev/null || true; } | cut -f1)
        freed=''${freed:-0}
        echo "removing $1 ($((freed / 1048576))G, $2)"
        rm -rf --one-file-system "$1" || echo "  could not remove all of $1"
      }

      # Every target dir under the roots. Sorting with a trailing slash puts a nested hit
      # (target/<triple>, a build script's own target in OUT_DIR) right after its parent, where
      # the awk drops it, so a target is only ever judged whole.
      targets() {
        { find "''${roots[@]}" -xdev -mindepth 3 \( -name .git -o -name node_modules \) -prune \
            -o -type d -name .fingerprint -print -prune 2>/dev/null || true; } \
          | sed 's#/[^/]*/\.fingerprint$#/#' | LC_ALL=C sort -u \
          | awk 'p == "" || index($0, p) != 1 { print; p = $0 }' | sed 's#/$##'
      }

      cutoff=$((now - ${toString keepDays} * 86400))
      while IFS= read -r t; do
        for r in "''${roots[@]}"; do
          if [ "$t" = "$r" ]; then continue 2; fi
        done
        # A target dir never holds these. Guards against CARGO_TARGET_DIR pointed at a checkout.
        if [ -e "$t/Cargo.toml" ] || [ -e "$t/.git" ]; then
          echo "skipping $t: has Cargo.toml/.git, looks like a source tree"
          continue
        fi
        b=$(built_at "$t")
        if [ "''${b:-$now}" -lt "$cutoff" ]; then
          remove "$t" "unbuilt for $(((now - b) / 86400))d"
        fi
      done < <(targets)

      # Scratch budget: least recently built first. Anything built in the last day is left
      # alone even when over budget, since it may be mid-build; the list is sorted, so that
      # check ends the pass.
      if [ -d "$scratch" ]; then
        budget=$((${toString cfg.scratchBudgetGiB} * 1048576))
        used=$({ du -sk "$scratch" 2>/dev/null || true; } | cut -f1)
        used=''${used:-0}
        while read -r b t; do
          if [ "$used" -le "$budget" ] || [ "$b" -ge $((now - 86400)) ]; then break; fi
          remove "$t" "scratch over its ${toString cfg.scratchBudgetGiB}G budget"
          used=$((used - freed))
        done < <(for t in "$scratch"/*/; do echo "$(built_at "$t") ''${t%/}"; done | sort -n)
      fi

      # A full disk should show up in this unit's journal, not only as a failed build later.
      df -h --output=target,used,avail,pcent "''${roots[@]}" 2>/dev/null | awk '!seen[$0]++' || true
    '';
  };
in
{
  options.rustBuildCache.scratchBudgetGiB = lib.mkOption {
    type = lib.types.ints.positive;
    default = 100;
    description = ''
      Size ceiling for $CARGO_SCRATCH_TARGETS. The daily sweep deletes the least recently built
      scratch target dirs until the root is under it.
    '';
  };

  config = {
    # NixOS-level (not home.sessionVariables) so fish sees it — same reason as PKG_CONFIG_PATH in
    # modules/common.nix. A host with a roomier disk overrides these (see hosts/desktop).
    environment.sessionVariables.SCCACHE_CACHE_SIZE = lib.mkDefault "30G";
    environment.sessionVariables.CARGO_SCRATCH_TARGETS = lib.mkDefault "${home}/.cache/cargo-targets";

    home-manager.users.${username} = {
      # Flake-owned (not chezmoi) because it embeds store paths; ~/.cargo is already in
      # dotfiles/.chezmoiignore, so the two can't collide.
      home.file.".cargo/config.toml".source = cargoConfig;

      home.packages = [ pkgs.sccache pruneCargoTargets ]; # `sccache --show-stats`; `prune-cargo-targets` to sweep now

      # `cargo clean-all -i` (modules/common.nix) stays the manual, pick-by-hand tool.
      systemd.user.services.prune-cargo-targets = {
        Unit.Description = "Delete stale Rust target dirs and trim scratch targets to budget";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe pruneCargoTargets;
          Nice = 19;
          IOSchedulingClass = "idle";
        };
      };
      systemd.user.timers.prune-cargo-targets = {
        Timer = {
          OnCalendar = "daily";
          Persistent = true; # catch up after the box was off at the scheduled time
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };
  };
}
