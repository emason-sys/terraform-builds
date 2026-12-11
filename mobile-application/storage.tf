############################################
# PostgreSQL backups: Object Storage bucket (logical dumps)
############################################

resource "oci_objectstorage_bucket" "db_backups" {
  compartment_id        = local.compartment_id
  namespace             = data.oci_objectstorage_namespace.ns.namespace
  name                  = "${var.name_prefix}-db-backups"
  access_type           = "NoPublicAccess"
  storage_tier          = "Standard"
  versioning            = "Disabled"
  kms_key_id            = oci_kms_key.data.id
  object_events_enabled = false
  freeform_tags         = local.tags

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [time_sleep.iam_propagation]
}

resource "oci_objectstorage_object_lifecycle_policy" "db_backups" {
  namespace = data.oci_objectstorage_namespace.ns.namespace
  bucket    = oci_objectstorage_bucket.db_backups.name

  rules {
    name        = "delete-after-${var.db_backup_retention_days}-days"
    action      = "DELETE"
    is_enabled  = true
    target      = "objects"
    time_amount = var.db_backup_retention_days
    time_unit   = "DAYS"
  }

  depends_on = [time_sleep.iam_propagation]
}

############################################
# Block volume backups (crash-consistent, daily)
############################################

resource "oci_core_volume_backup_policy" "daily" {
  count = var.enable_volume_backups ? 1 : 0

  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-daily-backups"
  freeform_tags  = local.tags

  schedules {
    backup_type       = "INCREMENTAL"
    period            = "ONE_DAY"
    hour_of_day       = 3
    time_zone         = "REGIONAL_DATA_CENTER_TIME"
    retention_seconds = var.volume_backup_retention_days * 86400
  }
}

locals {
  backed_up_volumes = {
    app_boot = oci_core_instance.app.boot_volume_id
    db_boot  = oci_core_instance.db.boot_volume_id
    db_data  = oci_core_volume.db_data.id
  }
}

resource "oci_core_volume_backup_policy_assignment" "this" {
  for_each = var.enable_volume_backups ? local.backed_up_volumes : {}

  asset_id  = each.value
  policy_id = oci_core_volume_backup_policy.daily[0].id
}
