# Mobile application on OCI (Terraform)

Infrastructure for the mobile application backend that replaces the current Windows VM. It follows the OCI
Well-Architected Framework (security, reliability, cost, operations): nothing on the app VM is published to the
internet except key-only SSH, web traffic enters through a load balancer with a WAF, and the database has no public
IP at all.

| | |
|---|---|
| Region / AD | `uk-london-1` (UK South, London), AD1 |
| Compartment | `Mobile_Application` (existing, looked up by name, never created) |
| State | OCI Object Storage bucket `mobileapp-tfstate`, key `mobile-application/terraform.tfstate` |
| OS | Ubuntu 24.04 LTS on both VMs |
| Admin user | `mobadmin` on both VMs (the default `ubuntu` user is never created) |

## Architecture

```
                     Internet
          ┌─────────────┴──────────────────────────────┐
          │ 443 (80 → 301 to 443)                       │ 22 (key-only, fail2ban)
┌─────────▼──────────────────────┐           ┌──────────▼─────────────────────────┐
│ LB subnet 10.70.0.0/27 (public)│           │ App subnet 10.70.0.32/27 (public)  │
│ Flexible LB 10 Mbps            │  app port │ App VM  10.70.0.42                 │
│ + OCI WAF (OWASP rules, rate   ├──────────►│ E5.Flex 2 OCPU / 8 GB, 50 GB boot  │
│   limit), TLS 1.2/1.3          │  (8080)   │ reserved public IP = SSH only      │
│ reserved public IP (DNS)       │           │ no 443 on the VM                   │
└────────────────────────────────┘           └──────────┬─────────────────────────┘
                                                        │ 5432 (TLS) and 22 (ProxyJump)
                                             ┌──────────▼─────────────────────────┐
                                             │ DB subnet 10.70.0.64/27 (PRIVATE)  │
                                             │ PostgreSQL 16 VM  10.70.0.74       │
                                             │ E5.Flex 2 OCPU / 8 GB, 50 GB boot  │
                                             │ + 100 GB data volume (CMK)         │
                                             │ NAT gw (patches), service gw (OCI) │
                                             └──────────┬─────────────────────────┘
                                                        │ daily pg_dump (instance principal)
                                                        ▼
                                     Object Storage bucket mobileapp-db-backups (CMK, auto-expiry)
```

### Security controls

| Area | Control |
|---|---|
| Edge | Public flexible LB only on 443 (80 just redirects). OCI WAF with the latest OCI-managed "Recommended" protection rules, body inspection and per-client rate limiting. TLS 1.2/1.3 only. |
| App VM | Web port reachable **only from the LB NSG** (and ufw allows it only from the LB subnet). SSH open to the internet because IPs change, but key-only, no root, `AllowGroups sshusers`, fail2ban with escalating bans, modern ciphers only. SSH forwarding limited to the DB VM and the app's own port. |
| DB VM | Private subnet that forbids public IPs. 5432 and 22 accepted **only from the app NSG**. PostgreSQL listens on the private IP only, TLS required (`hostssl`), `scram-sha-256`, everything else `reject`. App DB password is generated on the VM and **never enters Terraform state**. |
| Access | One Linux account per developer, key-only, synced from the `developers` map. Removing a developer locks the account immediately. Developers get no OCI Console or API access. |
| Encryption | One HSM-protected customer-managed key (Vault) encrypts both boot volumes, the DB data volume and the backup bucket. In-transit encryption between the VMs and their volumes. |
| Instances | Shielded instances (Secure Boot, Measured Boot, vTPM), IMDSv2 only, Oracle Cloud Agent run-command disabled. |
| Host | ufw (default deny), unattended security upgrades with scheduled reboots, auditd rules, sysctl hardening, chrony on OCI NTP. |
| Backups | Daily `pg_dump` to Object Storage (the VM can create objects but cannot read, overwrite or delete them) plus daily block-volume backups of all three volumes. |
| Detection | Cloud Guard target, weekly Vulnerability Scanning (CVE + CIS + ports), VCN flow logs on all subnets, LB access/error logs, WAF logs, budget alerts. |
| Change safety | `prevent_destroy` on the vault, key, reserved IPs, DB data volume and backup bucket. LB delete protection. VMs ignore image and cloud-init changes, so they're never rebuilt by accident. |

## Files

| File | Purpose |
|---|---|
| `main.tf` | Lookups (compartment, AD, image, namespace, Oracle Services Network) and shared locals |
| `network.tf` | VCN, IGW, NAT and service gateways, three subnets, route tables, NSGs |
| `loadbalancer.tf` | Reserved LB IP, flexible LB, placeholder certificate, backend set, HTTPS and redirect listeners |
| `waf.tf` | WAF policy (protection rules, rate limit) and its attachment to the LB |
| `compute-app.tf` / `compute-db.tf` | The two VMs, DB data volume, app reserved SSH IP |
| `developers.tf` | Syncs developer accounts onto the VMs over SSH on apply |
| `storage.tf` | Backup bucket with lifecycle expiry, block-volume backup policy |
| `kms.tf` / `iam.tf` | Vault + key, service policies, DB dynamic group and its upload-only policy |
| `security.tf` | Cloud Guard, Vulnerability Scanning, logs, budget |
| `cloud-init/cloud-init.yaml.tftpl` | First-boot hardening for both VMs (role `app` or `db`) |
| `files/` | Scripts installed on the VMs: `sync-developers.sh`, `setup-postgres.sh`, `pg-backup.sh` |
| `scripts/bootstrap-state-bucket.sh` | One-time creation of the state bucket and `backend.hcl` |

## Documentation

- [docs/DEPLOYMENT_RUNBOOK.md](docs/DEPLOYMENT_RUNBOOK.md): step by step from prerequisites to apply, verification,
  adding developers, installing the real certificate, operations, troubleshooting and teardown.
- [docs/DEVELOPER_ACCESS_GUIDE.md](docs/DEVELOPER_ACCESS_GUIDE.md): **share this with the developers.** How to create a
  key, the SSH config with ProxyJump, connecting to PostgreSQL, deploying behind the load balancer, and the rules.
- [docs/COST_ESTIMATE.md](docs/COST_ESTIMATE.md): monthly cost breakdown.
- [docs/PROVISIONING_RECORD.md](docs/PROVISIONING_RECORD.md): template to record the actual deployment.

## Quick start

```bash
cd mobile-application
./scripts/bootstrap-state-bucket.sh            # once: creates mobileapp-tfstate and backend.hcl
terraform init -backend-config=backend.hcl
cp terraform.tfvars.example terraform.tfvars   # fill in tenancy, your key, developers
ssh-add ~/.ssh/mobileapp_admin                 # admin key used to sync developer accounts
terraform plan -out tfplan
terraform apply tfplan
```

Read the runbook before the first apply: Cloud Guard must be enabled, and a few values must come from your tenancy.
