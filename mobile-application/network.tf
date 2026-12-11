############################################
# VCN, gateways and routing
############################################
#
#   Internet ──► LB subnet (public)  : flexible LB + WAF, 443 (80 = redirect only)
#            ──► App subnet (public) : app VM, reserved public IP, SSH only
#                DB subnet (private) : PostgreSQL VM, no public IP
#                                      NAT gateway for patches, service gateway for OCI services
#
resource "oci_core_vcn" "this" {
  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-vcn"
  cidr_blocks    = [var.vcn_cidr]
  dns_label      = local.vcn_dns_label
  freeform_tags  = local.tags
}

resource "oci_core_internet_gateway" "this" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-igw"
  enabled        = true
  freeform_tags  = local.tags
}

resource "oci_core_nat_gateway" "this" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-natgw"
  block_traffic  = false
  freeform_tags  = local.tags
}

resource "oci_core_service_gateway" "this" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-sgw"
  freeform_tags  = local.tags

  services {
    service_id = local.osn_service.id
  }
}

resource "oci_core_route_table" "public" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-public-rt"
  freeform_tags  = local.tags

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.this.id
    description       = "Default route to the internet gateway"
  }
}

resource "oci_core_route_table" "private" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-private-rt"
  freeform_tags  = local.tags

  route_rules {
    destination       = local.osn_service.cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.this.id
    description       = "OCI services (Object Storage backups, agents) over the service gateway"
  }

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_nat_gateway.this.id
    description       = "Outbound-only internet (patches) through the NAT gateway"
  }
}

# Strip every rule from the VCN's default security list. All filtering is done
# by Network Security Groups, which are easier to audit.
resource "oci_core_default_security_list" "locked" {
  manage_default_resource_id = oci_core_vcn.this.default_security_list_id
  display_name               = "${var.name_prefix}-default-sl-empty"
  freeform_tags              = local.tags
}

resource "oci_core_subnet" "lb" {
  compartment_id             = local.compartment_id
  vcn_id                     = oci_core_vcn.this.id
  display_name               = "${var.name_prefix}-lb-subnet"
  cidr_block                 = var.lb_subnet_cidr
  dns_label                  = "lb"
  route_table_id             = oci_core_route_table.public.id
  security_list_ids          = [oci_core_vcn.this.default_security_list_id]
  prohibit_public_ip_on_vnic = false
  freeform_tags              = local.tags

  depends_on = [oci_core_default_security_list.locked]
}

resource "oci_core_subnet" "app" {
  compartment_id             = local.compartment_id
  vcn_id                     = oci_core_vcn.this.id
  display_name               = "${var.name_prefix}-app-subnet"
  cidr_block                 = var.app_subnet_cidr
  dns_label                  = "app"
  route_table_id             = oci_core_route_table.public.id
  security_list_ids          = [oci_core_vcn.this.default_security_list_id]
  prohibit_public_ip_on_vnic = false
  freeform_tags              = local.tags

  depends_on = [oci_core_default_security_list.locked]
}

resource "oci_core_subnet" "db" {
  compartment_id             = local.compartment_id
  vcn_id                     = oci_core_vcn.this.id
  display_name               = "${var.name_prefix}-db-subnet"
  cidr_block                 = var.db_subnet_cidr
  dns_label                  = "db"
  route_table_id             = oci_core_route_table.private.id
  security_list_ids          = [oci_core_vcn.this.default_security_list_id]
  prohibit_public_ip_on_vnic = true # private subnet: no VNIC here can ever get a public IP
  freeform_tags              = local.tags

  depends_on = [oci_core_default_security_list.locked]
}

############################################
# Network Security Groups
############################################

resource "oci_core_network_security_group" "lb" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-lb-nsg"
  freeform_tags  = local.tags
}

resource "oci_core_network_security_group" "app" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-app-nsg"
  freeform_tags  = local.tags
}

resource "oci_core_network_security_group" "db" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "${var.name_prefix}-db-nsg"
  freeform_tags  = local.tags
}

# ---------- Load balancer NSG ----------

resource "oci_core_network_security_group_security_rule" "lb_https_in" {
  for_each = toset(var.lb_allowed_cidrs)

  network_security_group_id = oci_core_network_security_group.lb.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = each.value
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "HTTPS from ${each.value}"

  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}

