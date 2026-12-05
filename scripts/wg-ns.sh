# wg-ns — run a wg-quick tunnel inside its own network namespace, so ONLY commands you run through
# it use the tunnel. The host's routing and DNS stay untouched. This is the fix when a remote network
# overlaps the home LAN (e.g. both have 192.168.1.1): plain routing can't tell the two apart, a
# namespace can.
#
#   wg-ns <conf> up                  create namespace + tunnel from /etc/wireguard/<conf>.conf
#   wg-ns <conf> down                remove namespace + tunnel
#   wg-ns <conf> status              handshake, routes, optional reachability probe
#   wg-ns <conf> exec -- <cmd...>    run a command inside, as you, with your environment
#   wg-ns <conf> shell               interactive $SHELL inside
#   wg-ns list                       namespaces that hold a wg-ns tunnel
#
# Per-tunnel knobs (environment variables, all optional):
#   WG_NS_NAME   namespace name               (default: <conf>)
#   WG_NS_IF     interface name, <=15 chars   (default: wg-<first 12 chars of conf>)
#   WG_NS_DNS    resolvers inside, comma list (default: the conf's DNS=)
#   WG_NS_MTU    interface MTU                (default: the conf's MTU=, else 1420)
#   WG_NS_PROBE  host:port to test in status  (default: none)
# Your whole environment carries into `exec`/`shell` (sudo -E), so set KUBECONFIG etc. before calling.
# Inside, WG_NS is set to the namespace name — handy for prompts and for scripts that re-exec themselves.
#
# How: the interface is created in the MAIN namespace (so its encrypted UDP socket keeps using the
# normal internet), configured with `wg-quick strip`, then MOVED into the namespace, where it gets
# the address, MTU and AllowedIPs routes. Needs sudo. wg-quick itself is never run, so the conf's
# PostUp/PreDown/Table lines are ignored.

usage() {
  cat >&2 <<'EOF'
usage: wg-ns <conf> up|down|status       tunnel from /etc/wireguard/<conf>.conf in netns <conf>
       wg-ns <conf> exec -- <cmd...>     run a command inside, as you
       wg-ns <conf> shell                interactive shell inside
       wg-ns list                        namespaces holding a wg-ns tunnel
env:   WG_NS_NAME WG_NS_IF WG_NS_DNS WG_NS_MTU WG_NS_PROBE (see header of wg-ns.sh)
EOF
  exit 2
}

# Root commands keep our PATH (nix-store wg/ip/wg-quick) whatever sudo's secure_path says.
root() { sudo env "PATH=$PATH" "$@"; }

ns_has_wg() { root ip -n "$1" -o link show type wireguard 2>/dev/null | grep -q .; }
have_ns() { ip netns list 2>/dev/null | awk '{print $1}' | grep -qx "$NS"; }

if [[ ${1:-} == list ]]; then
  for n in $(ip netns list 2>/dev/null | awk '{print $1}'); do
    ns_has_wg "$n" && echo "$n: $(root ip -n "$n" -o link show type wireguard | awk -F': ' '{print $2}' | cut -d@ -f1 | paste -sd' ')"
  done
  exit 0
fi

