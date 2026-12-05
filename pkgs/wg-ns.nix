# wg-ns: run a WireGuard tunnel inside its own network namespace (see scripts/wg-ns.sh).
# For remote networks whose addresses overlap the home LAN. Packaged like claude-cred: the
# flake's packages output (so `nix flake check` shellchecks it) and home/common.nix (on PATH).
# sudo is deliberately not a runtimeInput: it must be the setuid one from /run/wrappers.
{ pkgs }:
pkgs.writeShellApplication {
  name = "wg-ns";
  runtimeInputs = with pkgs; [ wireguard-tools iproute2 coreutils gnugrep bash ];
  text = builtins.readFile ../scripts/wg-ns.sh;
}
