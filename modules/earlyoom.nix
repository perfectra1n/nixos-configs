{ ... }:

# Kill the ONE process that ate the RAM, before the box chokes — for headless build hosts.
#
# Nothing did this on kanbot-1 (2026-12-23: four parallel rustc's of one crate, 8-15G each, took
# MemAvailable to ~1G four times; the last time the box went dark until it was rebooted):
# - the kernel OOM killer waits until nothing is reclaimable. With no swap it "reclaims" the page
#   cache of running binaries, which they fault straight back in — a livelock, not an OOM.
# - systemd-oomd (oomd.nix) wants 80% pressure for 30s, which was not reached. And it kills whole
#   CGROUPS: here a tmux pane, i.e. the Claude session along with its build. Kept as a last resort.
# earlyoom watches MemAvailable and signals a single process: the build fails, the session survives
# to read the error and retry.
#
# Not for the desktop: the biggest process there may be a game, a VM or an editor with unsaved work.
{
  # A cushion, not capacity: parks idle pages, and softens a spike too fast for earlyoom. Small, and
  # with no disk swap behind it — more would only turn a quick build failure into a long crawl.
  # Keep paired with swappiness=100: zram is cheap, so prefer it over dropping page cache (same
  # reasoning as gaming.nix).
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 25;
  };
  boot.kernel.sysctl."vm.swappiness" = 100;

  services.earlyoom = {
    enable = true;
    # SIGTERM / SIGKILL points, in % of RAM (~5G / ~2.5G of 62G). Outside the incidents above,
    # kanbot-1 never went under 8% in two weeks of metrics.
    freeMemThreshold = 8;
    freeMemKillThreshold = 4;
    # 100 = act on RAM alone. earlyoom otherwise waits until swap is ALSO low, and in a VM with this
    # zram a growing hog took RAM under 1% available before a 50% or 80% limit tripped — the range
    # where kanbot-1 hung. At 100 it got a clean SIGTERM at ~8%.
    freeSwapThreshold = 100;
    freeSwapKillThreshold = 100;
    extraArgs = [
      # The default ranks by oom_score, which adds oom_score_adj: every systemd user unit inherits
      # +100-200, so the 6M kanbot runner (800) and `systemd --user` (733) outrank an 8G rustc (687),
      # and killing the user manager ends every tmux pane at once.
      "--sort-by-rss"
      # Counts these as 3G bigger, so a build goes before anything else of similar size.
      "--prefer"
      "^(rustc|clippy-driver|rust-lld|ld\\.lld|cc1plus)$"
      # Never these, whatever their size: losing one loses every session. claude is deliberately NOT
      # listed, since one that really leaks must still be killable.
      # ⚠ Not --avoid: in 1.9.0 it makes small processes' size negative, which with --sort-by-rss
      # can SELECT the avoided process (rfjakob/earlyoom#377, fixed after 1.9.0).
      "--ignore"
      "^(systemd|\\(sd-pam\\)|dbus-.*|tmux.*|sshd.*|kanbot|dockerd|containerd)$"
    ];
  };

  # If RAM vanishes too fast for earlyoom, the kernel's killer also picks one process — but systemd's
  # default policy (stop) then tears down that process's whole unit, so one dead rustc would take
  # its tmux pane with it. Only affects panes opened after the user manager restarts (a reboot).
  systemd.user.settings.Manager.DefaultOOMPolicy = "continue";
}
