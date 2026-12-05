# wg-ns: run a WireGuard tunnel inside its own network namespace.
#
# Why: if the remote network uses the same addresses as your home LAN, `wg-quick up` on the host
# breaks the LAN. With wg-ns, only commands started through `exec` or `shell` see the tunnel;
# everything else on the machine keeps using the normal network.

usage() {
  cat >&2 <<'EOF'
usage:
  wg-ns NAME up                   start the tunnel from /etc/wireguard/NAME.conf
  wg-ns NAME down                 stop it
  wg-ns NAME status               show the handshake and routes
  wg-ns NAME exec -- COMMAND...   run one command inside the tunnel
  wg-ns NAME shell                open your shell inside the tunnel

optional environment variables:
  WG_NS_NAME    namespace name                 (default: NAME)
  WG_NS_IF      interface name, max 15 chars   (default: wg-NAME)
  WG_NS_DNS     DNS servers, comma separated   (default: DNS= from the conf)
  WG_NS_PROBE   host:port that `status` tries  (default: none)
EOF
  exit 2
}

[[ $# -ge 2 ]] || usage
name=$1
action=$2
shift 2

conf=/etc/wireguard/$name.conf
ns=${WG_NS_NAME:-$name}
iface=${WG_NS_IF:-wg-$name}
iface=${iface:0:15}   # Linux interface names are at most 15 characters

die() { echo "error: $*" >&2; exit 1; }

namespace_exists() { ip netns list | grep -q "^$ns\b"; }

# Read Address, MTU and DNS from the conf. Keys are case-insensitive, as in wg-quick.
read_conf() {
  address='' mtu='' dns=''
  while IFS='=' read -r key value; do
    key=${key// /}
    value=${value// /}
    case ${key,,} in
      address) address=$value ;;
      mtu) mtu=$value ;;
      dns) dns=$value ;;
    esac
  done < <(sudo cat "$conf")
}

start() {
  if ip link show "$name" &>/dev/null; then
    die "'$name' is already up on the host. Run: sudo wg-quick down $name"
  fi
  if namespace_exists && sudo ip -n "$ns" link show "$iface" &>/dev/null; then
    echo "Already up."
    show_status
    return
  fi
  sudo test -f "$conf" || die "$conf not found"
  read_conf

  # 1. Create the interface on the host and load the keys and peer from the conf.
  #    It is created on the host so its encrypted traffic keeps using the normal internet.
  #    (`wg-quick strip` drops the wg-quick-only keys like Address and DNS.)
  sudo ip link delete "$iface" 2>/dev/null || true   # leftover from a failed earlier start
  sudo ip link add "$iface" type wireguard
  sudo wg-quick strip "$name" | sudo wg setconf "$iface" /dev/stdin

  # 2. Move the interface into the namespace.
  namespace_exists || sudo ip netns add "$ns"
  sudo ip link set "$iface" netns "$ns"

  # 3. Inside the namespace: give it its address, bring it up, and route AllowedIPs through it.
  #    `wg show allowed-ips` prints them cleaned up (192.168.1.1/16 -> 192.168.0.0/16).
  for addr in ${address//,/ }; do
    sudo ip -n "$ns" addr add "$addr" dev "$iface"
  done
  sudo ip -n "$ns" link set lo up
  sudo ip -n "$ns" link set "$iface" mtu "${mtu:-1420}" up
  for net in $(sudo ip netns exec "$ns" wg show "$iface" allowed-ips | cut -f2); do
    sudo ip -n "$ns" route add "$net" dev "$iface"
  done

  # 4. DNS: `ip netns exec` shows /etc/netns/NS/resolv.conf as /etc/resolv.conf inside.
  dns=${WG_NS_DNS:-$dns}
  sudo mkdir -p "/etc/netns/$ns"
  # shellcheck disable=SC2086  # split the space-separated list into one line per server
  printf 'nameserver %s\n' ${dns//,/ } | sudo tee "/etc/netns/$ns/resolv.conf" >/dev/null

  echo "Up: namespace '$ns', interface $iface."
  show_status
}

stop() {
  # Deleting the namespace also deletes the interface inside it.
  if namespace_exists; then
    sudo ip netns delete "$ns"
    echo "Stopped: namespace '$ns' removed."
  else
    echo "Not running."
  fi
  sudo rm -rf "/etc/netns/$ns"
}

show_status() {
  namespace_exists || { echo "Not running."; return 1; }
  sudo ip netns exec "$ns" wg show "$iface"
  echo
  echo "routes inside '$ns':"
  sudo ip -n "$ns" route
  if [[ -n ${WG_NS_PROBE:-} ]]; then
    host=${WG_NS_PROBE%:*}
    port=${WG_NS_PROBE#*:}
    if sudo ip netns exec "$ns" timeout 4 bash -c "</dev/tcp/$host/$port" 2>/dev/null; then
      echo "probe $WG_NS_PROBE: reachable"
    else
      echo "probe $WG_NS_PROBE: NOT reachable"
    fi
  fi
}

run_inside() {
  namespace_exists || die "not running. Start it with: wg-ns $name up"
  # Entering a namespace needs root, so: sudo into the namespace, then sudo straight back to you.
  # -E and the explicit PATH/HOME keep your environment (KUBECONFIG, ssh keys, mise tools, ...).
  exec sudo -E ip netns exec "$ns" \
    sudo -E -u "$USER" env "PATH=$PATH" "HOME=$HOME" "WG_NS=$ns" "$@"
}

case $action in
  up) start ;;
  down) stop ;;
  status) show_status ;;
  exec)
    [[ ${1:-} == -- ]] && shift
    [[ $# -gt 0 ]] || die "usage: wg-ns $name exec -- COMMAND..."
    run_inside "$@"
    ;;
  shell) run_inside "${SHELL:-bash}" ;;
  *) usage ;;
esac
