############################################
# Tenancy / provider
############################################
variable "tenancy_ocid" {
  description = "OCID of the OCI tenancy (Profile > Tenancy in the Console)."
  type        = string
}

variable "region" {
  description = "Region to deploy into. UK South (London) is uk-london-1."
  type        = string
  default     = "uk-london-1"
}

variable "home_region" {
  description = "Tenancy home region, used for IAM policies and dynamic groups. Leave empty if it is the same as var.region."
  type        = string
  default     = ""
}

variable "cloud_guard_reporting_region" {
  description = "Cloud Guard reporting region (Cloud Guard > Settings). Empty = home_region, or region if that is empty too."
  type        = string
  default     = "uk-london-1"
}

variable "oci_config_profile" {
  description = "Profile in ~/.oci/config used for authentication."
  type        = string
  default     = "DEFAULT"
}

variable "compartment_name" {
  description = "Name of the EXISTING compartment that will hold every resource. It is looked up, never created."
  type        = string
  default     = "Mobile_Application"
}

variable "parent_compartment_ocid" {
  description = "OCID of the compartment that contains compartment_name. Empty = the root compartment (tenancy)."
  type        = string
  default     = ""
}

variable "name_prefix" {
  description = "Prefix used for display names."
  type        = string
  default     = "mobileapp"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name_prefix))
    error_message = "name_prefix must be 2-21 chars: lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "freeform_tags" {
  description = "Extra freeform tags applied to every taggable resource."
  type        = map(string)
  default     = {}
}

############################################
# Network
############################################
variable "vcn_cidr" {
  description = "CIDR block of the dedicated VCN."
  type        = string
  default     = "10.70.0.0/24"
}

variable "lb_subnet_cidr" {
  description = "Public subnet for the load balancer."
  type        = string
  default     = "10.70.0.0/27"
}

variable "app_subnet_cidr" {
  description = "Public subnet for the app VM (its public IP is used for SSH only)."
  type        = string
  default     = "10.70.0.32/27"
}

variable "db_subnet_cidr" {
  description = "Private subnet for the PostgreSQL VM (no public IPs allowed)."
  type        = string
  default     = "10.70.0.64/27"
}

variable "ssh_allowed_cidrs" {
  description = "CIDRs allowed to reach SSH (TCP 22) on the app VM. Defaults to anywhere because Eric and the developers connect from changing IPs; fail2ban and key-only auth protect it. Tighten when stable ranges are known."
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.ssh_allowed_cidrs) > 0 && alltrue([for c in var.ssh_allowed_cidrs : can(cidrnetmask(c))])
    error_message = "ssh_allowed_cidrs must contain at least one valid IPv4 CIDR."
  }
}

variable "lb_allowed_cidrs" {
  description = "CIDRs allowed to reach the load balancer on 443 (and 80 for the HTTPS redirect)."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "app_backend_port" {
  description = "TCP port the application listens on inside the app VM. Only the load balancer can reach it."
  type        = number
  default     = 8080

  validation {
    condition     = var.app_backend_port >= 1024 && var.app_backend_port <= 65535 && var.app_backend_port != 5432
    error_message = "app_backend_port must be an unprivileged port (1024-65535) and not 5432."
  }
}

variable "egress_tcp_ports" {
  description = "Outbound TCP ports the VMs may use to reach the internet (DB VM via the NAT gateway). 80/443 cover apt, pip and most APIs."
  type        = list(number)
  default     = [80, 443]
}

############################################
# Compute (shared)
############################################
variable "availability_domain_number" {
  description = "Availability domain number (1-based). AD1 = 1."
  type        = number
  default     = 1
}

variable "instance_shape" {
  description = "Compute shape for both VMs."
  type        = string
  default     = "VM.Standard.E5.Flex"
}

variable "image_ocid" {
  description = "Optional image OCID override. When empty, the latest Canonical Ubuntu 24.04 platform image for the shape is used."
  type        = string
  default     = ""
}

variable "boot_volume_vpus_per_gb" {
  description = "Boot volume performance: 10 = Balanced, 20 = Higher Performance."
  type        = number
  default     = 10
}

variable "enable_shielded_instance" {
  description = "Enable Shielded Instance (Secure Boot, Measured Boot, vTPM) on both VMs."
  type        = bool
  default     = true
}

variable "admin_username" {
  description = "Admin login user created on both VMs by cloud-init. The default 'ubuntu' user is not created."
  type        = string
  default     = "mobadmin"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,30}$", var.admin_username)) && !contains(["root", "ubuntu", "opc", "postgres"], var.admin_username)
    error_message = "admin_username must be a valid Linux user name and not root, ubuntu, opc or postgres."
  }
}

variable "admin_ssh_public_keys" {
  description = "SSH public keys for admin_username (Eric). Supply via terraform.tfvars, never commit it."
  type        = list(string)

  validation {
    condition     = length(var.admin_ssh_public_keys) > 0 && alltrue([for k in var.admin_ssh_public_keys : can(regex("^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) ", trimspace(k)))])
    error_message = "Provide at least one OpenSSH public key (ssh-ed25519 recommended)."
  }
}

