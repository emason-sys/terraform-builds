# Provisioning record: mobile application stack

Fill this in during the deployment (copy outputs, tick checks, note anything unexpected). It's the audit trail for
what was built, when and by whom. **Don't paste secrets** (DB password, private keys, tenancy OCIDs if this file is
shared outside the team).

| | |
|---|---|
| Date | |
| Performed by | Eric |
| Workstation | WSL (Ubuntu) on Windows |
| Git commit deployed | `git rev-parse --short HEAD` = |
| Terraform version | `terraform version` = |
| OCI provider version | from `.terraform.lock.hcl` = |

## Summary

| Item | Value |
|---|---|
| Compartment | `Mobile_Application` |
| Load balancer public IP | |
| App VM SSH IP | |
| App VM private IP | 10.70.0.42 |
| DB VM private IP / hostname | 10.70.0.74 / |
| Image | |
| App backend port | |
| Certificate | placeholder / OCID: |
| WAF mode | BLOCK / DETECTION |
| Developers onboarded | |

## 1. Prerequisites (runbook Phase 1)

- [ ] Tools checked (`terraform`, `oci`, `jq`)
- [ ] `Mobile_Application` found; parent = root / other:
- [ ] Cloud Guard enabled, reporting region:
- [ ] Admin key `~/.ssh/mobileapp_admin` created and in ssh-agent; fingerprint:
- [ ] Developer keys collected:

## 2. Remote state (Phase 2)

- [ ] Bucket `mobileapp-tfstate` created (versioned, private)
- [ ] `terraform init` OK

## 3. Variables (Phase 3)

Non-default values set (no secrets):

| Variable | Value |
|---|---|
| | |

## 4. Plan and apply (Phase 4)

- Plan summary: `Plan: __ to add, 0 to change, 0 to destroy`
- Apply start / end:
- Apply result: `Apply complete! Resources: __ added`

## 5. Verification (Phase 5)

| Check | Result |
|---|---|
| Admin SSH to app VM | |
| Admin SSH to DB VM via ProxyJump | |
| `cloud-init status` app / db | |
| ufw rules app / db | |
| sshd: no root, no passwords, AllowGroups sshusers | |
| fail2ban active (both) | |
| Data volume mounted on `/var/lib/postgresql` | |
| PostgreSQL: ssl on, listen private IP, scram-sha-256, checksums on | |
| App VM → DB with `sslmode=verify-full` | |
| Manual backup run and object listed in bucket | |
| nmap app SSH IP: only 22 | |
| nmap LB IP: only 80, 443 | |
| HTTP → HTTPS redirect (301) | |
| WAF blocks test SQLi (403) | |
| Console: Shielded, CMK on all volumes, backup policy assigned | |
| Cloud Guard target, logs, budget present | |
| Host key fingerprints recorded (below) | |

Host key fingerprints (ED25519):
- App VM:
- DB VM:

## 6. Developers (Phase 6)

| User | sudo (app) | DB VM login | DB sudo | Added on | Removed on |
|---|---|---|---|---|---|
| | | | | | |

## 7. Certificate (Phase 7)

| | |
|---|---|
| DNS name and A record | |
| Issuer (Sectigo / Let's Encrypt) | |
| Certificate OCID | |
| Expiry date / renewal reminder set | |

## 8. Incidents and resolutions

### Incident 1: <title>
- **Symptom:**
- **Cause:**
- **Resolution:**

## 9. Final resource inventory

`terraform state list | wc -l` = ; paste `terraform state list` here.

## 10. Next steps

- [ ] Developers confirm access
- [ ] App deployed and LB backend healthy
- [ ] Real certificate installed
- [ ] First scheduled backup verified (02:30)
- [ ] First restore test scheduled
