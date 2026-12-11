############################################
# OCI Web Application Firewall on the load balancer
############################################
# - OCI-managed protection rules: the latest version of every capability
#   tagged "Recommended" (OWASP Top 10 style: SQLi, XSS, RCE, LFI, protocol
#   anomalies and so on), with request body inspection.
# - Per-client rate limiting (429 when exceeded).
# - waf_mode = DETECTION only logs matches (use it while tuning false positives).

data "oci_waf_protection_capabilities" "recommended" {
  count = var.enable_waf ? 1 : 0

  compartment_id    = local.compartment_id
  group_tag         = [var.waf_protection_group_tag]
  is_latest_version = [true]
  type              = "REQUEST_PROTECTION_CAPABILITY"
}

locals {
  waf_capabilities = var.enable_waf ? [
    for c in data.oci_waf_protection_capabilities.recommended[0].protection_capability_collection[0].items : {
      key     = c.key
      version = c.version
    }
  ] : []

  waf_protection_action = var.waf_mode == "BLOCK" ? "block-403" : "log-only"
}

resource "oci_waf_web_app_firewall_policy" "this" {
  count = var.enable_waf ? 1 : 0

  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-waf-policy"
  freeform_tags  = local.tags

  actions {
    name = "log-only"
    type = "CHECK"
  }

  actions {
    name = "allow"
    type = "ALLOW"
  }

  actions {
    name = "block-403"
    type = "RETURN_HTTP_RESPONSE"
    code = 403

    body {
      type = "STATIC_TEXT"
      text = "{\"error\":\"request blocked\"}"
    }

    headers {
      name  = "Content-Type"
      value = "application/json"
    }
  }

  actions {
    name = "rate-limited-429"
    type = "RETURN_HTTP_RESPONSE"
    code = 429

    body {
      type = "STATIC_TEXT"
      text = "{\"error\":\"too many requests\"}"
    }

    headers {
      name  = "Content-Type"
      value = "application/json"
    }
  }

  request_protection {
    body_inspection_size_limit_in_bytes = var.waf_body_inspection_limit_bytes

    rules {
      type                       = "PROTECTION"
      name                       = "oci-recommended-protections"
      action_name                = local.waf_protection_action
      is_body_inspection_enabled = true

      dynamic "protection_capabilities" {
        for_each = local.waf_capabilities
        content {
          key     = protection_capabilities.value.key
          version = protection_capabilities.value.version
        }
      }
    }
  }

  dynamic "request_rate_limiting" {
    for_each = var.waf_rate_limit_requests > 0 ? [1] : []
    content {
      rules {
        type        = "REQUEST_RATE_LIMITING"
        name        = "per-client-rate-limit"
        action_name = var.waf_mode == "BLOCK" ? "rate-limited-429" : "log-only"

        configurations {
          period_in_seconds          = var.waf_rate_limit_period_seconds
          requests_limit             = var.waf_rate_limit_requests
          action_duration_in_seconds = var.waf_rate_limit_block_seconds
        }
      }
    }
  }

  lifecycle {
    precondition {
      condition     = length(local.waf_capabilities) > 0
      error_message = "No WAF protection capabilities matched group tag '${var.waf_protection_group_tag}'. List them with: oci waf protection-capability list --compartment-id <compartment OCID> --all"
    }
  }
}

resource "oci_waf_web_app_firewall" "this" {
  count = var.enable_waf ? 1 : 0

  compartment_id             = local.compartment_id
  display_name               = "${var.name_prefix}-waf"
  backend_type               = "LOAD_BALANCER"
  load_balancer_id           = oci_load_balancer_load_balancer.this.id
  web_app_firewall_policy_id = oci_waf_web_app_firewall_policy.this[0].id
  freeform_tags              = local.tags
}
