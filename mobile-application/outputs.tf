output "compartment_id" {
  description = "OCID of the Mobile_Application compartment."
  value       = local.compartment_id
}

output "lb_public_ip" {
  description = "Reserved public IP of the load balancer. Point the app's DNS record (A record) here."
  value       = oci_core_public_ip.lb.ip_address
}

output "app_ssh_ip" {
  description = "Reserved public IP of the app VM, used for SSH only."
  value       = oci_core_public_ip.app.ip_address
}

output "app_private_ip" {
  description = "Private IP of the app VM (load balancer backend)."
  value       = local.app_private_ip
}

output "db_private_ip" {
  description = "Private IP of the PostgreSQL VM (no public IP)."
  value       = local.db_private_ip
}

output "db_hostname" {
  description = "Private DNS name of the PostgreSQL VM (matches its TLS certificate)."
  value       = local.db_fqdn
}

output "admin_ssh_command" {
  description = "SSH command for the admin user on the app VM."
  value       = "ssh ${var.admin_username}@${oci_core_public_ip.app.ip_address}"
}

output "admin_db_ssh_command" {
  description = "SSH command for the admin user on the DB VM (ProxyJump through the app VM)."
  value       = "ssh -J ${var.admin_username}@${oci_core_public_ip.app.ip_address} ${var.admin_username}@${local.db_private_ip}"
}

output "developer_ssh_config" {
  description = "~/.ssh/config block to send to each developer (replace <your-user> and the key path)."
  value       = <<-EOT
    Host mobileapp-app
        HostName ${oci_core_public_ip.app.ip_address}
        User <your-user>
        IdentityFile ~/.ssh/mobileapp_ed25519
        IdentitiesOnly yes

    Host mobileapp-db
        HostName ${local.db_private_ip}
        User <your-user>
        IdentityFile ~/.ssh/mobileapp_ed25519
        IdentitiesOnly yes
        ProxyJump mobileapp-app
  EOT
}

output "app_backend_port" {
  description = "Port the application must listen on, on the app VM."
  value       = var.app_backend_port
}

output "lb_certificate_mode" {
  description = "Which certificate the HTTPS listener serves."
  value       = local.use_placeholder_cert ? "self-signed placeholder (import the real certificate, see runbook Phase 7)" : "OCI Certificates service: ${join(", ", var.lb_certificate_ids)}"
}

output "db_backup_bucket" {
  description = "Object Storage bucket holding the daily pg_dump backups."
  value       = oci_objectstorage_bucket.db_backups.name
}

output "waf_id" {
  description = "OCID of the web application firewall."
  value       = var.enable_waf ? oci_waf_web_app_firewall.this[0].id : null
}

output "data_kms_key_id" {
  description = "OCID of the customer-managed key for volumes and the backup bucket."
  value       = oci_kms_key.data.id
}

output "object_storage_namespace" {
  description = "Tenancy Object Storage namespace (needed for backend.hcl)."
  value       = data.oci_objectstorage_namespace.ns.namespace
}

output "image_id" {
  description = "Image OCID the VMs were launched from."
  value       = local.image_id
}
