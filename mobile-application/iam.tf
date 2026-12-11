############################################
# Service policies (tenancy level, scoped to the compartment)
############################################

locals {
  objectstorage_service = "objectstorage-${var.region}"

  service_policy_statements = concat(
    [
      # Block Volume and Object Storage may use ONLY the data key.
      "Allow service blockstorage to use keys in compartment id ${local.compartment_id} where target.key.id = '${oci_kms_key.data.id}'",
      "Allow service ${local.objectstorage_service} to use keys in compartment id ${local.compartment_id} where target.key.id = '${oci_kms_key.data.id}'",
      # Needed for the backup bucket's lifecycle (auto-delete) policy.
      "Allow service ${local.objectstorage_service} to manage object-family in compartment id ${local.compartment_id}",
    ],
    var.enable_vulnerability_scanning ? [
      "Allow service vulnerability-scanning-service to manage instances in compartment id ${local.compartment_id}",
      "Allow service vulnerability-scanning-service to read compartments in compartment id ${local.compartment_id}",
      "Allow service vulnerability-scanning-service to read vnics in compartment id ${local.compartment_id}",
      "Allow service vulnerability-scanning-service to read vnic-attachments in compartment id ${local.compartment_id}",
    ] : [],
  )
}

resource "oci_identity_policy" "services" {
  provider = oci.home

  compartment_id = var.tenancy_ocid
  name           = "${var.name_prefix}-service-policy"
  description    = "Service permissions for the ${var.compartment_name} stack (managed by Terraform)"
  statements     = local.service_policy_statements
  freeform_tags  = local.tags
}

# IAM changes take a short time to propagate before volumes and buckets are
# created with the customer-managed key.
resource "time_sleep" "iam_propagation" {
  depends_on      = [oci_identity_policy.services]
  create_duration = "60s"
}

############################################
# DB VM identity (instance principal) for backups
############################################
# The DB VM may only CREATE and LIST objects in the backup bucket. It cannot
# read, overwrite or delete them, so a compromised DB host cannot destroy the
# backups. Old backups are removed by the bucket's lifecycle policy.

resource "oci_identity_dynamic_group" "db" {
  provider = oci.home

  compartment_id = var.tenancy_ocid
  name           = "${var.name_prefix}-db-host"
  description    = "PostgreSQL VM of the ${var.compartment_name} stack (backup uploads)"
  matching_rule  = "ALL {instance.id = '${oci_core_instance.db.id}'}"
  freeform_tags  = local.tags
}

resource "oci_identity_policy" "db_backup" {
  provider = oci.home

  compartment_id = var.tenancy_ocid
  name           = "${var.name_prefix}-db-backup-policy"
  description    = "Lets the ${var.compartment_name} DB VM upload backups (managed by Terraform)"
  freeform_tags  = local.tags

  statements = [
    "Allow dynamic-group id ${oci_identity_dynamic_group.db.id} to read buckets in compartment id ${local.compartment_id} where target.bucket.name = '${oci_objectstorage_bucket.db_backups.name}'",
    "Allow dynamic-group id ${oci_identity_dynamic_group.db.id} to manage objects in compartment id ${local.compartment_id} where all {target.bucket.name = '${oci_objectstorage_bucket.db_backups.name}', any {request.permission = 'OBJECT_CREATE', request.permission = 'OBJECT_INSPECT'}}",
  ]
}
