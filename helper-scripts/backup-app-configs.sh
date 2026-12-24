#!/bin/bash
# Copy the app data in core/app-configs to tank every night, so losing the core
# mirror doesn't lose it. vzdump skips this data because it's bind-mounted.
# Sends only Sanoid's newest daily snapshot of each dataset, so the copy gains
# one snapshot a night. Sanoid prunes them (see sanoid.conf on the host).
# Installed at /usr/local/sbin, run by root's crontab. Errors are emailed by cron.
set -uo pipefail
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

SRC="core/app-configs"
DST="tank/backups/app-configs"
STAMP_DIR="/var/lib/node_exporter"

if ! syncoid --quiet --recursive --no-sync-snap --no-stream --no-rollback \
     --include-snaps='^autosnap_.*_daily$' --recvoptions="u" "$SRC" "$DST"; then
  echo "backup-app-configs: copying $SRC to $DST failed" >&2
  exit 1
fi

# Every source dataset must have its newest daily snapshot on the copy
rc=0
for ds in $(zfs list -H -o name -r "$SRC"); do
  last=$(zfs list -H -t snapshot -o name -s creation -d 1 "$ds" | grep '@autosnap_.*_daily$' | tail -1)
  if ! zfs list -H "$DST${ds#"$SRC"}@${last#*@}" >/dev/null 2>&1; then
    echo "backup-app-configs: $ds is missing ${last#*@} on the copy" >&2
    rc=1
  fi
done
[ "$rc" -eq 0 ] || exit 1

mkdir -p "$STAMP_DIR"
cat > "$STAMP_DIR/app_configs_backup.prom.$$" <<EOF
# HELP homelab_app_configs_backup_success_timestamp_seconds Last complete copy of core/app-configs to tank.
# TYPE homelab_app_configs_backup_success_timestamp_seconds gauge
homelab_app_configs_backup_success_timestamp_seconds $(date +%s)
EOF
chmod 644 "$STAMP_DIR/app_configs_backup.prom.$$"
mv "$STAMP_DIR/app_configs_backup.prom.$$" "$STAMP_DIR/app_configs_backup.prom"
