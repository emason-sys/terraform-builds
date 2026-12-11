############################################
# App VM: Ubuntu 24.04, Shielded, IMDSv2 only, CMK boot volume
############################################
# Public IP is for SSH only. Web traffic reaches the app port ONLY from the
# load balancer NSG (see network.tf); nothing listens publicly on 443 here.

resource "oci_core_instance" "app" {
  compartment_id      = local.compartment_id
  availability_domain = local.availability_domain
  display_name        = "${var.name_prefix}-app-vm"
  shape               = var.instance_shape
  freeform_tags       = merge(local.tags, { "role" = "app" })

  is_pv_encryption_in_transit_enabled = true

  shape_config {
    ocpus         = var.app_ocpus
    memory_in_gbs = var.app_memory_gbs
  }

  source_details {
    source_type             = "image"
    source_id               = local.image_id
    boot_volume_size_in_gbs = var.app_boot_volume_size_gbs
    boot_volume_vpus_per_gb = var.boot_volume_vpus_per_gb
    kms_key_id              = oci_kms_key.data.id
  }

  create_vnic_details {
    subnet_id                 = oci_core_subnet.app.id
    nsg_ids                   = [oci_core_network_security_group.app.id]
    assign_public_ip          = "false" # the reserved public IP is attached below
    private_ip                = local.app_private_ip
    assign_private_dns_record = true
    hostname_label            = var.app_hostname
    display_name              = "${var.name_prefix}-app-vnic"
  }

  launch_options {
    network_type                        = "PARAVIRTUALIZED"
    is_pv_encryption_in_transit_enabled = true
  }

  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  dynamic "platform_config" {
    for_each = var.enable_shielded_instance ? [1] : []
    content {
      type                               = "AMD_VM"
      is_secure_boot_enabled             = true
      is_measured_boot_enabled           = true
      is_trusted_platform_module_enabled = true
    }
  }

  availability_config {
    is_live_migration_preferred = true
    recovery_action             = "RESTORE_INSTANCE"
  }

  agent_config {
    is_management_disabled = false
    is_monitoring_disabled = false

    plugins_config {
      name          = "Vulnerability Scanning"
      desired_state = var.enable_vulnerability_scanning ? "ENABLED" : "DISABLED"
    }
    plugins_config {
      name          = "Compute Instance Monitoring"
      desired_state = "ENABLED"
    }
    plugins_config {
      # Not usable: developers have no OCI IAM access.
      name          = "Bastion"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Compute Instance Run Command"
      desired_state = "DISABLED"
    }
  }

  metadata = {
    user_data = base64gzip(templatefile("${path.module}/cloud-init/cloud-init.yaml.tftpl", merge(local.cloud_init_common, {
      role             = "app"
      hostname         = var.app_hostname
      auto_reboot_time = var.app_auto_reboot_time
    })))
  }

  preserve_boot_volume = false

  lifecycle {
    # cloud-init runs only on first boot, and a newer Ubuntu image would force
    # a rebuild. Neither should silently replace a VM the developers work on.
    # To rebuild deliberately: terraform apply -replace=oci_core_instance.app
    ignore_changes = [
      metadata,
      source_details[0].source_id,
    ]
  }

  depends_on = [time_sleep.iam_propagation]
}

locals {
  # Values shared by both VMs' cloud-init. Role-specific keys are merged in.
  cloud_init_common = {
    admin_username             = var.admin_username
    admin_ssh_public_keys      = [for k in var.admin_ssh_public_keys : trimspace(k)]
    timezone                   = var.timezone
    auto_reboot_after_upgrades = var.auto_reboot_after_upgrades
    sync_developers_script     = file("${path.module}/files/sync-developers.sh")
    lb_subnet_cidr             = var.lb_subnet_cidr
    app_subnet_cidr            = var.app_subnet_cidr
    app_backend_port           = var.app_backend_port
    db_private_ip              = local.db_private_ip
    db_fqdn                    = local.db_fqdn
    # DB-only values (ignored by the app template branch)
    pg_version            = "16"
    db_name               = var.db_name
    db_app_user           = var.db_app_user
    db_backup_time        = var.db_backup_time
    backup_bucket         = "${var.name_prefix}-db-backups"
    os_namespace          = data.oci_objectstorage_namespace.ns.namespace
    oci_region            = var.region
    setup_postgres_script = file("${path.module}/files/setup-postgres.sh")
    pg_backup_script      = file("${path.module}/files/pg-backup.sh")
  }
}

data "oci_core_private_ips" "app" {
  ip_address = local.app_private_ip
  subnet_id  = oci_core_subnet.app.id

  depends_on = [oci_core_instance.app]
}

# Reserved public IP for SSH: survives instance rebuilds, so developers' SSH
# config never changes.
resource "oci_core_public_ip" "app" {
  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-app-ssh-ip"
  lifetime       = "RESERVED"
  private_ip_id  = data.oci_core_private_ips.app.private_ips[0].id
  freeform_tags  = local.tags

  lifecycle {
    prevent_destroy = true
  }
}