variable "timezone" {
  description = "Timezone configured on the VMs."
  type        = string
  default     = "Europe/London"
}

variable "auto_reboot_after_upgrades" {
  description = "Allow unattended-upgrades to reboot automatically when a patch (e.g. kernel) requires it."
  type        = bool
  default     = true
}

variable "app_auto_reboot_time" {
  description = "Local time for automatic reboots of the app VM (HH:MM)."
  type        = string
  default     = "04:00"
}

variable "db_auto_reboot_time" {
  description = "Local time for automatic reboots of the DB VM (HH:MM). Kept apart from the app VM and after the backup."
  type        = string
  default     = "04:30"
}

############################################
# Developers
############################################
variable "developers" {
  description = <<-EOT
    Developer accounts, keyed by Linux user name. Each developer gets their own
    account and key(s) on the app VM. db_access also creates the account on the
    DB VM (reached by ProxyJump through the app VM). sudo / db_sudo grant
    passwordless sudo on that VM. Removing a developer LOCKS the account (home
    directory is kept). Synced on every apply that changes this map.
  EOT
  type = map(object({
    ssh_public_keys = list(string)
    sudo            = optional(bool, false)
    db_access       = optional(bool, false)
    db_sudo         = optional(bool, false)
  }))
  default = {}

  validation {
    condition = alltrue([
      for name, d in var.developers :
      can(regex("^[a-z][a-z0-9_-]{1,30}$", name)) && !contains(["root", "ubuntu", "opc", "postgres", "admin"], name)
    ])
    error_message = "Developer names must be lowercase Linux user names (2-31 chars, start with a letter) and not a reserved name."
  }

  validation {
    condition = alltrue(flatten([
      for d in values(var.developers) : [
        for k in d.ssh_public_keys : can(regex("^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) ", trimspace(k)))
      ]
    ]))
    error_message = "Every developer key must be an OpenSSH public key (ssh-ed25519 recommended)."
  }
}

variable "manage_developers" {
  description = "Sync the developers map onto the VMs over SSH on apply (needs your admin key in ssh-agent or provisioner_private_key_path). Set false to manage accounts by hand."
  type        = bool
  default     = true
}

variable "provisioner_private_key_path" {
  description = "Path to the admin PRIVATE key used to sync developer accounts. Empty = use ssh-agent (recommended for passphrase-protected keys)."
  type        = string
  default     = ""
}

############################################
# App VM
############################################
variable "app_hostname" {
  description = "Hostname / DNS label of the app VM."
  type        = string
  default     = "mobapp01"
}

variable "app_ocpus" {
  description = "OCPUs for the app VM."
  type        = number
  default     = 2
}

variable "app_memory_gbs" {
  description = "Memory (GB) for the app VM."
  type        = number
  default     = 8
}

variable "app_boot_volume_size_gbs" {
  description = "Boot volume size (GB) for the app VM."
  type        = number
  default     = 50
}

############################################
# Database VM
############################################
variable "db_hostname" {
  description = "Hostname / DNS label of the PostgreSQL VM."
  type        = string
  default     = "mobdb01"
}

variable "db_ocpus" {
  description = "OCPUs for the DB VM."
  type        = number
  default     = 2
}

variable "db_memory_gbs" {
  description = "Memory (GB) for the DB VM."
  type        = number
  default     = 8
}

variable "db_boot_volume_size_gbs" {
  description = "Boot volume size (GB) for the DB VM."
  type        = number
  default     = 50
}

variable "db_data_volume_size_gbs" {
  description = "Size (GB) of the separate block volume that holds the PostgreSQL data directory."
  type        = number
  default     = 100

  validation {
    condition     = var.db_data_volume_size_gbs >= 50
    error_message = "The minimum block volume size is 50 GB."
  }
}

variable "db_data_volume_vpus_per_gb" {
  description = "Data volume performance: 10 = Balanced, 20 = Higher Performance."
  type        = number
  default     = 10
}

variable "db_name" {
  description = "Application database created on first boot."
  type        = string
  default     = "mobileapp"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_]{0,62}$", var.db_name))
    error_message = "db_name must be a lowercase PostgreSQL identifier."
  }
}

variable "db_app_user" {
  description = "Application database role created on first boot. Its password is generated ON the DB VM and never enters Terraform state."
  type        = string
  default     = "mobileapp"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_]{0,62}$", var.db_app_user)) && var.db_app_user != "postgres"
    error_message = "db_app_user must be a lowercase PostgreSQL identifier and not postgres."
  }
}

variable "db_backup_time" {
  description = "Daily local time (HH:MM) for the pg_dump backup to Object Storage."
  type        = string
  default     = "02:30"
}

variable "db_backup_retention_days" {
  description = "Days to keep pg_dump backups in the backup bucket before Object Storage deletes them."
  type        = number
  default     = 30
}

variable "enable_volume_backups" {
  description = "Also take daily block-volume backups (crash-consistent snapshots) of the DB data volume and both boot volumes."
  type        = bool
  default     = true
}

variable "volume_backup_retention_days" {
  description = "Retention of the daily volume backups, in days."
  type        = number
  default     = 7
}

