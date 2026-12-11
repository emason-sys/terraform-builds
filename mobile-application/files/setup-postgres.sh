#!/usr/bin/env bash
# First-boot PostgreSQL setup on the DB VM (run once by cloud-init).
#
# 1. Waits for the CMK-encrypted data block volume, formats it ONLY if blank,
#    and mounts it (by label) on /var/lib/postgresql.
# 2. Installs PostgreSQL from Ubuntu, creates the cluster with data checksums
#    (or adopts an existing cluster found on the volume after a VM rebuild).
# 3. TLS with a host-generated certificate, scram-sha-256, listens on the
#    private IP only, pg_hba allows only the app subnet over TLS.
# 4. Creates the application role and database. The password is generated
#    here and stored in /root/db-app-credentials (root only). It never passes
#    through Terraform.
set -euo pipefail

# shellcheck disable=SC1091
. /etc/mobileapp/db.env
: "${PG_VERSION:?}" "${DB_NAME:?}" "${DB_APP_USER:?}" "${APP_SUBNET:?}" "${DB_PRIVATE_IP:?}" "${DB_FQDN:?}"

log() { echo "[setup-postgres] $*"; }
export DEBIAN_FRONTEND=noninteractive

########## 1. Data volume ##########
MNT=/var/lib/postgresql
root_disk="/dev/$(lsblk -no PKNAME "$(findmnt -no SOURCE /)" | head -n1)"
dev=""
for _ in $(seq 1 120); do
  udevadm settle || true
  if [ -e /dev/disk/by-label/pgdata ]; then
    dev=/dev/disk/by-label/pgdata
    break
  fi
  for d in $(lsblk -dpno NAME,TYPE | awk '$2 == "disk" {print $1}'); do
    [ "$d" = "$root_disk" ] && continue
    # A blank disk has no partitions and no filesystem signature.
    if [ "$(lsblk -no NAME "$d" | wc -l)" -eq 1 ] && ! blkid -p "$d" >/dev/null 2>&1; then
      dev="$d"
      break 2
    fi
  done
  log "waiting for the data volume to be attached..."
  sleep 10
done
[ -n "$dev" ] || { log "ERROR: data volume not found after 20 minutes"; exit 1; }

if [ "$dev" != /dev/disk/by-label/pgdata ]; then
  log "formatting blank volume $dev as ext4 (label pgdata)"
  mkfs.ext4 -q -L pgdata -m 1 "$dev"
  udevadm settle || true
else
  log "found existing pgdata volume, keeping its data"
fi

mkdir -p "$MNT"
if ! grep -q '^LABEL=pgdata ' /etc/fstab; then
  echo "LABEL=pgdata $MNT ext4 defaults,noatime,nofail,x-systemd.device-timeout=120s 0 2" >>/etc/fstab
fi
systemctl daemon-reload
mountpoint -q "$MNT" || mount "$MNT"

########## 2. PostgreSQL packages and cluster ##########
apt-get install -y postgresql-common
# Don't let the package create a cluster: we create (or adopt) it ourselves.
sed -i -E 's/^#?\s*create_main_cluster\s*=.*/create_main_cluster = false/' /etc/postgresql-common/createcluster.conf
apt-get install -y "postgresql-$PG_VERSION"

chown postgres:postgres "$MNT"
chmod 755 "$MNT"

# PostgreSQL must never start without the data volume mounted.
mkdir -p /etc/systemd/system/postgresql@.service.d
cat >/etc/systemd/system/postgresql@.service.d/10-require-data-volume.conf <<UNIT
[Unit]
RequiresMountsFor=$MNT
UNIT
systemctl daemon-reload

DATA="$MNT/$PG_VERSION/main"
if [ -f "$DATA/PG_VERSION" ]; then
  log "adopting existing cluster in $DATA"
  chown -R postgres:postgres "$MNT/$PG_VERSION"
  pg_createcluster "$PG_VERSION" main --start-conf=auto
else
  log "creating new cluster in $DATA"
  pg_createcluster "$PG_VERSION" main --start-conf=auto --locale=C.UTF-8 --encoding=UTF8 -- \
    --data-checksums --auth-local=peer --auth-host=scram-sha-256
fi

CONF="/etc/postgresql/$PG_VERSION/main"

