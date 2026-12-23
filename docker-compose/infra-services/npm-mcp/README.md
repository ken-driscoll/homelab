# Nginx Proxy Manager MCP server for Claude

Lets Claude expose a new service: request the certificate, add the proxy host, and change or remove it later.

```
Claude -> Cloudflare -> NPM (npm-mcp.kdrisc01.uk) -> npm-mcp:8000 -> NPM API
```

It runs [euisuh/nginx-proxy-manager-mcp](https://github.com/euisuh/nginx-proxy-manager-mcp) with writes on. Whoever holds
its token can change everything we expose, so:

- It signs in as its own NPM user, which can't change users, settings, streams, redirects or access lists.
- It has no published port. It checks `NPM_MCP_ACCESS_TOKEN` itself and won't start without it.
- Custom nginx config (`advanced_config`) stays off. Add it by hand in NPM when a host needs it.
- Claude's own connection runs through NPM. If a change breaks that, fix it at http://192.168.5.235:81.

## Setup

Do these in order.

1. **Create the NPM user** at http://192.168.5.235:81 > Users > Add User. Use a real email address, because Let's Encrypt
   registers with it, and one that isn't already an NPM login. Leave Administrator off, set a long random password, then
   set its permissions:

   | Permission | Setting |
   |---|---|
   | Item visibility | All items |
   | Proxy Hosts | Manage |
   | SSL Certificates | Manage |
   | Access Lists | View only |
   | Redirection Hosts | View only |
   | Streams | View only (listing expiring certificates fails without it) |
   | 404 Hosts | Hidden |

   Don't turn on two-factor sign-in for this user; the server can't answer it.
2. **Add the secrets** to `docker-compose/infra-services/.env` on the Proxmox host: `NPM_MCP_EMAIL`, `NPM_MCP_PASSWORD`
   (in single quotes) and `NPM_MCP_ACCESS_TOKEN` (`openssl rand -hex 32`).
3. **Start it** from the Proxmox host:

   ```bash
   update-homelab
   pct exec 110 -- bash -c 'cd /opt/compose && docker compose up -d npm-mcp'
   ```

4. **Restrict the hostname in Cloudflare before it exists in NPM.** Add `"npm-mcp.kdrisc01.uk"` to the host list in the
   WAF rule "MCP servers: Anthropic IPs only"
   ([details](../../media-services/mcp-gateway/README.md#setup), step 6).
5. **Add the NPM proxy host** `npm-mcp.kdrisc01.uk` -> `http://npm-mcp:8000`, with SSL and Force SSL. In its Advanced
   tab:

   ```
   proxy_buffering off;
   proxy_read_timeout 600s;
   ```

6. **Check the lock** from any LAN machine. This skips Cloudflare and goes straight to NPM. Expect 401:

   ```bash
   curl -s -o /dev/null -w '%{http_code}\n' --resolve npm-mcp.kdrisc01.uk:443:192.168.5.235 -X POST https://npm-mcp.kdrisc01.uk/mcp
   ```

7. **Add a custom connector** at https://claude.ai/customize/connectors: `https://npm-mcp.kdrisc01.uk/mcp`, sign-in
   method "API key" sent as "Authorization: Bearer", with `NPM_MCP_ACCESS_TOKEN`. In its tool permissions, keep approval
   on for every tool that changes something, and block the `delete_*` tools unless you want them.

## Adding a service

A new `*.kdrisc01.uk` name needs no DNS record, because the wildcard covers it. A new host is **public** unless it has an
access list or the app has its own login, so say which you want when you ask.

## Updating

The image is pinned to a commit we reviewed, and Watchtower skips it. `:latest` (0.6.0) can't request certificates from
NPM 2.13 or newer. Once 0.7.0 is released, read what changed and move the pin to that tag.

## If the token leaks

Replace `NPM_MCP_ACCESS_TOKEN` in `.env`, run `docker compose up -d npm-mcp`, and update the connector. Then check NPM's
Audit Log for changes you don't recognize.
