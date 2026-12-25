# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repo Layout

```
docker-compose/
  infra-services/compose.yml      # LXC 110 (192.168.5.235) — nginx-proxy-manager, cloudflare-ddns, prometheus, grafana, overtalking-booking, etc.
  infra-services/.env.example     # Documents CLOUDFLARE_API_KEY and the npm-mcp secrets; actual .env is gitignored
  media-services/compose.yml      # LXC 100 (192.168.5.234) — sonarr, radarr, sabnzbd, plex tooling, etc.
  prometheus.yml                  # Prometheus scrape config (node_exporter, smartctl, cAdvisor)
  raspberrypi/compose.yml         # Optional Raspberry Pi stack (Portainer + Uptime Kuma)
helper-scripts/                   # Proxmox host-level scripts (fan control, ERC, setup, backups)
lxc-scripts/                      # LXC provisioning scripts (run on Proxmox host via pct)
app-configs/recyclarr/            # Recyclarr quality profile config for Radarr + Sonarr
```

## Critical: How Changes Get Deployed

`/opt/compose` inside each LXC is a **bind mount** from the Proxmox host:

| LXC | Host path |
|---|---|
| infra-services (110) | `/core/scripts/homelab/docker-compose/infra-services` |
| media-services (100) | `/core/scripts/homelab/docker-compose/media-services` |

`/core/scripts/homelab` on the Proxmox host is this git repo. So:

- **Git operations** (pull, status, log) must run on the **Proxmox host** (`192.168.4.41`), not inside the LXC
- **Docker commands** must run inside the LXC — use `pct exec <id> -- <command>`
- SSH to LXCs is disabled (password auth off); always go through the Proxmox host
- Changes committed and pushed here take effect after running `update-homelab.sh` on the host

## Common Commands

```bash
# SSH to Proxmox host
ssh root@192.168.4.41

# Pull latest changes on the host (updates both LXCs' bind mounts immediately)
/core/scripts/homelab/helper-scripts/update-homelab.sh
# or: cd /core/scripts/homelab && git pull

# Apply compose changes in an LXC
pct exec 110 -- bash -c 'cd /opt/compose && docker compose up -d'
pct exec 100 -- bash -c 'cd /opt/compose && docker compose up -d'

# Pull a specific updated image and restart
pct exec 110 -- bash -c 'cd /opt/compose && docker compose pull <service> && docker compose up -d <service>'

# Push a file to an LXC
pct push 110 /path/on/host /path/in/lxc

# View logs for a container
pct exec 110 -- docker logs <container> --tail 50
```

## App Data

Persistent config lives on the Proxmox host and is bind-mounted into each LXC:

| LXC | Host path | Container path |
|---|---|---|
| infra-services | `/core/app-configs/infra-services` | `/opt/appdata` |
| media-services | `/core/app-configs/media-services` | `/opt/appdata` |

`.env` files for individual services (e.g., `overtalking-booking`) live at `/opt/appdata/<service>/.env` inside the LXC — not in this repo.

The infra-services Cloudflare API key lives at `docker-compose/infra-services/.env` on the host (gitignored — see `.env.example` for the key name).

## Helper Scripts

Run on the **Proxmox host**, not inside LXCs. `update-homelab` is installed as a system command at `/usr/local/bin/update-homelab`.

| Script | When to use |
|---|---|
| `update-homelab.sh` | After pushing changes — also available as `update-homelab` system command |
| `backup_pve_config.sh` | Runs nightly via cron at 3am (`/usr/local/sbin/backup_pve_config.sh`) |
| `backup-app-configs.sh` | Runs nightly via cron at 4:20am — copies `core/app-configs` to `tank/backups/app-configs`. Installed at `/usr/local/sbin`; reinstall after editing |
| `homelab-metrics.sh` | Runs every 5 minutes via cron — pool health and backup age for the Grafana alerts. Installed at `/usr/local/sbin`; reinstall after editing |
| `install-fan-and-erc-services.sh` | One-time after fresh Proxmox install — installs fan control + ERC systemd services |
| `fan-script/fan_control.py` | **Active fan control** — installed at `/usr/local/bin/fan_control.py`, running as `fan_control.service` (Python PID). The stepped/noctua shell scripts in the same directory are alternatives, not currently in use. |
| `erc-script/set-erc.sh` | Installed as `set-erc.service` — oneshot at boot, sets 7s TLER on all spinning disks |
| `map-media-uid-gid.sh <CTID>` | Run when adding a new unprivileged LXC that needs UID 1000 bind mount access |
| `setup_samba.sh` | One-time infra-services Samba/Time Machine setup |
| `setup-datasets-directories.sh` | One-time ZFS dataset + appdata directory scaffolding |
| `setup-arr-mcp.sh` | One-time — connects arr-mcp to the media stack after its admin page is claimed (`--check` for a dry run) |
| `update-downloads.sh` | Already run — one-time migration script, kept for reference |

Useful installed utilities: `tail-fanlog` (streams `/var/log/fan_control.log`).