[[ $# -ge 2 ]] || usage
WGNAME=$1; CMD=$2; shift 2
CONF=/etc/wireguard/$WGNAME.conf
NS=${WG_NS_NAME:-$WGNAME}
IF=${WG_NS_IF:-wg-${WGNAME:0:12}}

# shellcheck disable=SC2016  # awk program, passed through the root() wrapper
conf_get() { root awk -F' *= *' -v k="$1" 'tolower($1)==tolower(k){print $2; exit}' "$CONF"; }

up() {
  if ip link show "$WGNAME" >/dev/null 2>&1; then
    echo "error: '$WGNAME' is up in the main namespace. Run: sudo wg-quick down $WGNAME" >&2; exit 1
  fi
  if have_ns && root ip -n "$NS" link show "$IF" >/dev/null 2>&1; then echo "already up"; status; return; fi
  root test -r "$CONF" || { echo "error: $CONF not found" >&2; exit 1; }
  local addr mtu dns nets
  addr=$(conf_get Address)
  mtu=${WG_NS_MTU:-$(conf_get MTU)}; mtu=${mtu:-1420}
  dns=${WG_NS_DNS:-$(conf_get DNS)}
  # `ip route` rejects a CIDR with host bits set (confs often say 192.168.1.1/16); normalise them.
  nets=$(conf_get AllowedIPs | tr ',' '\n' | python3 -I -c 'import sys, ipaddress
for line in sys.stdin:
    line = line.strip()
    if line:
        print(ipaddress.ip_network(line, strict=False))')

  have_ns || root ip netns add "$NS"
  root ip -n "$NS" link set lo up
  root ip link del "$IF" 2>/dev/null || true   # leftover from an interrupted `up`
  root ip link add "$IF" type wireguard
  # wg prints a harmless "nonzero host part" warning for such confs; hide only that line.
  if ! root bash -c "wg setconf '$IF' <(wg-quick strip '$WGNAME') 2>&1 | { grep -v 'nonzero host part' >&2 || true; }; exit \${PIPESTATUS[0]}"; then
    root ip link del "$IF"; echo "error: wg setconf failed" >&2; exit 1
  fi
  root ip link set "$IF" netns "$NS"
  local a n d
  for a in ${addr//,/ }; do root ip -n "$NS" addr add "$a" dev "$IF"; done
  root ip -n "$NS" link set "$IF" mtu "$mtu" up
  for n in $nets; do root ip -n "$NS" route replace "$n" dev "$IF"; done
  # `ip netns exec` bind-mounts /etc/netns/<ns>/resolv.conf over /etc/resolv.conf inside.
  root mkdir -p "/etc/netns/$NS"
  { for d in ${dns//,/ }; do echo "nameserver $d"; done; echo "options edns0 timeout:2"; } \
    | root tee "/etc/netns/$NS/resolv.conf" >/dev/null
  echo "up: namespace '$NS', interface $IF (mtu $mtu), routes: $(echo "$nets" | paste -sd' ')"
  status
}

down() {
  if have_ns; then root ip netns del "$NS" && echo "namespace '$NS' removed"; else echo "namespace '$NS' not up"; fi
  root ip link del "$IF" 2>/dev/null || true
  root rm -rf "/etc/netns/$NS"
}

status() {
  if ! have_ns; then echo "namespace '$NS': not present"; return 1; fi
  echo "== namespace '$NS'"
  root ip netns exec "$NS" wg show "$IF" 2>/dev/null | sed -n 's/^\s*\(endpoint\|latest handshake\|transfer\):/  \1:/p'
  root ip -n "$NS" route | sed 's/^/  route: /'
  [[ -n ${WG_NS_PROBE:-} ]] || return 0
  local h=${WG_NS_PROBE%:*} p=${WG_NS_PROBE#*:}
  if root ip netns exec "$NS" timeout 4 bash -c "</dev/tcp/$h/$p" 2>/dev/null; then
    echo "  probe $WG_NS_PROBE: reachable"
  else
    echo "  probe $WG_NS_PROBE: NOT reachable"
  fi
  if ip route get "$h" 2>/dev/null | grep -q "dev $WGNAME"; then echo "  note: main namespace still routes $h via $WGNAME"; fi
}

run_exec() {
  have_ns || { echo "error: namespace '$NS' not up (wg-ns $WGNAME up)" >&2; exit 1; }
  [[ ${1:-} == -- ]] && shift
  [[ $# -gt 0 ]] || { echo "usage: wg-ns $WGNAME exec -- <command...>" >&2; exit 2; }
  # Enter as root (ip netns exec needs it), then drop straight back to the calling user with their
  # environment, so ssh keys, mise tools, KUBECONFIG etc. behave exactly as outside.
  exec sudo -E ip netns exec "$NS" sudo -E -u "$USER" env "PATH=$PATH" "HOME=$HOME" "WG_NS=$NS" "$@"
}

case $CMD in
  up) up ;;
  down) down ;;
  status) status ;;
  exec) run_exec "$@" ;;
  shell) run_exec "${SHELL:-bash}" ;;
  *) usage ;;
esac
