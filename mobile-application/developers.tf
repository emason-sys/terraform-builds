############################################
# Developer accounts (synced over SSH on apply)
############################################
# The developers map in terraform.tfvars is the single source of truth.
# Whenever it changes (or a VM is rebuilt), Terraform connects as the admin
# user and runs /usr/local/sbin/sync-developers on each VM:
#   - app VM: every developer
#   - DB VM:  only developers with db_access = true (reached via ProxyJump)
# Developers removed from the map are locked (home directory kept).
#
# Authentication: your admin private key from ssh-agent (default) or
# provisioner_private_key_path. The key is never stored in state.

locals {
  developers_app_json = jsonencode({
    for name, d in var.developers : name => {
      keys = [for k in d.ssh_public_keys : trimspace(k)]
      sudo = d.sudo
    }
  })

  developers_db_json = jsonencode({
    for name, d in var.developers : name => {
      keys = [for k in d.ssh_public_keys : trimspace(k)]
      sudo = d.db_sudo
    } if d.db_access
  })

  provisioner_use_agent   = var.provisioner_private_key_path == ""
  provisioner_private_key = local.provisioner_use_agent ? null : file(pathexpand(var.provisioner_private_key_path))

  sync_commands = [
    "set -e",
    "sudo cloud-init status --wait >/dev/null 2>&1 || true",
    "test -x /usr/local/sbin/sync-developers",
    "sudo install -D -m 600 -o root -g root /tmp/developers.json /etc/mobileapp/developers.json",
    "rm -f /tmp/developers.json",
    "sudo /usr/local/sbin/sync-developers /etc/mobileapp/developers.json",
  ]
}

resource "terraform_data" "developers_app" {
  count = var.manage_developers ? 1 : 0

  triggers_replace = [
    oci_core_instance.app.id,
    sha256(local.developers_app_json),
  ]

  connection {
    type        = "ssh"
    host        = oci_core_public_ip.app.ip_address
    user        = var.admin_username
    agent       = local.provisioner_use_agent
    private_key = local.provisioner_private_key
    timeout     = "20m"
  }

  provisioner "file" {
    content     = local.developers_app_json
    destination = "/tmp/developers.json"
  }

  provisioner "remote-exec" {
    inline = local.sync_commands
  }
}

resource "terraform_data" "developers_db" {
  count = var.manage_developers ? 1 : 0

  triggers_replace = [
    oci_core_instance.db.id,
    sha256(local.developers_db_json),
  ]

  connection {
    type        = "ssh"
    host        = local.db_private_ip
    user        = var.admin_username
    agent       = local.provisioner_use_agent
    private_key = local.provisioner_private_key
    timeout     = "30m"

    # Through the app VM, exactly like developers do with ProxyJump.
    bastion_host        = oci_core_public_ip.app.ip_address
    bastion_user        = var.admin_username
    bastion_private_key = local.provisioner_private_key
  }

  provisioner "file" {
    content     = local.developers_db_json
    destination = "/tmp/developers.json"
  }

  provisioner "remote-exec" {
    inline = local.sync_commands
  }

  # The app VM's sshd must be configured (PermitOpen to the DB) first.
  depends_on = [terraform_data.developers_app, oci_core_volume_attachment.db_data]
}
