############################################
# Lookups
############################################

# The compartment already exists. It is looked up by name, never created.
data "oci_identity_compartments" "target" {
  compartment_id = var.parent_compartment_ocid != "" ? var.parent_compartment_ocid : var.tenancy_ocid
  name           = var.compartment_name
  state          = "ACTIVE"
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.tenancy_ocid
}

# Oracle Services Network entry for the service gateway (Object Storage, OS
# Management, Vulnerability Scanning agent, Logging and so on).
data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

# Latest Canonical Ubuntu 24.04 (non-minimal, x86_64) platform image for the shape.
data "oci_core_images" "ubuntu_2404" {
  compartment_id           = local.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = var.instance_shape
  state                    = "AVAILABLE"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"

  filter {
    name   = "display_name"
    values = ["^Canonical-Ubuntu-24\\.04-[0-9]{4}\\.[0-9]{2}\\.[0-9]{2}-[0-9]+$"]
    regex  = true
  }
}

locals {
  compartment_id = one(data.oci_identity_compartments.target.compartments[*].id)

  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[var.availability_domain_number - 1].name

  image_id = var.image_ocid != "" ? var.image_ocid : data.oci_core_images.ubuntu_2404.images[0].id

  osn_service = data.oci_core_services.all.services[0]

  # Fixed private IPs so the app configuration and pg_hba never change on a rebuild.
  app_private_ip = cidrhost(var.app_subnet_cidr, 10)
  db_private_ip  = cidrhost(var.db_subnet_cidr, 10)

  vcn_dns_label = substr(replace(lower(var.name_prefix), "-", ""), 0, 15)
  db_fqdn       = "${var.db_hostname}.db.${local.vcn_dns_label}.oraclevcn.com"

  tags = merge({
    "project"    = var.name_prefix
    "managed-by" = "terraform"
  }, var.freeform_tags)
}

check "compartment_found" {
  assert {
    condition     = length(data.oci_identity_compartments.target.compartments) == 1
    error_message = "Expected exactly one ACTIVE compartment named '${var.compartment_name}' under the parent compartment (root by default)."
  }
}
