# MCP servers for Claude

Lets Claude manage Plex and the download stack, at home and away.

```
Claude -> Cloudflare -> NPM -+-> mcp-gateway:6061 -> plex-mcp   playlists, collections, watch history
                             +-> mcp-gateway:6062 -> arr-mcp    Sonarr, Radarr, Seerr, SABnzbd, ...
```

| Container | Reached on | Login |
|---|---|---|
| `mcp-gateway` | 6061, 6062 | Only passes `/mcp`. On 6061 it also checks `PLEX_MCP_ACCESS_TOKEN`. |
| `plex-mcp` | gateway only | **None of its own.** Never publish its port or add it to another network. |
| `arr-mcp` | 6060 (admin page, LAN only) | Admin password for the page, its own tokens for `/mcp` |

Both servers update nightly through Watchtower: `arr-mcp` from `:latest` (releases), `plex-mcp` from `:edge` (every
change to the fork's main branch, because it publishes no `:latest`). If an update breaks `plex-mcp`, pin a
`sha-xxxxxxx` tag from its [package page](https://github.com/tdabasinskas/plex-mcp-server/pkgs/container/plex-mcp-server).

## Setup

Do these in order.

1. **Turn off media deletion in Plex:** Settings > Library > **Allow media deletion** (under Show Advanced).
   `plex-mcp` has a `media_delete` tool and no setting to disable it.
2. **Add the secrets** to `docker-compose/media-services/.env` on the Proxmox host. `PLEX_MCP_PLEX_TOKEN` is your
   [X-Plex-Token](https://support.plex.tv/articles/204059436-finding-an-authentication-token-x-plex-token/).
   Generate `PLEX_MCP_ACCESS_TOKEN` with `openssl rand -hex 32`. The gateway won't start without it.
3. **Start the containers** from the Proxmox host:

   ```bash
   update-homelab
   install -d -o 1000 -g 1000 /core/app-configs/media-services/arr-mcp
   pct exec 100 -- bash -c 'cd /opt/compose && docker compose up -d arr-mcp plex-mcp mcp-gateway'
   ```

4. **Claim arr-mcp right away** at http://192.168.5.234:6060. Until you do, whoever opens the page first owns it.
   Then run `helper-scripts/setup-arr-mcp.sh` on the Proxmox host (`--check` tests the keys without changing anything).
   It connects Sonarr, Radarr, Prowlarr, Bazarr, Seerr, SABnzbd and Plex, all read-only, keeping their keys in
   `/core/app-configs/media-services/arr-mcp/secrets/`. If an app's key changes, update its file there and restart arr-mcp.
   Leave writes off for now. On the Access page, create a token for Claude with the `read` tier. Tokens expire after
   90 days by default.
5. **Check the locks** from any LAN machine. Expect 403, 403, 401:

   ```bash
   curl -s -o /dev/null -w '%{http_code}\n' -X POST http://192.168.5.234:6061/mcp
   curl -s -o /dev/null -w '%{http_code}\n' http://192.168.5.234:6062/
   curl -s -o /dev/null -w '%{http_code}\n' -X POST http://192.168.5.234:6062/mcp
   ```

6. **Restrict both hostnames in Cloudflare before they exist in NPM.** Add a WAF custom rule with action Block:

   ```
   (http.host in {"plex-mcp.kdrisc01.uk" "arr-mcp.kdrisc01.uk"} and not ip.src in {160.79.104.0/21 153.61.208.0/20} and not starts_with(http.request.uri.path, "/.well-known/acme-challenge/"))
   ```

   The last part lets Let's Encrypt issue and renew the certificates. NPM answers that path itself.

   Those are [Anthropic's outbound ranges](https://platform.claude.com/docs/en/api/ip-addresses), shared by all its
   customers, so this is an extra layer and the tokens are the real lock. It also doesn't cover someone connecting
   straight to the home IP instead of through Cloudflare.
7. **Add two NPM proxy hosts** with SSL. Never point one at port 6060.
   - `plex-mcp.kdrisc01.uk` -> `http://192.168.5.234:6061`
   - `arr-mcp.kdrisc01.uk` -> `http://192.168.5.234:6062`

   In each host's Advanced tab, so slow calls and streamed replies work:

   ```
   proxy_buffering off;
   proxy_read_timeout 600s;
   ```

8. **Add two custom connectors** at https://claude.ai/customize/connectors, with sign-in method "API key" sent as
   "Authorization: Bearer":
   - `https://plex-mcp.kdrisc01.uk/mcp` with `PLEX_MCP_ACCESS_TOKEN`
   - `https://arr-mcp.kdrisc01.uk/mcp` with the arr-mcp token

   In the Plex connector's tool permissions, block `media_delete` and keep approval on for the other write tools.
   Check these again now and then, since updates can add tools.
9. **Test that Plex refuses deletes** using a throwaway file before relying on step 1.

## If a token leaks

- `PLEX_MCP_ACCESS_TOKEN`: replace it in `.env`, run `docker compose up -d mcp-gateway`, update the connector.
- arr-mcp: revoke the token on its Access page and create a new one.