resource "oci_core_network_security_group_security_rule" "lb_http_in" {
  for_each = var.lb_enable_http_redirect ? toset(var.lb_allowed_cidrs) : toset([])

  network_security_group_id = oci_core_network_security_group.lb.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = each.value
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "HTTP from ${each.value} (redirected to HTTPS)"

  tcp_options {
    destination_port_range {
      min = 80
      max = 80
    }
  }
}

resource "oci_core_network_security_group_security_rule" "lb_to_app" {
  network_security_group_id = oci_core_network_security_group.lb.id
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = oci_core_network_security_group.app.id
  destination_type          = "NETWORK_SECURITY_GROUP"
  stateless                 = false
  description               = "LB to app backend port"

  tcp_options {
    destination_port_range {
      min = var.app_backend_port
      max = var.app_backend_port
    }
  }
}

# ---------- App VM NSG ----------

resource "oci_core_network_security_group_security_rule" "app_ssh_in" {
  for_each = toset(var.ssh_allowed_cidrs)

  network_security_group_id = oci_core_network_security_group.app.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = each.value
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "SSH from ${each.value}"

  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}

resource "oci_core_network_security_group_security_rule" "app_from_lb" {
  network_security_group_id = oci_core_network_security_group.app.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = oci_core_network_security_group.lb.id
  source_type               = "NETWORK_SECURITY_GROUP"
  stateless                 = false
  description               = "App port from the load balancer only"

  tcp_options {
    destination_port_range {
      min = var.app_backend_port
      max = var.app_backend_port
    }
  }
}

resource "oci_core_network_security_group_security_rule" "app_to_db" {
  for_each = toset(["22", "5432"])

  network_security_group_id = oci_core_network_security_group.app.id
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = oci_core_network_security_group.db.id
  destination_type          = "NETWORK_SECURITY_GROUP"
  stateless                 = false
  description               = each.value == "22" ? "SSH to DB VM (ProxyJump)" : "PostgreSQL to DB VM"

  tcp_options {
    destination_port_range {
      min = tonumber(each.value)
      max = tonumber(each.value)
    }
  }
}

# ---------- DB VM NSG ----------

resource "oci_core_network_security_group_security_rule" "db_from_app" {
  for_each = toset(["22", "5432"])

  network_security_group_id = oci_core_network_security_group.db.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = oci_core_network_security_group.app.id
  source_type               = "NETWORK_SECURITY_GROUP"
  stateless                 = false
  description               = each.value == "22" ? "SSH from the app VM only (ProxyJump)" : "PostgreSQL from the app VM only"

  tcp_options {
    destination_port_range {
      min = tonumber(each.value)
      max = tonumber(each.value)
    }
  }
}

resource "oci_core_network_security_group_security_rule" "db_to_osn" {
  network_security_group_id = oci_core_network_security_group.db.id
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = local.osn_service.cidr_block
  destination_type          = "SERVICE_CIDR_BLOCK"
  stateless                 = false
  description               = "HTTPS to OCI services via the service gateway"

  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}

# ---------- Rules shared by both VM NSGs ----------

locals {
  vm_nsgs = {
    app = oci_core_network_security_group.app.id
    db  = oci_core_network_security_group.db.id
  }
  vm_egress_ports = { for pair in setproduct(keys(local.vm_nsgs), var.egress_tcp_ports) : "${pair[0]}-${pair[1]}" => pair }
}

# Path MTU discovery (ICMP type 3 code 4), as in OCI's default rules.
resource "oci_core_network_security_group_security_rule" "vm_icmp_pmtu_in" {
  for_each = local.vm_nsgs

  network_security_group_id = each.value
  direction                 = "INGRESS"
  protocol                  = "1"
  source                    = each.key == "db" ? var.vcn_cidr : "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "ICMP fragmentation needed (path MTU discovery)"

  icmp_options {
    type = 3
    code = 4
  }
}

resource "oci_core_network_security_group_security_rule" "vm_egress_tcp" {
  for_each = local.vm_egress_ports

  network_security_group_id = local.vm_nsgs[each.value[0]]
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
  stateless                 = false
  description               = "Outbound TCP ${each.value[1]}"

  tcp_options {
    destination_port_range {
      min = each.value[1]
      max = each.value[1]
    }
  }
}

# OCI link-local services: instance metadata (IMDSv2), VCN DNS resolver and NTP.
resource "oci_core_network_security_group_security_rule" "vm_egress_link_local" {
  for_each = local.vm_nsgs

  network_security_group_id = each.value
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "169.254.0.0/16"
  destination_type          = "CIDR_BLOCK"
  stateless                 = false
  description               = "OCI metadata, DNS and NTP (link-local)"
}
