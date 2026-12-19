# bump-djinn — repoint djinn-pin.json at the newest release tag of the Djinn DMS plugin.
#
# BODY ONLY: writeShellApplication (flake.nix) injects the shebang + `set -euo pipefail`, gates it
# on shellcheck at build time, and pins runtimeInputs — same treatment as gen-manifests/whatchanged.
#
# Why this is a LOCAL app and not a Renovate manager like every other pin: Djinn is a private repo
# on a forge whose hostname is a secret (see modules/dms-djinn.nix). Renovate runs in public CI —
# it would need the host + a token as Actions secrets and would print the source URL in a public
# PR body. So the lookup happens here instead, through the same sops-rendered host list and
# ~/.git-credentials the activation fetch uses. `mise run bump` calls this, so Djinn moves with
# the flake inputs.
#
# The hostname never reaches the terminal: git's stderr (which echoes the URL) is dropped and
# hosts are reported by position only.
#
# Run from the repo root, like sync-mise-pins.

pin="${1:-djinn-pin.json}"
hosts=/run/secrets/rendered/djinn-forge-hosts

# No render = this host doesn't run the plugin (or hasn't switched yet). Not an error: `mise run
# bump` must still work on the server.
[ -r "$hosts" ] || { echo ">> bump-djinn: $hosts not readable — skipping (host without Djinn?)" >&2; exit 0; }

repo=$(jq -er .repo "$pin")
cur=$(jq -er .tag "$pin")

# Both names are tried in order, as in the module: the creds get refused on one and accepted on
# the other of the SAME Forgejo, and which is which drifts.
refs="" n=0
while read -r host; do
  [ -n "$host" ] || continue
  n=$((n + 1))
  if refs=$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags "https://$host/$repo" 2>/dev/null) && [ -n "$refs" ]; then
    break
  fi
  echo ">> bump-djinn: forge host #$n gave no tags (offline? auth?)" >&2
  refs=""
done < "$hosts"
[ -n "$refs" ] || { echo ">> bump-djinn: could not list Djinn tags on any forge host" >&2; exit 1; }

# Release tags only (bare or v-prefixed x.y.z) — a pre-release or stray tag never becomes the pin.
latest=$(awk '{ sub("^refs/tags/", "", $2); sub(/\^\{\}$/, "", $2); print $2 }' <<<"$refs" \
  | grep -E '^v?[0-9]+(\.[0-9]+)+$' | sort -uV | tail -n1)
[ -n "$latest" ] || { echo ">> bump-djinn: no release-shaped tags found" >&2; exit 1; }

# The module verifies FETCH_HEAD^{commit}, so pin the PEELED commit: an annotated tag lists its
# commit on the `^{}` line, a lightweight tag only has the plain one.
rev=$(awk -v t="refs/tags/$latest" '$2 == t "^{}" { peeled = $1 } $2 == t { plain = $1 }
  END { print (peeled != "" ? peeled : plain) }' <<<"$refs")

if [ "$latest" = "$cur" ] && [ "$rev" = "$(jq -er .rev "$pin")" ]; then
  echo ">> djinn = $cur (already latest)"
  exit 0
fi

# Same tag, different commit = upstream MOVED a release tag. Refuse to follow it silently — that
# is exactly what the activation-time rev check exists to catch.
if [ "$latest" = "$cur" ]; then
  echo ">> bump-djinn: tag $cur now points at $rev, not the pinned rev — tag was moved; edit $pin by hand if that is expected" >&2
  exit 1
fi

tmp=$(mktemp)
jq --arg tag "$latest" --arg rev "$rev" '.tag = $tag | .rev = $rev' "$pin" > "$tmp"
cat "$tmp" > "$pin"
rm -f "$tmp"
echo ">> djinn: $cur -> $latest ($rev)"
