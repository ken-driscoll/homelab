# Chaptarr

[Chaptarr](https://github.com/Chaptarr/chaptarr) is a Readarr fork that manages ebooks and audiobooks in one
instance, using its own metadata service. It's running alongside `readarr` and `speakarr` as a trial; there is no
database migration, so it rebuilds the library by scanning the existing folders.

- UI: http://192.168.5.234:8790 (host port 8790 because rreading-glasses already has 8789)
- `scripts/` is mounted read-only at `/scripts` in the container

## First-time setup

### 1. Create appdata and secrets

On the Proxmox host:

```bash
pct exec 100 -- bash -c 'mkdir -p /opt/appdata/chaptarr /opt/appdata/jackett && chown 1000:1000 /opt/appdata/chaptarr /opt/appdata/jackett'
```

Fill in the `EBOOK_*` variables in `docker-compose/media-services/.env` on the host (see `.env.example`), then:

```bash
pct exec 100 -- bash -c 'cd /opt/compose && docker compose up -d chaptarr jackett'
```

### 2. Library

- **Settings → Media Management → Root Folders**: add the same ebook and audiobook folders that Readarr and Speakarr
  use (under `/media`). Chaptarr matches the files already there.
- **Settings → Profiles**: create separate quality profiles for ebooks and audiobooks.

### 3. Download clients

Containers share the compose network, so use service names as hosts.

- **SABnzbd**: host `sabnzbd`, port `8080`. Paths match (`/downloads` in both), so no mapping is needed.
- **qBittorrent**: host `qbittorrentvpn`, port `8484`. qBittorrent sees downloads at `/data` and Chaptarr sees them
  at `/downloads/torrents`, so add **Settings → Download Clients → Remote Path Mappings**: host `qbittorrentvpn`,
  remote `/data/`, local `/downloads/torrents/` (the same mapping Readarr uses).

Use the same categories Readarr and Speakarr use.

### 4. Prowlarr

In Prowlarr, go to **Settings → Apps → + → Readarr**. Chaptarr's API is Readarr-compatible.

- Prowlarr server: `http://prowlarr:9696`
- Readarr server: `http://chaptarr:8789`
- API key: Chaptarr **Settings → General**

### 5. AudioBook Bay (via Jackett)

Prowlarr has no AudioBook Bay indexer, but Jackett does.

1. In Jackett (http://192.168.5.234:9117), add the **AudioBook Bay** indexer. Its default site is `audiobookbay.lu`.
   Copy its **Torznab feed** URL and the API key.
2. In Prowlarr, go to **Indexers → + → Generic Torznab**:
   - URL: `http://jackett:9117/api/v2.0/indexers/audiobookbay/results/torznab/`
   - API key: Jackett's API key
   - Categories: `3030` (Audio/Audiobook)
   - Turn off RSS. AudioBook Bay is scrape-only and rate-limits.
3. Prowlarr syncs the indexer to Chaptarr.

AudioBook Bay sits behind Cloudflare and changes its domain. If searches start returning nothing:

- Try another site link in Jackett's indexer config.
- If Cloudflare is blocking Jackett, add FlareSolverr.

### 6. Audiobookshelf

Go to **Settings → Connect → + → AudioBookShelf**:

- Host: `audiobookshelf`
- Port: `80` (the container port, not 13378)
- API key: Audiobookshelf **Settings → API Keys**
- Map the audiobook root folder to the Audiobookshelf library.

Chaptarr then triggers a scan of just that item on each import.

### 7. Email ebooks (`scripts/send-ebook.php`)

Chaptarr's built-in Email connection fires on every import, so each audiobook would also send an empty email. This
script emails only ebook files (`epub`, `kepub`, `pdf`, `mobi`, `azw`, `azw3`), one email per file, and stays silent
for audiobooks.

Go to **Settings → Connect → + → Custom Script**:

- Path: `/scripts/send-ebook.php`
- Trigger: **On Release Import** only. Also tick **On Upgrade** if you want upgraded files re-sent.

**Test** checks that the `EBOOK_*` settings are present; it doesn't send an email. Script output and errors appear in
Chaptarr's logs at debug level.

Gotchas:

- **Send to Kindle**: `EBOOK_EMAIL_FROM` must be on Amazon's *Approved Personal Document E-mail List*. Amazon
  accepts EPUB and PDF, and no longer accepts MOBI or AZW.
- **Gmail SMTP**: needs an app password. Messages are limited to 25 MB, and base64 encoding adds about 33%, so
  ebooks over roughly 18 MB will be rejected. The failure shows in the logs.

## Retiring readarr + speakarr

Once Chaptarr has matched the library and grabbed a few books:

1. Remove `readarr`, `speakarr`, `rreading-glasses` and `rreading-glasses-db` from `compose.yml`, along with
   `RREADING_DB_PASSWORD`.
2. Remove the Readarr and Speakarr apps from Prowlarr.
3. Optionally move Chaptarr to host port 8789.
4. Run `docker compose up -d --remove-orphans`.
