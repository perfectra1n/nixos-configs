# wg-ns: run a wg-quick tunnel inside its own network namespace (see scripts/wg-ns.sh header).
# One definition, two consumers like claude-cred: the flake's packages output (so `nix flake
# check` shellchecks it) and home/common.nix (on PATH on every host). Used by the duck cluster
# (~/repos/KUBE: `wg-ns duck …`) and Barakat office (barakat-dental-management/scripts/office-ns.sh)
# tunnels, whose AllowedIPs overlap the home LAN. sudo is deliberately NOT a runtimeInput: it must
# be the setuid /run/wrappers one from the caller's PATH.
{ pkgs }:
pkgs.writeShellApplication {
  name = "wg-ns";
  runtimeInputs = with pkgs; [ wireguard-tools iproute2 python3 gawk gnugrep gnused coreutils bash ];
  text = builtins.readFile ../scripts/wg-ns.sh;
}
