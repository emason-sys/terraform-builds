#!/usr/bin/env bash
# Reconcile developer accounts on this VM with a JSON spec pushed by Terraform.
#
#   sudo /usr/local/sbin/sync-developers /etc/mobileapp/developers.json
#
# Spec: {"alice": {"keys": ["ssh-ed25519 AAAA... alice@laptop"], "sudo": false}, ...}
#
# - Every developer gets their own account, key-only login (password locked),
#   membership of the 'developers' and 'sshusers' groups.
# - sudo=true writes /etc/sudoers.d/90-dev-<name> (validated with visudo).
# - A developer removed from the spec is LOCKED, not deleted: keys emptied,
#   removed from sshusers, sessions killed, home directory kept for review.
# - Accounts that are not in the 'developers' group are never touched.
set -euo pipefail

SPEC="${1:-/etc/mobileapp/developers.json}"
DEV_GROUP=developers
SSH_GROUP=sshusers

log() { echo "[sync-developers] $*"; logger -t sync-developers -- "$*" || true; }

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is not installed" >&2; exit 1; }
jq -e 'type == "object"' "$SPEC" >/dev/null || { echo "invalid spec $SPEC" >&2; exit 1; }

getent group "$DEV_GROUP" >/dev/null || groupadd "$DEV_GROUP"
getent group "$SSH_GROUP" >/dev/null || groupadd "$SSH_GROUP"

mapfile -t wanted < <(jq -r 'keys[]' "$SPEC")

is_wanted() {
  local u
  for u in "${wanted[@]}"; do [ "$u" = "$1" ] && return 0; done
  return 1
}

for u in "${wanted[@]}"; do
  if ! [[ "$u" =~ ^[a-z][a-z0-9_-]{1,30}$ ]]; then
    log "skipping invalid user name '$u'"
    continue
  fi

  if ! id "$u" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash --comment "Developer" --groups "$DEV_GROUP,$SSH_GROUP" "$u"
    log "created $u"
  elif ! id -nG "$u" | tr ' ' '\n' | grep -qx "$DEV_GROUP"; then
    log "refusing to manage existing non-developer account '$u'"
    continue
  else
    usermod --expiredate '' --shell /bin/bash --append --groups "$SSH_GROUP" "$u"
  fi

  # Keys only: lock the password (sshd uses PAM, so public keys still work).
  passwd --lock "$u" >/dev/null

  home="$(getent passwd "$u" | cut -d: -f6)"
  install -d -m 700 -o "$u" -g "$u" "$home/.ssh"
  tmp="$(mktemp)"
  jq -r --arg u "$u" '.[$u].keys[]' "$SPEC" >"$tmp"
  install -m 600 -o "$u" -g "$u" "$tmp" "$home/.ssh/authorized_keys"
  rm -f "$tmp"

  sudo_file="/etc/sudoers.d/90-dev-$u"
  if [ "$(jq -r --arg u "$u" '.[$u].sudo' "$SPEC")" = "true" ]; then
    tmp="$(mktemp)"
    echo "$u ALL=(ALL) NOPASSWD:ALL" >"$tmp"
    if visudo -cqf "$tmp"; then
      install -m 440 -o root -g root "$tmp" "$sudo_file"
    else
      log "sudoers entry for $u failed validation, not installed"
    fi
    rm -f "$tmp"
  else
    rm -f "$sudo_file"
  fi
  log "synced $u (sudo=$(jq -r --arg u "$u" '.[$u].sudo' "$SPEC"))"
done

# Lock developers that are no longer in the spec.
members="$(getent group "$DEV_GROUP" | cut -d: -f4 | tr ',' ' ')"
for u in $members; do
  is_wanted "$u" && continue
  usermod --lock --expiredate 1 --shell /usr/sbin/nologin "$u" || true
  gpasswd --delete "$u" "$SSH_GROUP" >/dev/null 2>&1 || true
  home="$(getent passwd "$u" | cut -d: -f6)"
  [ -f "$home/.ssh/authorized_keys" ] && : >"$home/.ssh/authorized_keys"
  rm -f "/etc/sudoers.d/90-dev-$u"
  pkill -KILL -u "$u" 2>/dev/null || true
  log "locked removed developer $u (home directory kept)"
done

log "done: ${#wanted[@]} active developer(s)"
