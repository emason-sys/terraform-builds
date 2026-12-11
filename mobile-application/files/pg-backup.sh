#!/usr/bin/env bash
# Daily logical backup of PostgreSQL to OCI Object Storage (systemd timer).
#
# - globals (roles, incl. SCRAM password hashes) + one custom-format dump per database
# - SHA256SUMS for integrity, uploaded under <hostname>/<UTC timestamp>/
# - uploads with the instance principal: this VM may only create/list objects,
#   it cannot read, overwrite or delete them; the bucket lifecycle policy expires them
set -euo pipefail

# shellcheck disable=SC1091
. /etc/mobileapp/db.env
: "${BACKUP_BUCKET:?}" "${OS_NAMESPACE:?}" "${OCI_REGION:?}"

OCI=/usr/local/bin/oci
TS="$(date -u +%Y%m%dT%H%M%SZ)"
BASE=/var/lib/postgresql/backup-staging
STAGE="$BASE/$TS"
PREFIX="$(hostname -s)/$TS"

log() { echo "[pg-backup] $*"; }
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT

install -d -m 700 -o postgres -g postgres "$BASE" "$STAGE"

log "dumping globals"
sudo -u postgres bash -c "set -o pipefail; pg_dumpall --globals-only | gzip -9 > '$STAGE/globals.sql.gz'"

mapfile -t dbs < <(sudo -u postgres psql -XAtc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1")
for db in "${dbs[@]}"; do
  log "dumping $db"
  sudo -u postgres pg_dump --format=custom --compress=6 --file="$STAGE/$db.dump" "$db"
done

(cd "$STAGE" && sha256sum -- * >SHA256SUMS)

for f in "$STAGE"/*; do
  name="$PREFIX/$(basename "$f")"
  log "uploading $name"
  "$OCI" os object put --auth instance_principal --region "$OCI_REGION" \
    --namespace-name "$OS_NAMESPACE" --bucket-name "$BACKUP_BUCKET" \
    --name "$name" --file "$f" --no-overwrite >/dev/null
done

date -u +%FT%TZ >/var/lib/mobileapp-last-backup-ok
log "backup $PREFIX complete (${#dbs[@]} database(s))"
