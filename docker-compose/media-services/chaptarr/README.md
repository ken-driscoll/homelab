# Chaptarr

[Chaptarr](https://github.com/Chaptarr/chaptarr) is a Readarr fork that manages ebooks and audiobooks in one
instance, using its own metadata service. It's running alongside `readarr` and `speakarr` as a trial; there is no
database migration, so it rebuilds the library by scanning the existing folders.

- UI: http://192.168.5.234:8790 (host port 8790 because rreading-glasses already has 8789)
- `scripts/` is mounted read-only at `/scripts` in the container
- Memory: the first library scan peaked around 2 GB on authors with huge catalogs (e.g. Charles Dickens), which
  OOM-killed it when LXC 100 had 4 GB. LXC 100 now has 8 GB (`pct set 100 -memory 8192 -swap 1024`).
- Image channel: `chaptarr/chaptarr:develop`, Chaptarr's pre-release builds. Watchtower installs new ones nightly.
  `latest` can be weeks behind. Moving back to an older version may also need `/opt/appdata/chaptarr` restored from
  before the update, because new builds can change the database.

## Current configuration

Everything below was configured on 2026-11-30 through each app's API, except qBittorrent, which was added on
2026-12-27.

| Area | Setting |
|---|---|
| Root folders | `Books` → `/media/Books` (ebook only, E-Book profile). `Audiobooks` → `/media/Audiobooks` (audiobook only, Audiobook profile). New and existing books are **not** monitored by default, so the scan adds authors without searching for anything. |
| Metadata profiles | All authors and both root folders use **None**. Chaptarr lists only books that have files (plus any you add by hand) instead of each author's entire catalog. Under the default profiles, Dickens alone had 8,232 entries. To get a new book, search for it and add it by hand. Added books are protected from pruning. `Audiobook Default` and `Ebook Default` are tightened to match Readarr's "Standard" profile (popularity ≥ 350, skip undated books, skip parts and sets, `eng, null`), in case you want catalog browsing for an author again. |
| Naming | Rename on. Author folder is `{Author Name}` for both formats. Ebook files are `{Book Title}/{Author Name} - {Book Title}{ (PartNumber)}`. Audiobook files are `{Book Title}/{Book Title}{ (PartNumber)}`. These match the formats Readarr and Speakarr already use. |
| SABnzbd | `192.168.5.234:8080` with its API key. Categories are `chaptarr-ebooks` → `complete/ChaptarrEbooks` and `chaptarr-audiobooks` → `complete/ChaptarrAudiobooks`. These are separate from Readarr's `books`/`audiobooks` so neither app imports the other's downloads. |
| qBittorrent | `192.168.5.234:8484`, with the same two category names as SABnzbd. Used for AudioBook Bay downloads. |
| Remote path mapping | For the qBittorrent client: host `192.168.5.234`, remote path `/data/`, local path `/downloads/torrents/`. Both are `/mnt/downloads/torrents` in LXC 100, but qBittorrent mounts it as `/data`. Without the mapping, Chaptarr can't import torrents and reports that `/data/complete` doesn't exist. SABnzbd doesn't need one because it uses the same `/downloads` path. Mappings belong to a specific download client, so if you delete and re-add qBittorrent, add the mapping again. |
| Usenet indexers | NZBgeek and NzbPlanet come from Prowlarr (app `Chaptarr`, Readarr type, full sync). |
| AudioBook Bay | Jackett's `audiobookbay` indexer is configured in `/opt/appdata/jackett/Jackett/Indexers/audiobookbay.json` (site `https://audiobookbay.lu/`). Chaptarr uses it directly as **AudioBook Bay (Jackett)** (Torznab, category 3030, priority 30 so usenet wins ties). RSS is off, so it's used for search only. |
| Email | Custom Script connection **Email ebooks to Kindle** → `/scripts/send-ebook.php`, on release import. Settings are the `EBOOK_*` variables in the host's `.env`, mirroring Readarr's "Email to Meg's Kindle". |

### Why AudioBook Bay is not routed through Prowlarr

- Prowlarr would also sync it to Readarr and Speakarr. Those have no torrent client, so they'd show health warnings and
  send extra searches to a rate-limited site.
- Routing it through Prowlarr also hits a magnet-link bug, where grabs fail with "The 'magnet' scheme is not supported"
  ([Prowlarr#2010](https://github.com/Prowlarr/Prowlarr/issues/2010)).

Once Readarr and Speakarr are retired, you can move it into Prowlarr as a Generic Torznab indexer. Turn on
**Redirect** when you do.

### AudioBook Bay quirks

- When a search matches exactly one book, AudioBook Bay jumps straight to that book's page, which Jackett can't parse.
  An exact title like "project hail mary" can return 0 results while "brandon sanderson" returns 18.
- The site changes domains. If searches start returning nothing, try another site link in Jackett: open its UI, or
  edit `audiobookbay.json` and restart `jackett`.
- If Cloudflare starts blocking Jackett, add FlareSolverr.

### Library scan notes

- **Crash during the first scan.** The out-of-memory kill interrupted the first scan's file-import step. As a result,
  13 authors processed in the final ~90 seconds had their records but no linked files, including *Hell Bent*. After
  the restart, Chaptarr didn't retry them because the authors already existed. A `RescanFolders` command on those
  authors' paths fixed it.
- **Forcing a refresh.** Chaptarr's `RefreshAuthor` command takes a single `authorId`, or nothing for all authors.
  Without `forceRefresh: true`, it skips authors it refreshed recently. Use
  `{"name":"RefreshAuthor","refreshMetadata":true,"forceRefresh":true}` after changing metadata profiles.
- **Unmatched folders.** As of 2026-11-30, these weren't linked:
  - Six authors were never added: Brit Bennett, Christopher Leonard, Erudition Hacks, John Langan, Michael E Shea and
    Robert W. Chambers.
  - Sanderson's *Arcanum Unbounded* "The ___ System" essays match *The Rithmatist*. Don't import them.
  - *Allomancer Jack* matches nothing.
  - *When Charlie McButton Lost Power* matches a Spanish *Gregor* box set.

  Fix these through **Wanted → Manual Import** with the correct book picked, or leave them unmanaged.
- **Duplicate Scalzi entries.** *Old Man's War* and *The Dispatcher* (John Scalzi) each get an empty duplicate
  record on every refresh. Their edition IDs map to two different catalog entries, which the log reports as
  "[UNMERGE] Skipping ambiguous edition". The duplicates are unmonitored and harmless.

## Still to do (needs credentials)

1. **Gmail app password.** Set `EBOOK_SMTP_PASSWORD` in `docker-compose/media-services/.env` on the host, then
   recreate the container:

   ```bash
   pct exec 100 -- bash -c 'cd /opt/compose && docker compose up -d --no-deps chaptarr'
   ```

   `driscoll.ken@gmail.com` must stay on Meg's Kindle *Approved Personal Document E-mail List*.
2. **Audiobookshelf.** Create an API key in Audiobookshelf (**Settings → API Keys**). Then add **Settings → Connect →
   + → AudioBookShelf**:
   - host `192.168.5.234`, port `13378` (or host `audiobookshelf`, port `80`)
   - map the `Audiobooks` root folder to your Audiobookshelf audiobook library

   Leave "write metadata.json / cover" off for now. Otherwise Chaptarr's metadata could override edits you've made in
   Audiobookshelf.
3. **Monitoring.** Imported books aren't monitored. Turn on monitoring for the authors and books you want Chaptarr to
   search for.

Until Readarr and Speakarr are retired, don't monitor the same book in both apps, or both will download it.

## Email script (`scripts/send-ebook.php`)

Chaptarr's built-in Email connection fires on every import, so each audiobook would also send an empty email. This
script emails only ebook files (`epub`, `kepub`, `pdf`, `mobi`, `azw`, `azw3`), one email per file, and stays silent
for audiobooks.

**Test** in Chaptarr only checks that the `EBOOK_*` settings are present; it doesn't send an email. Script output and
errors appear in Chaptarr's logs at debug level. Gmail limits messages to 25 MB, and base64 encoding adds about 33%,
so ebooks over roughly 18 MB will be rejected. Amazon's Send to Kindle accepts EPUB and PDF, and no longer accepts
MOBI or AZW.

## Retiring readarr + speakarr

Once Chaptarr has matched the library and grabbed a few books:

1. Remove `readarr`, `speakarr`, `rreading-glasses` and `rreading-glasses-db` from `compose.yml`, along with
   `RREADING_DB_PASSWORD`.
2. Remove the Readarr and Speakarr apps from Prowlarr.
3. Remove the SABnzbd `books`/`audiobooks` categories.
4. Optionally move Chaptarr to host port 8789.
5. Run `docker compose up -d --remove-orphans`.
