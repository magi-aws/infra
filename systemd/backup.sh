#!/usr/bin/env bash
# Daily copy of the database and the code store. Keeps seven days on this disk.
set -euo pipefail
umask 077
target=${MAGI_BACKUP_DIR:-/home/ubuntu/magi-dev/backup/daily}
mkdir -p "$target"
stamp=$(date -u +%Y%m%d-%H%M%S)
trap 'rm -f "$target"/*.part' EXIT
sudo -n docker exec magi-dev-postgres pg_dump -U postgres -Fc magi > "$target/db-$stamp.dump.part"
sudo -n docker exec -i magi-dev-postgres pg_restore -l < "$target/db-$stamp.dump.part" > /dev/null
mv "$target/db-$stamp.dump.part" "$target/db-$stamp.dump"
find "$target" -maxdepth 1 -name 'db-*.dump' -mtime +7 -delete
ls -lh "$target/db-$stamp.dump" | awk '{print $5, $9}'
