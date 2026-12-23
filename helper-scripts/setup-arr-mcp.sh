#!/bin/bash
# Connects arr-mcp to the media stack. Run on the Proxmox host after claiming
# arr-mcp's admin page. Copies each app's API key into a file only arr-mcp's
# user can read, then lists the services in arr-mcp's config, all read-only.
# Keys are never printed.
#   --check   test every key and show the config, change nothing
set -euo pipefail

APPS=/core/app-configs/media-services
ENV_FILE=/core/scripts/homelab/docker-compose/media-services/.env
CONFIG=$APPS/arr-mcp/config.yaml
SECRETS=$APPS/arr-mcp/secrets
MEDIA=http://192.168.5.234
PLEX=http://192.168.5.243:32400
CHECK=${1:-}

[ -z "$CHECK" ] || [ "$CHECK" = "--check" ] || { echo "Usage: $0 [--check]"; exit 1; }
[ "$(grep -c '^services: {}$' "$CONFIG")" = 1 ] || {
  echo "❌ arr-mcp already has services (or isn't claimed yet). Nothing changed."; exit 1; }

arr_key() { sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$APPS/$1/config.xml"; }

declare -A KEY URL TEST
KEY[sonarr]=$(arr_key sonarr);     URL[sonarr]=$MEDIA:8989;   TEST[sonarr]=/api/v3/system/status
KEY[radarr]=$(arr_key radarr);     URL[radarr]=$MEDIA:7878;   TEST[radarr]=/api/v3/system/status
KEY[prowlarr]=$(arr_key prowlarr); URL[prowlarr]=$MEDIA:9696; TEST[prowlarr]=/api/v1/system/status
KEY[bazarr]=$(awk '/^auth:/{p=1;next} /^[^ ]/{p=0} p&&/apikey:/{print $2}' "$APPS/bazarr/config/config.yaml" | tr -d "'\"")
URL[bazarr]=$MEDIA:6767;           TEST[bazarr]=/api/system/status
KEY[seerr]=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["main"]["apiKey"])' "$APPS/overseerr/settings.json")
URL[seerr]=$MEDIA:5055;            TEST[seerr]=/api/v1/settings/main
KEY[sabnzbd]=$(sed -n 's/^api_key *= *//p' "$APPS/sabnzbd/sabnzbd.ini" | head -1)
URL[sabnzbd]=$MEDIA:8080;          TEST[sabnzbd]="/api?mode=queue&output=json"
KEY[plex]=$(sed -n 's/^PLEX_MCP_PLEX_TOKEN=//p' "$ENV_FILE" | tr -d '\r')
URL[plex]=$PLEX;                   TEST[plex]=/library/sections
ORDER="sonarr radarr prowlarr bazarr seerr sabnzbd plex"

# The key goes to curl on stdin so it never shows up in the process list.
accepted() {
  local s=$1 out
  case $s in
    sabnzbd) out=$(printf 'url = "%s%s&apikey=%s"\n' "${URL[$s]}" "${TEST[$s]}" "${KEY[$s]}" | curl -s -m 10 -K -) || return 1
             [[ $out == *'"queue"'* ]] ;;
    plex)    out=$(curl -s -o /dev/null -m 10 -w '%{http_code}' -H @- "${URL[$s]}${TEST[$s]}" <<<"X-Plex-Token: ${KEY[$s]}") || return 1
             [ "$out" = 200 ] ;;
    *)       out=$(curl -s -o /dev/null -m 10 -w '%{http_code}' -H @- "${URL[$s]}${TEST[$s]}" <<<"X-Api-Key: ${KEY[$s]}") || return 1
             [ "$out" = 200 ] ;;
  esac
}

failed=0
for s in $ORDER; do
  if [ -n "${KEY[$s]}" ] && accepted "$s"; then echo "✅ $s accepts its key"
  else echo "❌ $s: key missing or refused"; failed=1; fi
done
[ $failed = 0 ] || { echo "Nothing changed."; exit 1; }

block="services:"
for s in $ORDER; do
  block+=$'\n'"  $s:"$'\n'"    url: ${URL[$s]}"$'\n'"    api_key_file: /config/secrets/$s"
done

if [ "$CHECK" = "--check" ]; then
  echo; echo "$block"; echo; echo "Check only: nothing changed."; exit 0
fi

backup=$CONFIG.before-services
cp -p "$CONFIG" "$backup"
install -d -m 700 -o 1000 -g 1000 "$SECRETS"
for s in $ORDER; do
  install -m 600 -o 1000 -g 1000 /dev/null "$SECRETS/$s"
  printf '%s' "${KEY[$s]}" > "$SECRETS/$s"
done
# Write in place, so the file keeps its owner and permissions.
{ grep -v '^services: {}$' "$backup"; echo "$block"; } > "$CONFIG"

since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
pct exec 100 -- docker restart arr-mcp >/dev/null </dev/null
for _ in $(seq 30); do curl -s -o /dev/null -m 2 "$MEDIA:6060/healthz" && break; sleep 1; done
sleep 2
logs=$(pct exec 100 -- docker logs --since "$since" arr-mcp 2>&1 </dev/null)
if grep -qi 'repair mode\|could not be read' <<<"$logs" || ! grep -q 'arr-mcp listening' <<<"$logs"; then
  cat "$backup" > "$CONFIG"
  pct exec 100 -- docker restart arr-mcp >/dev/null </dev/null
  echo "❌ arr-mcp rejected the config, so the old one was put back. See: docker logs arr-mcp"; exit 1
fi
rm "$backup"
echo "✅ arr-mcp is connected to 7 services, all read-only. See $MEDIA:6060"
