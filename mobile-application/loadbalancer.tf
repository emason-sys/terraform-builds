############################################
# Public flexible load balancer (HTTPS 443 -> app VM)
############################################
# TLS terminates on the load balancer. The WAF (waf.tf) inspects requests
# before they reach the backend. The app VM only accepts the backend port
# from the LB NSG.

# Reserved public IP for the LB: the address (and DNS record) stays the same
# even if the load balancer is ever recreated.
resource "oci_core_public_ip" "lb" {
  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-lb-ip"
  lifetime       = "RESERVED"
  freeform_tags  = local.tags

  lifecycle {
    prevent_destroy = true
    # The load balancer attaches the IP to its own private IP.
    ignore_changes = [private_ip_id]
  }
}

resource "oci_load_balancer_load_balancer" "this" {
  compartment_id               = local.compartment_id
  display_name                 = "${var.name_prefix}-lb"
  shape                        = "flexible"
  subnet_ids                   = [oci_core_subnet.lb.id]
  is_private                   = false
  network_security_group_ids   = [oci_core_network_security_group.lb.id]
  is_delete_protection_enabled = var.lb_delete_protection
  is_request_id_enabled        = true
  request_id_header            = "X-Request-Id"
  freeform_tags                = local.tags

  shape_details {
    minimum_bandwidth_in_mbps = var.lb_min_bandwidth_mbps
    maximum_bandwidth_in_mbps = var.lb_max_bandwidth_mbps
  }

  reserved_ips {
    id = oci_core_public_ip.lb.id
  }
}

############################################
# Certificate
############################################
# Until the wildcard certificate (Sectigo or Let's Encrypt) is imported into
# the OCI Certificates service, a self-signed placeholder is served. Set
# lb_certificate_ids = ["<certificate OCID>"] and apply to switch: the
# placeholder is then deleted. See docs/DEPLOYMENT_RUNBOOK.md, Phase 7.
#
# The placeholder's private key is stored in Terraform state (encrypted state
# bucket). That is acceptable for a throwaway self-signed certificate; the real
# certificate's key never enters Terraform because it lives in the
# Certificates service and is referenced by OCID only.

locals {
  use_placeholder_cert = length(var.lb_certificate_ids) == 0
}

resource "tls_private_key" "placeholder" {
  count     = local.use_placeholder_cert ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "placeholder" {
  count           = local.use_placeholder_cert ? 1 : 0
  private_key_pem = tls_private_key.placeholder[0].private_key_pem

  subject {
    common_name  = var.lb_placeholder_common_name
    organization = "Placeholder - replace with the real certificate"
  }

  validity_period_hours = 24 * 365
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
}

resource "oci_load_balancer_certificate" "placeholder" {
  count = local.use_placeholder_cert ? 1 : 0

  load_balancer_id   = oci_load_balancer_load_balancer.this.id
  certificate_name   = "${var.name_prefix}-placeholder-selfsigned"
  public_certificate = tls_self_signed_cert.placeholder[0].cert_pem
  private_key        = tls_private_key.placeholder[0].private_key_pem

  lifecycle {
    create_before_destroy = true
  }
}

############################################
# Backend set and backend (app VM)
############################################

resource "oci_load_balancer_backend_set" "app" {
  load_balancer_id = oci_load_balancer_load_balancer.this.id
  name             = "app-backend"
  policy           = "LEAST_CONNECTIONS"

  health_checker {
    protocol          = var.lb_health_check_protocol
    port              = var.app_backend_port
    url_path          = var.lb_health_check_protocol == "HTTP" ? var.lb_health_check_path : null
    return_code       = var.lb_health_check_protocol == "HTTP" ? 200 : null
    interval_ms       = 10000
    timeout_in_millis = 3000
    retries           = 3
  }
}

resource "oci_load_balancer_backend" "app" {
  load_balancer_id = oci_load_balancer_load_balancer.this.id
  backendset_name  = oci_load_balancer_backend_set.app.name
  ip_address       = local.app_private_ip
  port             = var.app_backend_port
  weight           = 1
  backup           = false
  drain            = false
  offline          = false

  depends_on = [oci_core_instance.app]
}

############################################
# Listeners
############################################

resource "oci_load_balancer_listener" "https" {
  load_balancer_id         = oci_load_balancer_load_balancer.this.id
  name                     = "https"
  default_backend_set_name = oci_load_balancer_backend_set.app.name
  port                     = 443
  protocol                 = var.lb_listener_protocol

  ssl_configuration {
    certificate_name        = local.use_placeholder_cert ? oci_load_balancer_certificate.placeholder[0].certificate_name : null
    certificate_ids         = local.use_placeholder_cert ? null : var.lb_certificate_ids
    cipher_suite_name       = var.lb_cipher_suite_name
    protocols               = ["TLSv1.2", "TLSv1.3"]
    server_order_preference = "ENABLED"
    verify_peer_certificate = false
  }

  connection_configuration {
    idle_timeout_in_seconds = 120
  }
}

# Port 80 exists only to send clients to HTTPS.
resource "oci_load_balancer_rule_set" "https_redirect" {
  count = var.lb_enable_http_redirect ? 1 : 0

  load_balancer_id = oci_load_balancer_load_balancer.this.id
  name             = "https_redirect"

  items {
    action = "REDIRECT"

    conditions {
      attribute_name  = "PATH"
      attribute_value = "/"
      operator        = "PREFIX_MATCH"
    }

    redirect_uri {
      protocol = "HTTPS"
      host     = "{host}"
      port     = 443
      path     = "{path}"
      query    = "{query}"
    }

    response_code = 301
  }
}

resource "oci_load_balancer_listener" "http_redirect" {
  count = var.lb_enable_http_redirect ? 1 : 0

  load_balancer_id         = oci_load_balancer_load_balancer.this.id
  name                     = "http-redirect"
  default_backend_set_name = oci_load_balancer_backend_set.app.name
  port                     = 80
  protocol                 = "HTTP"
  rule_set_names           = [oci_load_balancer_rule_set.https_redirect[0].name]
}
