############################################
# Cloud Guard target
############################################
# Cloud Guard itself is enabled once per tenancy in the Console. This adds a
# target for the compartment using the Oracle-managed configuration and
# activity detector recipes. All Cloud Guard calls go to the reporting region.

data "oci_cloud_guard_detector_recipes" "oracle" {
  provider = oci.cloudguard

  count          = var.create_cloud_guard_target ? 1 : 0
  compartment_id = var.tenancy_ocid
}

locals {
  cloud_guard_recipe_ids = var.create_cloud_guard_target ? [
    for r in data.oci_cloud_guard_detector_recipes.oracle[0].detector_recipe_collection[0].items : r.id
    if r.owner == "ORACLE" && contains(["IAAS_CONFIGURATION_DETECTOR", "IAAS_ACTIVITY_DETECTOR"], r.detector)
  ] : []
}

resource "oci_cloud_guard_target" "compartment" {
  provider = oci.cloudguard

  count = var.create_cloud_guard_target ? 1 : 0

  compartment_id       = local.compartment_id
  display_name         = "${var.name_prefix}-cloud-guard-target"
  description          = "Cloud Guard target for the ${var.compartment_name} compartment"
  target_resource_type = "COMPARTMENT"
  target_resource_id   = local.compartment_id
  freeform_tags        = local.tags

  dynamic "target_detector_recipes" {
    for_each = toset(local.cloud_guard_recipe_ids)
    content {
      detector_recipe_id = target_detector_recipes.value
    }
  }
}

############################################
# Vulnerability Scanning (host agent + CIS + port scan)
############################################

resource "oci_vulnerability_scanning_host_scan_recipe" "this" {
  count = var.enable_vulnerability_scanning ? 1 : 0

  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-host-scan-recipe"
  freeform_tags  = local.tags

  port_settings {
    scan_level = "STANDARD"
  }

  agent_settings {
    scan_level = "STANDARD"

    agent_configuration {
      vendor = "OCI"

      cis_benchmark_settings {
        scan_level = "MEDIUM"
      }
    }
  }

  schedule {
    type        = "WEEKLY"
    day_of_week = "SUNDAY"
  }
}

resource "oci_vulnerability_scanning_host_scan_target" "this" {
  count = var.enable_vulnerability_scanning ? 1 : 0

  compartment_id        = local.compartment_id
  display_name          = "${var.name_prefix}-host-scan-target"
  description           = "Weekly host scan of the ${var.compartment_name} compartment"
  host_scan_recipe_id   = oci_vulnerability_scanning_host_scan_recipe.this[0].id
  target_compartment_id = local.compartment_id
  freeform_tags         = local.tags

  depends_on = [oci_identity_policy.services]
}

############################################
# Logging: VCN flow logs, load balancer and WAF logs
############################################

resource "oci_logging_log_group" "this" {
  count = var.enable_flow_logs || var.enable_lb_waf_logs ? 1 : 0

  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-log-group"
  description    = "Network, load balancer and WAF logs for the ${var.compartment_name} stack"
  freeform_tags  = local.tags
}

locals {
  flow_log_subnets = var.enable_flow_logs ? {
    lb  = oci_core_subnet.lb.id
    app = oci_core_subnet.app.id
    db  = oci_core_subnet.db.id
  } : {}

  service_logs = merge(
    { for k, id in local.flow_log_subnets : "flow-${k}" => { service = "flowlogs", category = "all", resource = id } },
    var.enable_lb_waf_logs ? {
      "lb-access" = { service = "loadbalancer", category = "access", resource = oci_load_balancer_load_balancer.this.id }
      "lb-error"  = { service = "loadbalancer", category = "error", resource = oci_load_balancer_load_balancer.this.id }
    } : {},
    var.enable_lb_waf_logs && var.enable_waf ? {
      "waf" = { service = "waf", category = "all", resource = oci_waf_web_app_firewall.this[0].id }
    } : {},
  )
}

resource "oci_logging_log" "service" {
  for_each = local.service_logs

  display_name       = "${var.name_prefix}-${each.key}-log"
  log_group_id       = oci_logging_log_group.this[0].id
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = var.log_retention_days
  freeform_tags      = local.tags

  configuration {
    compartment_id = local.compartment_id

    source {
      category    = each.value.category
      resource    = each.value.resource
      service     = each.value.service
      source_type = "OCISERVICE"
    }
  }
}

############################################
# Budget + alerts
############################################

resource "oci_budget_budget" "this" {
  count = var.budget_amount > 0 ? 1 : 0

  compartment_id = var.tenancy_ocid
  display_name   = "${var.name_prefix}-monthly-budget"
  description    = "Monthly budget for the ${var.compartment_name} compartment"
  amount         = var.budget_amount
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [local.compartment_id]
  freeform_tags  = local.tags
}

resource "oci_budget_alert_rule" "actual_80" {
  count = var.budget_amount > 0 && length(var.budget_alert_emails) > 0 ? 1 : 0

  budget_id      = oci_budget_budget.this[0].id
  display_name   = "actual-80-percent"
  type           = "ACTUAL"
  threshold      = 80
  threshold_type = "PERCENTAGE"
  recipients     = join(",", var.budget_alert_emails)
  message        = "Actual spend for ${var.compartment_name} has passed 80% of the monthly budget."
}

resource "oci_budget_alert_rule" "forecast_100" {
  count = var.budget_amount > 0 && length(var.budget_alert_emails) > 0 ? 1 : 0

  budget_id      = oci_budget_budget.this[0].id
  display_name   = "forecast-100-percent"
  type           = "FORECAST"
  threshold      = 100
  threshold_type = "PERCENTAGE"
  recipients     = join(",", var.budget_alert_emails)
  message        = "Forecast spend for ${var.compartment_name} will exceed the monthly budget."
}