############################################
# Load balancer and TLS
############################################
variable "lb_min_bandwidth_mbps" {
  description = "Flexible load balancer minimum bandwidth (Mbps). 10/10 is covered by the Always Free allowance for one LB."
  type        = number
  default     = 10
}

variable "lb_max_bandwidth_mbps" {
  description = "Flexible load balancer maximum bandwidth (Mbps)."
  type        = number
  default     = 10
}

variable "lb_certificate_ids" {
  description = "OCIDs of certificates in the OCI Certificates service (e.g. the imported Sectigo / Let's Encrypt wildcard). Empty = a self-signed placeholder certificate is used until the real one is imported."
  type        = list(string)
  default     = []
}

variable "lb_placeholder_common_name" {
  description = "Common name of the self-signed placeholder certificate."
  type        = string
  default     = "placeholder.invalid"
}

variable "lb_listener_protocol" {
  description = "HTTPS listener protocol. HTTP2 also serves HTTP/1.1 clients."
  type        = string
  default     = "HTTP2"

  validation {
    condition     = contains(["HTTP", "HTTP2"], var.lb_listener_protocol)
    error_message = "lb_listener_protocol must be HTTP or HTTP2."
  }
}

variable "lb_cipher_suite_name" {
  description = "Predefined cipher suite for the HTTPS listener (TLS 1.2 and 1.3 only)."
  type        = string
  default     = "oci-default-http2-tls-12-13-ssl-cipher-suite-v1"
}

variable "lb_enable_http_redirect" {
  description = "Open port 80 on the load balancer only to redirect to HTTPS (301)."
  type        = bool
  default     = true
}

variable "lb_health_check_protocol" {
  description = "Backend health check: TCP (port open) or HTTP (needs lb_health_check_path to return 200)."
  type        = string
  default     = "TCP"

  validation {
    condition     = contains(["TCP", "HTTP"], var.lb_health_check_protocol)
    error_message = "lb_health_check_protocol must be TCP or HTTP."
  }
}

variable "lb_health_check_path" {
  description = "Path used when lb_health_check_protocol = HTTP."
  type        = string
  default     = "/health"
}

variable "lb_delete_protection" {
  description = "Enable load balancer delete protection (must be turned off before terraform destroy)."
  type        = bool
  default     = true
}

############################################
# WAF
############################################
variable "enable_waf" {
  description = "Attach an OCI Web Application Firewall to the load balancer."
  type        = bool
  default     = true
}

variable "waf_mode" {
  description = "BLOCK = matching requests get a 403. DETECTION = matches are only logged (use while tuning false positives)."
  type        = string
  default     = "BLOCK"

  validation {
    condition     = contains(["BLOCK", "DETECTION"], var.waf_mode)
    error_message = "waf_mode must be BLOCK or DETECTION."
  }
}

variable "waf_protection_group_tag" {
  description = "Group tag used to select OCI-managed protection capabilities (latest versions)."
  type        = string
  default     = "Recommended"
}

variable "waf_body_inspection_limit_bytes" {
  description = "Request body bytes inspected by the WAF (tenancy maximum 8192)."
  type        = number
  default     = 8192
}

variable "waf_rate_limit_requests" {
  description = "Requests allowed per client IP per waf_rate_limit_period_seconds before a 429. 0 disables rate limiting."
  type        = number
  default     = 600
}

variable "waf_rate_limit_period_seconds" {
  description = "Rate limiting window in seconds."
  type        = number
  default     = 60
}

variable "waf_rate_limit_block_seconds" {
  description = "How long a client stays blocked after hitting the rate limit."
  type        = number
  default     = 300
}

############################################
# Encryption
############################################
variable "kms_key_protection_mode" {
  description = "Vault key protection mode: HSM (recommended) or SOFTWARE."
  type        = string
  default     = "HSM"

  validation {
    condition     = contains(["HSM", "SOFTWARE"], var.kms_key_protection_mode)
    error_message = "kms_key_protection_mode must be HSM or SOFTWARE."
  }
}

############################################
# Security services / monitoring
############################################
variable "create_cloud_guard_target" {
  description = "Create a Cloud Guard target for the compartment. Cloud Guard must already be enabled in the tenancy."
  type        = bool
  default     = true
}

variable "enable_vulnerability_scanning" {
  description = "Create a host scan recipe and target for the compartment."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Enable VCN flow logs on all three subnets."
  type        = bool
  default     = true
}

variable "enable_lb_waf_logs" {
  description = "Enable load balancer access/error logs and WAF logs."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "Retention for service logs, in days (multiple of 30, max 180)."
  type        = number
  default     = 90

  validation {
    condition     = var.log_retention_days % 30 == 0 && var.log_retention_days >= 30 && var.log_retention_days <= 180
    error_message = "log_retention_days must be 30, 60, 90, 120, 150 or 180."
  }
}

variable "budget_amount" {
  description = "Monthly budget for the compartment, in the tenancy's billing currency. Set 0 to skip creating a budget."
  type        = number
  default     = 175
}

variable "budget_alert_emails" {
  description = "Email addresses notified by budget alerts. Empty = budget without alert rules."
  type        = list(string)
  default     = []
}
