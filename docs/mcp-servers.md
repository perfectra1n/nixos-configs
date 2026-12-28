# Claude Code in these dotfiles — MCP servers & plugins

How this repo makes Claude Code's setup follow you onto every machine: the **HTTP MCP servers**
(most of this doc) and the **plugins** ([last section](#plugins)). MCP servers carry bearer
tokens, so they lean on the [one-key / two-channel secrets
model](chezmoi.md#secrets-one-key-two-encryption-systems) — read that first if the `secrets.fish` /
age plumbing is unfamiliar. Plugins carry no secrets and are simpler. Both share one theme: the
repo holds a **source**, and nothing reaches `$HOME` until `chezmoi apply` renders it.

## The three moving parts

An MCP server is fully defined by **three artifacts that must agree**. Miss one and it
half-works — the classic failure is a token synced into `secrets.fish` but no `mcp.json`
block (or vice-versa), so nothing loads.

| Artifact | Owner | Holds | File |
|----------|-------|-------|------|
| **Server block** | git (plaintext) | transport + URL + headers, as `${VAR}` refs — **no secrets** | [`dotfiles/dot_config/claude/mcp.json`](../dotfiles/dot_config/claude/mcp.json) |
| **Manifest rows** | git (plaintext) | which Bitwarden item/field each `${VAR}` pulls from | `FISHENV_MANIFEST` in [`scripts/secrets-sync.py`](../scripts/secrets-sync.py) |
| **The secret** | Bitwarden → age | the actual URL + bearer, synced into `secrets.fish` | `dot_config/fish/conf.d/encrypted_private_00-secrets.fish.age` |

## How it wires together at launch

Grouped by **where each artifact lives** — Bitwarden vault, the git repo, `$HOME` (only reached via
`chezmoi apply`), and launch time. The two `chezmoi apply` edges are the ones people forget.

```mermaid
flowchart TD
    subgraph vault["Bitwarden vault (source of truth for secrets)"]
        BW["'Memini MCP' item<br/>fields: mcp_url, mcp_bearer"]
    end

    subgraph repo["git repo · nixos-configs (tracked, publishable)"]
        MAN["scripts/secrets-sync.py<br/>FISHENV_MANIFEST rows"]
        MCPSRC["dotfiles/dot_config/claude/mcp.json<br/>server block — ${VAR} refs, no secrets"]
        AGE["dotfiles/.../encrypted_private_00-secrets.fish.age<br/>age ciphertext"]
    end

    subgraph home["$HOME · rendered only by 'chezmoi apply'"]
        FISH["~/.config/fish/conf.d/00-secrets.fish<br/>set -Ux MEMINI_MCP_URL / _BEARER"]
        MCPREND["~/.config/claude/mcp.json<br/>← what Claude actually reads"]
    end

    subgraph run["launch time (a new fish + claude session)"]
        ENV["fish env<br/>$MEMINI_MCP_URL / $MEMINI_MCP_BEARER"]
        CLAUDE["claude (fish wrapper)<br/>--mcp-config=~/.config/claude/mcp.json"]
        MCP["memini MCP server<br/>https://memini.example.internal/mcp"]
    end

    MAN -.->|"maps each VAR to a Bitwarden field"| BW
    BW -->|"mise run secrets:pull-env"| AGE
    AGE ==>|"chezmoi apply"| FISH
    MCPSRC ==>|"chezmoi apply"| MCPREND
    FISH -->|"sourced by config.fish"| ENV
    ENV -->|"claude expands ${VAR}"| CLAUDE
    MCPREND -->|"read at launch"| CLAUDE
    CLAUDE -->|"Authorization: Bearer + URL"| MCP

    classDef apply stroke-width:3px;
    class AGE,MCPSRC apply;
```

Plain-text version of the same flow:

```
 SECRET CHANNEL
   Bitwarden item ──(secrets-sync.py, FISHENV_MANIFEST)──▶ encrypted_private_00-secrets.fish.age  (git)
      "Memini MCP"                                                    │ chezmoi apply
      fields: mcp_url, mcp_bearer                                     ▼
                                              ~/.config/fish/conf.d/00-secrets.fish
                                              set -Ux MEMINI_MCP_URL '…'
                                              set -Ux MEMINI_MCP_BEARER '…'
                                                                      │ sourced by config.fish
                                                                      ▼  (universal, exported env)
 CONFIG CHANNEL                                                       │
   dotfiles/dot_config/claude/mcp.json  (git source, ${VAR} refs)     │
      │ chezmoi apply                                                 │
      ▼                                                               │
   ~/.config/claude/mcp.json  (rendered — what Claude reads)          │
      │                                                               │
      └──────────────┐                        ┌─────────────────────┘
                     ▼                         ▼
   claude (fish wrapper) ── --mcp-config=~/.config/claude/mcp.json ──▶ claude expands
                                                                        ${MEMINI_MCP_URL} etc.
```

**Both** git-tracked files reach `$HOME` only through `chezmoi apply` — the encrypted `secrets.fish.age`
*and* `mcp.json`. Editing either in the repo is inert until applied. That is the single most common
"why won't it load" (the source has the block, the rendered file doesn't).

Two load-bearing details:

- **The `claude` fish wrapper** (in [`functions/claude.fish`](../dotfiles/dot_config/fish/functions/claude.fish))
  launches `command claude --mcp-config=~/.config/claude/mcp.json`. Servers defined this way are
  **not** written to `~/.claude.json` and **do not** appear in `claude mcp list` — that subcommand
  only shows *persisted* (user/project/local) servers. They load into the session regardless; the
  proof is their `mcp__<server>__*` tools being available, not the list.
- **`claude` itself expands `${VAR}`** in the `--mcp-config` file from its environment at launch.
  That is why the secret lives in `secrets.fish` as a `set -Ux` (universal + exported) var and never
  as literal text in `mcp.json`. Keep the repo copy of `mcp.json` `${VAR}`-only — a pasted token
  there would be committed in plaintext.

### Five block shapes

Most servers need only a bearer (one `mcp_url` + one `mcp_bearer`). A few need extra headers —
the Trilium servers add `X-Trilium-Url` / `X-Trilium-Token`, which is just more `${VAR}`s in the
block backed by more manifest rows and more Bitwarden fields. Same pattern, more rows.

```jsonc
// simple bearer (kubesearch, protondb, memini)
"memini": {
  "type": "http",
  "url": "${MEMINI_MCP_URL}",
  "headers": { "Authorization": "Bearer ${MEMINI_MCP_BEARER}" }
}

// credential in a NON-bearer header (linkedin). The upstream server ships no auth of its
// own, so the check lives at the proxy — an Envoy Gateway SecurityPolicy with apiKeyAuth
// reading X-API-Key. The Bitwarden field is named mcp_api_key, not mcp_bearer, because it
// is not one. Nothing enforces the field naming; it is a convention, so keep it honest.
"linkedin": {
  "type": "http",
  "url": "${LINKEDIN_MCP_URL}",
  "headers": { "X-API-Key": "${LINKEDIN_MCP_API_KEY}" }
}

// bare host + literal path (djinn, zettel-jon-claude). Its Bitwarden item predates the MCP server and holds the site
// URL, not an mcp_url field — so the manifest row is kind "host" and the path is spelled out here.
"djinn": {
  "type": "http",
  "url": "https://${DJINN_MCP_HOST}/api/mcp",
  "headers": { "Authorization": "Bearer ${DJINN_MCP_BEARER}" }
}

// no header, but the URL itself is private — still a ${VAR} (konflate)
"konflate": { "type": "http", "url": "${KONFLATE_MCP_URL}" }

// nothing secret at all: public host, auth injected by Claude Code itself (claude-design)
"claude-design": { "type": "http", "url": "https://api.anthropic.com/v1/design/mcp" }
```

The discriminator for "does this need the secret channel" is **not** "does it need auth" — konflate
is unauthenticated yet still `${VAR}`-ed. It's **is any part of the connection string a secret**, token
*or* hostname. `claude-design` is the one server where neither is: `api.anthropic.com` is public, and
Claude Code supplies first-party auth for its own API host, so the block carries no headers. It is
therefore a **one-artifact** server — literal URL, no Bitwarden item, no manifest rows. Nothing
cross-checks the two channels (the manifest is only read by `secrets-sync.py`), so a block with no
rows is fine, as is the reverse — memini has rows and no block.

---

## Add a server

Worked example: **memini** (an agent-memory service). Do all four, then commit the three
tracked files together.

> **No-secret shortcut.** If neither the token nor the hostname is a secret (the `claude-design`
> shape above), skip steps 1–2 entirely: add the literal-URL block (step 3), `chezmoi apply`
> (step 4), commit `mcp.json` alone. One artifact, not three.

**1 — Bitwarden item.** Create one login item named `<Thing> MCP` (e.g. `Memini MCP`) with two
**custom fields**, matching the sibling convention exactly:

| Field | Type | Value |
|-------|------|-------|
| `mcp_url` | text | the full endpoint, e.g. `https://memini.example.internal/mcp` |
| `mcp_bearer` | hidden | the bearer token |

If the item already exists under a name that is itself a private hostname (or isn't unique), don't
rename or duplicate it: put its Bitwarden **UUID** in the manifest row instead of the name, as the
`ZETTEL_MCP_*` rows do.

`bw sync` after creating it (the CLI caches; a fresh item is invisible until you sync).

**2 — Manifest rows.** Add to `FISHENV_MANIFEST` in `scripts/secrets-sync.py`, grouped with the
other MCP vars (`(dest_var, bw_item, kind, field)`):

```python
("MEMINI_MCP_URL",    "Memini MCP", "field", "mcp_url"),
("MEMINI_MCP_BEARER", "Memini MCP", "field", "mcp_bearer"),
```

**3 — Server block.** Add the block to `dotfiles/dot_config/claude/mcp.json` (see the shape above).
`${VAR}` refs only — no secret. Note this file is a **chezmoi source**: editing it does *not* change
what Claude reads (`~/.config/claude/mcp.json`) until `chezmoi apply` renders it — see step 4.

**4 — Sync + apply.** Pull the new vars from Bitwarden into the encrypted `secrets.fish`, then render
**both** changed dotfiles (`mcp.json` *and* `secrets.fish`) into `$HOME`:

```fish
mise run secrets:pull-env   # resolves manifest → re-encrypts secrets.fish.age → commits + pushes it
mise run apply              # (or: chezmoi apply) renders mcp.json + secrets.fish into $HOME
```

Then start a **new** shell so `secrets.fish` re-sets the `set -Ux` vars, and a **new** `claude`
session so it reads the freshly rendered `~/.config/claude/mcp.json`.

**5 — Commit the two code files** (the `.age` was already committed by `secrets:pull-env`):

```fish
git add dotfiles/dot_config/claude/mcp.json scripts/secrets-sync.py
git commit -m "feat(mcp): add memini MCP server"
```

**6 — Verify** in a **new** `claude` session (see [Verify](#verify)).

> The three artifacts are independent commits' worth of change but **one logical unit** — land them
> together. A manifest row without an `mcp.json` block leaves an orphan env var; a block without a
> row means `${VAR}` expands to empty and the server 401s or fails to connect.

## Update a server (rotate a token / change the URL)

The secret lives in **Bitwarden**, so:

1. Edit the field (`mcp_bearer` or `mcp_url`) on the Bitwarden item.
2. `mise run secrets:pull-env` — re-resolves the manifest, re-encrypts `secrets.fish.age`, commits it.
3. `mise run apply` (or `chezmoi apply`) and start a **new** shell so `secrets.fish` re-sets the
   `set -Ux` var to the new value.

No `mcp.json` change is needed for a rotation — the block references `${VAR}`, not the value.
Only touch `mcp.json` if the **header shape** changes (new/renamed header), which also means new
manifest rows and Bitwarden fields.

## Remove a server

There's a **gotcha**: `secrets-sync.py`'s `merge_fishenv()` only rewrites/append *managed* vars and
**preserves any line it doesn't recognize verbatim**. So deleting the manifest rows does *not*
delete the `set -Ux` lines already in `secrets.fish` — they become orphans that linger. Full removal
is four steps:

1. Delete the server block from `dotfiles/dot_config/claude/mcp.json`.
2. Delete the rows from `FISHENV_MANIFEST` in `scripts/secrets-sync.py`.
3. Delete the `set -Ux <VAR> …` lines from the encrypted file and re-encrypt:
   ```fish
   czedit ~/.config/fish/conf.d/00-secrets.fish   # = chezmoi edit; decrypts → edit → re-encrypts
   ```
4. Purge the values already in the universal store (they persist until unset), and delete the
   Bitwarden item if it's truly retired:
   ```fish
   set -eU MEMINI_MCP_URL MEMINI_MCP_BEARER
   ```

Then commit `mcp.json`, `secrets-sync.py`, and the `.age`. Start a new shell to confirm the vars
are gone.

---

## Verify

```fish
# 1. env vars resolved (masked)
echo $MEMINI_MCP_URL
set -q MEMINI_MCP_BEARER; and echo "bearer: set ("(string length $MEMINI_MCP_BEARER)" chars)"

# 2. both channels know the server
./scripts/secrets-sync.py inventory | grep -i memini     # manifest rows present
grep -A4 '"memini"' dotfiles/dot_config/claude/mcp.json  # server block present

# 3. the endpoint actually answers with the token (200 on initialize; 401 without)
curl -s -o /dev/null -w '%{http_code}\n' -X POST "$MEMINI_MCP_URL" \
  -H "Authorization: Bearer $MEMINI_MCP_BEARER" \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"probe","version":"1"}}}'

# 4. real proof: start a NEW claude session and confirm its mcp__memini__* tools are available.
#    (`claude mcp list` will NOT show it — --mcp-config servers never appear there.)
```

## Gotchas

- **`claude mcp add` is the wrong tool here.** It writes to `~/.claude.json` with the **literal**
  token — untracked, and it won't survive a redeploy. Use the three-artifact pattern above so the
  server is version-controlled and the secret stays in Bitwarden/age. (If you ever `claude mcp add`
  one by reflex, `claude mcp remove <name> -s user` and redo it the tracked way.)
- **Edited `mcp.json` but the server won't load?** It's a chezmoi *source* — Claude reads the
  *rendered* `~/.config/claude/mcp.json`. Run `chezmoi apply ~/.config/claude/mcp.json` (or
  `mise run apply`); `chezmoi diff ~/.config/claude/mcp.json` shows if they've drifted.
- **Fresh item invisible?** `bw sync` — the CLI caches the vault; `secrets-sync.py` syncs on unlock,
  but a manual `bw get` before that misses new items.
- **Half-applied = silent failure.** All three artifacts must agree. `./scripts/secrets-sync.py
  inventory` lists every managed var across both channels — the manifest *is* the source of truth.
- **`--mcp-config` servers are invisible to `claude mcp list`.** Judge success by whether the
  `mcp__<server>__*` tools load, not by the list.
- **Internal-only endpoints.** Servers like memini bind to a LAN-only route on purpose (its admin UI
  embeds the API key). They resolve/connect only on the home network or VPN — expect connect
  failures off-LAN, that's the trust boundary, not a misconfig.

---

# Plugins

Claude Code plugins (skills, output styles, extra MCP servers, commands — e.g. `superpowers`,
`code-review`, your own `custom-claude-skills`) need **no new tracked file**: the declarative state
already lives in `~/.claude/settings.json`, which is chezmoi-managed as
[`dotfiles/dot_claude/settings.json.tmpl`](../dotfiles/dot_claude/settings.json.tmpl).

## Declarative vs. cache — track one, never the other

Claude Code splits plugin state in two. Only the small declarative half is portable; the rest is a
rebuildable cache full of absolute, machine-specific paths.

| Path | Kind | Track? |
|------|------|--------|
| `~/.claude/settings.json` → `enabledPlugins` | **declarative** — which plugins are on | ✅ already tracked (`dot_claude/settings.json.tmpl`) |
| `~/.claude/settings.json` → `extraKnownMarketplaces` | **declarative** — where non-official plugins come from | ✅ same file |
| `~/.claude/plugins/{cache,data,marketplaces}/` | git clones of the plugins | ❌ rebuilt on demand |
| `~/.claude/plugins/installed_plugins.json`, `known_marketplaces.json`, `plugin-catalog-cache.json` | install state with absolute paths | ❌ machine-local, regenerated |

You never `chezmoi add` the cache dirs — chezmoi only manages what you explicitly add, so leaving
them alone is the default. On a fresh box, `chezmoi apply` writes `settings.json`, and the next
`claude` launch re-installs each `enabledPlugins` entry from its marketplace, rebuilding the cache.

```mermaid
flowchart LR
    ENABLE["/plugin (enable/disable)<br/>writes ~/.claude/settings.json"] -->|"czadd (chezmoi add)"| SRC
    SRC["dotfiles/dot_claude/settings.json.tmpl<br/>(git source)<br/>enabledPlugins + extraKnownMarketplaces"] -->|"git push"| REMOTE["origin (public)"]
    REMOTE -->|"clone + chezmoi apply on another machine"| LIVE["~/.claude/settings.json"]
    LIVE -->|"next claude launch"| INSTALL["installs plugins<br/>from their marketplace<br/>(cache rebuilt)"]
```

## Add / enable a plugin so it's tracked

```fish
# 1. Enable it the normal way — this writes ~/.claude/settings.json:
#      /plugin        (browse + enable in a claude session), or
#      claude plugin install <name>@<marketplace>
# 2. Copy the change INTO the chezmoi source by hand (chezmoi does NOT auto-detect, and the
#    source is a template — see Gotchas — so NOT a blanket czadd):
chezmoi diff ~/.claude/settings.json    # shows what the live file has that the source lacks
$EDITOR (chezmoi source-path)/dot_claude/settings.json.tmpl
# 3. Commit + push:
git add dotfiles/dot_claude/settings.json.tmpl
git commit -m "feat(claude): enable <plugin> plugin"
```

Enabling a plugin from a **new marketplace** writes `extraKnownMarketplaces` into the same file, so
one `czadd` captures both the marketplace and the enablement. Removing a plugin is symmetric:
disable it (`/plugin`), `czadd`, commit.

## Gotchas

- **`settings.json` is a mixed file.** It also holds machine-local prefs (`model`, `theme`). A
  `czadd` snapshots the *whole* file, so it picks up whatever else drifted — and `chezmoi apply`
  elsewhere pushes those too. **Always `chezmoi diff ~/.claude/settings.json` before you apply**, or
  an apply can silently revert e.g. your `model` to whatever the source pins. To capture *only* a
  plugin change, hand-edit `dotfiles/dot_claude/settings.json.tmpl` instead of a blanket `czadd`.
- **The source is a `.tmpl`, for two hostnames.** The `atvik` and `custom-claude-skills`
  marketplaces are git URLs on private hosts, and private hostnames must not land in this public
  repo. So each `url` reads its host from sops: `atvik` from the render
  `/run/secrets/rendered/atvik-gitea-host` (`modules/forge-cli.nix`), `custom-claude-skills` from
  the secret `/run/secrets/git/main_gitea_host` (`modules/git-credentials.nix`); a box
  without the render gets an obviously dead `…-unrendered.invalid` host instead of a failed apply.
  Two consequences: `chezmoi re-add` SKIPS templates and `czadd` offers to de-template (answer
  **no**) — hand-edit the `.tmpl` and keep those two `url` lines as they are; and every template
  action must stay INSIDE a JSON string, because `scripts/gen_opencode.py` parses the source as
  plain JSON.
- **Auto-update is per marketplace.** Only the official marketplace updates by default; every
  other one needs `"autoUpdate": true` on its `extraKnownMarketplaces` entry. A plugin that pins
  a `version` still only updates when that version is bumped.
- **Directory-source marketplaces need the path to exist.** `extraKnownMarketplaces` records an
  **absolute** local path (a repo under `~/repos/…`). None is configured now —
  `custom-claude-skills` moved to its git remote so it auto-updates — but one would only resolve
  on a machine where that repo is checked out at the same path. Github-source (official) plugins have
  no such dependency.
- **Same source-vs-rendered rule as MCP.** Editing `dotfiles/dot_claude/settings.json.tmpl` does nothing
  until `chezmoi apply` writes `~/.claude/settings.json`; a running `claude` session reads it at
  launch, so restart to pick up changes.
