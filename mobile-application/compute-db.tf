############################################
# PostgreSQL VM: private subnet, no public IP, CMK boot + data volumes
############################################

resource "oci_core_instance" "db" {
  compartment_id      = local.compartment_id
  availability_domain = local.availability_domain
  display_name        = "${var.name_prefix}-db-vm"
  shape               = var.instance_shape
  freeform_tags       = merge(local.tags, { "role" = "database" })

  is_pv_encryption_in_transit_enabled = true

  shape_config {
    ocpus         = var.db_ocpus
    memory_in_gbs = var.db_memory_gbs
  }

  source_details {
    source_type             = "image"
    source_id               = local.image_id
    boot_volume_size_in_gbs = var.db_boot_volume_size_gbs
    boot_volume_vpus_per_gb = var.boot_volume_vpus_per_gb
    kms_key_id              = oci_kms_key.data.id
  }

  create_vnic_details {
    subnet_id                 = oci_core_subnet.db.id
    nsg_ids                   = [oci_core_network_security_group.db.id]
    assign_public_ip          = "false"
    private_ip                = local.db_private_ip
    assign_private_dns_record = true
    hostname_label            = var.db_hostname
    display_name              = "${var.name_prefix}-db-vnic"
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
      role             = "db"
      hostname         = var.db_hostname
      auto_reboot_time = var.db_auto_reboot_time
    })))
  }

  preserve_boot_volume = false

  lifecycle {
    # Database data lives on oci_core_volume.db_data, which survives a rebuild.
    # To rebuild deliberately: terraform apply -replace=oci_core_instance.db
    ignore_changes = [
      metadata,
      source_details[0].source_id,
    ]
  }

  depends_on = [time_sleep.iam_propagation]
}

# PostgreSQL data directory: separate block volume, CMK-encrypted, protected
# from accidental destroy, and kept when the VM is rebuilt.
resource "oci_core_volume" "db_data" {
  compartment_id      = local.compartment_id
  availability_domain = local.availability_domain
  display_name        = "${var.name_prefix}-db-data"
  size_in_gbs         = var.db_data_volume_size_gbs
  vpus_per_gb         = var.db_data_volume_vpus_per_gb
  kms_key_id          = oci_kms_key.data.id
  freeform_tags       = merge(local.tags, { "role" = "database-data" })

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [time_sleep.iam_propagation]
}

resource "oci_core_volume_attachment" "db_data" {
  attachment_type                     = "paravirtualized"
  instance_id                         = oci_core_instance.db.id
  volume_id                           = oci_core_volume.db_data.id
  display_name                        = "${var.name_prefix}-db-data-attachment"
  is_pv_encryption_in_transit_enabled = true
  is_read_only                        = false
}
