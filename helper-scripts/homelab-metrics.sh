#!/bin/bash
# Write pool health, pool space and backup age for node_exporter to pick up.
# Grafana alerts on these (docker-compose/infra-services/grafana/alerting).
# Installed at /usr/local/sbin, run every 5 minutes by root's crontab.
set -uo pipefail
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

DUMP_DIR="/tank/backups/vzdump/dump"
OUT="/var/lib/node_exporter/homelab.prom"
TMP="$OUT.$$"
mkdir -p "$(dirname "$OUT")"
trap 'rm -f "$TMP"' EXIT

{
  echo "# HELP homelab_zpool_healthy 1 if zpool status reports no problems, including data errors."
  echo "# TYPE homelab_zpool_healthy gauge"
  for pool in $(zpool list -H -o name); do
    if zpool status -x "$pool" | grep -q "is healthy"; then ok=1; else ok=0; fi
    echo "homelab_zpool_healthy{zpool=\"$pool\"} $ok"
  done

  echo "# HELP homelab_zpool_used_percent Pool space in use."
  echo "# TYPE homelab_zpool_used_percent gauge"
  zpool list -H -p -o name,capacity | awk '{printf "homelab_zpool_used_percent{zpool=\"%s\"} %s\n", $1, $2}'

  # Every guest that exists gets a line, so one that was never backed up shows 0
  echo "# HELP homelab_vzdump_last_success_timestamp_seconds Newest finished backup of each guest."
  echo "# TYPE homelab_vzdump_last_success_timestamp_seconds gauge"
  for conf in /etc/pve/lxc/*.conf /etc/pve/qemu-server/*.conf; do
    [ -e "$conf" ] || continue
    id=$(basename "$conf" .conf)
    ts=$(find "$DUMP_DIR" -maxdepth 1 -name "vzdump-*-$id-*.zst" -printf '%T@\n' 2>/dev/null | sort -n | tail -1)
    ts=${ts%.*}
    echo "homelab_vzdump_last_success_timestamp_seconds{guest=\"$id\"} ${ts:-0}"
  done
} > "$TMP"

chmod 644 "$TMP"
mv "$TMP" "$OUT"