**Sanoid** manages ZFS snapshots, running every hour via cron. Config at `/etc/sanoid/sanoid.conf` — snapshots `core/app-configs` and `tank/media`. `core/app-configs` must keep `recursive = yes`: the app data lives in its child datasets, and without it they get no snapshots at all. vzdump skips them too, because they're bind mounts, so `backup-app-configs.sh` is their only copy off the `core` mirror. `tank/personal` is also snapshotted, with longer retention.

**Grafana alerts** are defined in `docker-compose/infra-services/grafana/alerting/homelab-alerts.yml` and loaded when Grafana starts. Don't edit them in the UI.

## LXC Setup Scripts (`lxc-scripts/`)

Interactive scripts run on the Proxmox host to provision new LXC containers:

- `setup_media_services_lxc.sh` — prompts for CTID, creates media user, binds all datasets, deploys compose stack
- `setup_plex_lxc.sh` — prompts for CTID, uses Proxmox community script, enables GPU passthrough for Intel Quick Sync

## DNS & External Domains

One `cloudflare-ddns` container ([favonia/cloudflare-ddns](https://github.com/favonia/cloudflare-ddns)) in infra-services keeps these records on the current home IP. The names are in its `DOMAINS` setting:

| Record | Proxied | Purpose |
|---|---|---|
| `kdrisc01.uk` (@) | Yes | Root domain |
| `*.kdrisc01.uk` | Yes | All subdomains |
| `home.kdrisc01.uk` | **No** | CNAME target for external domains |

`home.kdrisc01.uk` is the unproxied record to use as a CNAME target when pointing external domains (e.g. Namecheap) at the homelab. Proxied records can't be used as CNAME targets from outside Cloudflare because Cloudflare can't issue TLS certs for domains it doesn't manage.

`PROXIED` only applies to records the container creates. To change the proxy setting of an existing record, use the Cloudflare dashboard.

### Manual records (not managed by DDNS)

| Record | Type | Target | Proxied | Purpose |
|---|---|---|---|---|
| `ha.kdrisc01.uk` | CNAME | `gaqhvzpilvmya1bszlnieiwguvscsoxi.ui.nabu.casa` | **No** | Home Assistant remote access via Nabu Casa custom domain |
| `_acme-challenge.ha.kdrisc01.uk` | CNAME | `_acme-challenge.gaqhvzpilvmya1bszlnieiwguvscsoxi.ui.nabu.casa` | **No** | Lets HA issue/renew its own cert for `ha.kdrisc01.uk` |

These override the proxied wildcard. They must stay **DNS-only**: Nabu Casa passes TLS straight through to HA, so a Cloudflare proxy would break both the connection and cert renewal. HA traffic does not go through NPM. The target hostname comes from HA → Settings → Home Assistant Cloud (also listed in system health as the cloud certificate's alternative name).

### External domains

| Domain | Registrar | Points to | Notes |
|---|---|---|---|
| `overtalkingpod.party`, `www.overtalkingpod.party` | Namecheap | Cloudflare redirect rule (`libsyn`) → 301 to `https://overtalkingpod.libsyn.com/` | HTTP and HTTPS. The proxied A records point at `192.0.2.1`, a placeholder: Cloudflare answers the redirect, so there is no origin server |
| `booking.overtalkingpod.party` | Namecheap | CNAME (DNS-only) → `home.kdrisc01.uk` → NPM → `overtalking-booking:3001` | Must stay DNS-only (unproxied) or NPM's Let's Encrypt renewal breaks. Google OAuth credentials must include this domain |

`overtalkingpod.party` is registered at Namecheap, but its nameservers point to Cloudflare. Manage its DNS records and redirect in the Cloudflare dashboard, not at Namecheap.

It was migrated because Namecheap's URL Forwarding serves HTTP only — port 443 on their forwarder is closed — and browsers now upgrade typed bare domains to HTTPS by default, so the redirect stopped resolving for visitors. Cloudflare terminates TLS at the edge and issues the cert automatically.

Moving the nameservers also disabled Namecheap Email Forwarding (the `eforward*.registrar-servers.com` MX records), which only works on Namecheap BasicDNS. Those MX records and the SPF TXT record were removed; Cloudflare Email Routing replaces them if mail on this domain is ever needed.

### Adding a new external domain

1. Add a CNAME wherever the domain's DNS is hosted (Cloudflare or the registrar) pointing the subdomain to `home.kdrisc01.uk`
2. Add a proxy host in NPM ([http://192.168.5.235:81](http://192.168.5.235:81)) with Let's Encrypt SSL
3. If the service uses Google OAuth, add the new domain to the authorized origins/redirect URIs in [Google Cloud Console](https://console.cloud.google.com) → APIs & Services → Credentials

## Recyclarr

`app-configs/recyclarr/recyclarr.yml` manages custom format and quality profile sync for Radarr (port 30025) and Sonarr (port 30027) on the Proxmox host. Run Recyclarr manually or via cron — it's not containerized in this repo.