########## 3. TLS, auth, tuning ##########
SSL_DIR="$CONF/tls"
install -d -m 750 -o postgres -g postgres "$SSL_DIR"
if [ ! -f "$SSL_DIR/server.crt" ]; then
  openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 3650 \
    -subj "/CN=$DB_FQDN" \
    -addext "subjectAltName=DNS:$DB_FQDN,IP:$DB_PRIVATE_IP" \
    -keyout "$SSL_DIR/server.key" -out "$SSL_DIR/server.crt" 2>/dev/null
  chown postgres:postgres "$SSL_DIR/server.key" "$SSL_DIR/server.crt"
  chmod 600 "$SSL_DIR/server.key"
  chmod 644 "$SSL_DIR/server.crt"
fi
install -m 644 "$SSL_DIR/server.crt" /etc/mobileapp/db-server-ca.crt

mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
cat >"$CONF/conf.d/90-mobileapp.conf" <<PGCONF
# Managed by setup-postgres.sh (first boot)
listen_addresses = 'localhost,$DB_PRIVATE_IP'
port = 5432
max_connections = 100

ssl = on
ssl_cert_file = '$SSL_DIR/server.crt'
ssl_key_file = '$SSL_DIR/server.key'
ssl_min_protocol_version = 'TLSv1.2'
password_encryption = 'scram-sha-256'

shared_buffers = $((mem_mb / 4))MB
effective_cache_size = $((mem_mb * 3 / 4))MB
maintenance_work_mem = $((mem_mb / 16))MB
work_mem = 16MB
wal_compression = on
checkpoint_completion_target = 0.9
random_page_cost = 1.1

log_connections = on
log_disconnections = on
log_line_prefix = '%m [%p] %q%u@%d from %h '
log_min_duration_statement = 1000
log_lock_waits = on
PGCONF

cat >"$CONF/pg_hba.conf" <<HBA
# Managed by setup-postgres.sh. TYPE DATABASE USER ADDRESS METHOD
local   all   postgres                 peer
local   all   all                      peer
hostssl all   all   127.0.0.1/32       scram-sha-256
hostssl all   all   ::1/128            scram-sha-256
hostssl all   all   $APP_SUBNET        scram-sha-256
host    all   all   0.0.0.0/0          reject
host    all   all   ::/0               reject
HBA
chown postgres:postgres "$CONF/pg_hba.conf" "$CONF/conf.d/90-mobileapp.conf"
chmod 640 "$CONF/pg_hba.conf"

systemctl enable "postgresql@$PG_VERSION-main"
systemctl restart "postgresql@$PG_VERSION-main"

########## 4. Application role and database ##########
psql_su() { sudo -u postgres psql -X -v ON_ERROR_STOP=1 "$@"; }

if ! psql_su -tAc "SELECT 1 FROM pg_roles WHERE rolname = '$DB_APP_USER'" | grep -q 1; then
  pw="$(openssl rand -base64 48 | tr -d '/+=\n' | cut -c1-40)"
  # Password goes through stdin, never the command line or the server log.
  psql_su <<SQL
SET log_statement = 'none';
SET log_min_duration_statement = -1;
CREATE ROLE "$DB_APP_USER" LOGIN PASSWORD '$pw';
SQL
  umask 077
  cat >/root/db-app-credentials <<CREDS
# PostgreSQL application credentials (generated on first boot, root only).
# Copy into the app's secret store / config on the app VM, then keep this file
# or delete it. Rotate with: sudo -u postgres psql -c "\\password $DB_APP_USER"
PGHOST=$DB_PRIVATE_IP
PGHOSTNAME=$DB_FQDN
PGPORT=5432
PGDATABASE=$DB_NAME
PGUSER=$DB_APP_USER
PGPASSWORD=$pw
PGSSLMODE=verify-full
# verify-full needs the server certificate on the client: copy
# /etc/mobileapp/db-server-ca.crt to the app VM and set PGSSLROOTCERT to it,
# and connect to PGHOSTNAME (the certificate also covers the IP).
DATABASE_URL=postgresql://$DB_APP_USER:$pw@$DB_FQDN:5432/$DB_NAME?sslmode=verify-full
CREDS
  unset pw
  log "created role $DB_APP_USER (credentials in /root/db-app-credentials)"
fi

if ! psql_su -tAc "SELECT 1 FROM pg_database WHERE datname = '$DB_NAME'" | grep -q 1; then
  psql_su -c "CREATE DATABASE \"$DB_NAME\" OWNER \"$DB_APP_USER\" ENCODING 'UTF8' TEMPLATE template0"
  psql_su -c "REVOKE ALL ON DATABASE \"$DB_NAME\" FROM PUBLIC"
  log "created database $DB_NAME"
fi

touch /var/lib/mobileapp-postgres-ready
log "PostgreSQL $PG_VERSION ready on $DB_PRIVATE_IP:5432 (TLS, scram-sha-256)"
