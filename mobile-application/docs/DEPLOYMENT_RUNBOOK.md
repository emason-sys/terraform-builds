# Deployment runbook: mobile application on OCI

This runbook takes you from a clean checkout to a running stack (load balancer + WAF, app VM, PostgreSQL VM), then
covers onboarding developers, installing the real TLS certificate, day-2 operations, troubleshooting and teardown.
Each step says **what** it does, **why**, the **exact command**, the **expected result**, and **what to do if it fails**.

| | |
|---|---|
| Region | `uk-london-1`, availability domain 1 |
| Compartment | `Mobile_Application` (existing; Terraform looks it up and never creates it) |
| State | Bucket `mobileapp-tfstate`, key `mobile-application/terraform.tfstate` (separate from the FusionMedia state) |
| Admin user on both VMs | `mobadmin` |
| Where you run it | WSL (Ubuntu) on your Windows laptop. Keep the repo in your Linux home (`~/`), not under `/mnt/c`. |
| Time needed | ~45 minutes the first time, plus ~10 minutes of first boot |

Lines starting with `$` are what you type. The rest is what you should see (shortened where it says `...`).

---

## Phase 1: Prerequisites

You already have most of this from the FusionMedia build (Terraform 1.12+, OCI CLI, jq, `~/.oci/config` DEFAULT
profile). Check rather than reinstall.

### 1.1 Tools

```bash
terraform version        # 1.12.x or newer
oci --version            # 3.x
jq --version
ssh -V
```
**If anything is missing:** see Phase 1 of the FusionMedia runbook (same commands). Don't regenerate
`~/.oci/oci_api_key.pem`: it's shared with your other work.

### 1.2 OCI access check

```bash
$ oci iam compartment list --compartment-id-in-subtree true --all \
    --query "data[?name=='Mobile_Application'].{id:id,parent:\"compartment-id\",state:\"lifecycle-state\"}" --output table
```
**Expected:** one ACTIVE row. Note the `parent` value:
- If it equals your tenancy OCID, nothing to do (the default).
- Otherwise set `parent_compartment_ocid = "<parent>"` in `terraform.tfvars` (Phase 3), and pass the same name to the
  bootstrap script only after checking it finds the compartment (it searches under the root).

**If it fails:** `NotAuthorizedOrNotFound` means your user can't inspect compartments. You need Administrators, or the
least-privilege policy from FusionMedia runbook step 1.5 with `fusionmedia` replaced by `Mobile_Application`, **plus**
`Allow group <yourgroup> to manage dynamic-groups in tenancy` (this stack creates one dynamic group for backups).

### 1.3 Cloud Guard

Cloud Guard is already enabled in the tenancy (FusionMedia build) with reporting region `uk-london-1`, which is the
default of `cloud_guard_reporting_region`. Nothing to do. Check with:
```bash
oci cloud-guard configuration get --compartment-id <TENANCY_OCID>
```
`"reporting-region": "uk-london-1"` and `"status": "ENABLED"`.

### 1.4 Your admin SSH key

Use a **separate key** for this stack:
```bash
ssh-keygen -t ed25519 -a 100 -C "eric-mobileapp-admin" -f ~/.ssh/mobileapp_admin
```
Use a passphrase. Load it into the agent for the session (Terraform uses the agent to create developer accounts):
```bash
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/mobileapp_admin
ssh-add -l          # shows the key's fingerprint
```
**Why the agent:** after the VMs boot, Terraform logs in as `mobadmin` to create the developer accounts. It reads the key
from the agent, so the private key never appears in Terraform files or state.

### 1.5 Collect the developers' public keys

Send each developer [DEVELOPER_ACCESS_GUIDE.md](DEVELOPER_ACCESS_GUIDE.md) sections 1 and 2. Collect from each:
user name, public key (one `ssh-ed25519 ...` line), and whether they need sudo / DB server login. You can also start
with an empty `developers` map and add people later (Phase 6).

### 1.6 Get the code

```bash
cd ~
git clone https://github.com/emason-sys/terraform-builds.git
cd terraform-builds/mobile-application
```

---

## Phase 2: Remote state

### 2.1 Create the state bucket

**What:** creates a private, versioned bucket `mobileapp-tfstate` in `Mobile_Application` and writes `backend.hcl`.
**Why:** state is kept off your laptop, versioned (so a bad write can be rolled back) and separate from FusionMedia.

```bash
$ ./scripts/bootstrap-state-bucket.sh
Creating private, versioned bucket mobileapp-tfstate in Mobile_Application (uk-london-1)...
Wrote backend.hcl (git-ignored).
Namespace : abcd1234efgh
Bucket    : mobileapp-tfstate
Next      : terraform init -backend-config=backend.hcl
```
Arguments, if you need other values: `./scripts/bootstrap-state-bucket.sh [compartment] [bucket] [region] [profile]`.

**If it fails:** `Compartment 'Mobile_Application' not found under the root compartment` means it's nested (see 1.2).
Create the bucket in the Console (Object Storage > Create bucket, versioning on, in `Mobile_Application`) and copy
`backend.hcl.example` to `backend.hcl` with your namespace.

### 2.2 Initialise

```bash
$ terraform init -backend-config=backend.hcl
...
Terraform has been successfully initialized!
```
This creates `.terraform.lock.hcl`, pinning provider versions on your machine. It's git-ignored in this repo so that a
lock file from another machine never conflicts with yours (the FusionMedia incident). Keep your local copy.

**If it fails:** `Unsupported backend type "oci"` means Terraform is older than 1.12. A `401`/`404` on the bucket
means a typo in `namespace` or the wrong profile.

---

## Phase 3: Variables

```bash
cp terraform.tfvars.example terraform.tfvars
nano terraform.tfvars
```

| Variable | Set to |
|---|---|
| `tenancy_ocid` | Your tenancy OCID |
| `admin_ssh_public_keys` | Contents of `~/.ssh/mobileapp_admin.pub` |
| `developers` | One entry per developer (see the example in the file). Can be `{}` for the first apply. |
| `app_backend_port` | The port the app will listen on. Ask the developers; 8080 if unsure. |
| `budget_alert_emails` | Your email |
| `parent_compartment_ocid` | Only if `Mobile_Application` isn't directly under root |

Everything else has secure defaults. Look through `variables.tf` for the full list (sizes, WAF mode, backup times,
retention).

`terraform.tfvars` holds your tenancy OCID and everyone's public keys. It's git-ignored; never commit it.

---

## Phase 4: Plan and apply

### 4.1 Validate

```bash
$ terraform fmt -check && terraform validate
Success! The configuration is valid.
```

### 4.2 Plan

```bash
$ terraform plan -out tfplan
...
Plan: ~55 to add, 0 to change, 0 to destroy.
```
**Review:** check that:
- every resource is in `Mobile_Application` (no new compartment);
- `oci_core_instance.db` has no public IP (`assign_public_ip = "false"`) and is in `mobileapp-db-subnet`;
- there's **no** NSG rule opening 443 or the app port on `mobileapp-app-nsg` to `0.0.0.0/0`;
- `oci_identity_policy.*` statements only mention this compartment.

**If it fails:**
| Error | Fix |
|---|---|
| `Expected exactly one ACTIVE compartment named 'Mobile_Application'` | Check spelling/case, or set `parent_compartment_ocid`. |
| `No WAF protection capabilities matched group tag 'Recommended'` | Run `oci waf protection-capability-group-tag list --compartment-id <COMPARTMENT_OCID>`, pick a listed tag, set `waf_protection_group_tag`. |
| `Invalid index` on `data.oci_core_images.ubuntu_2404` | No Ubuntu 24.04 image visible for the shape. Set `image_ocid` (Console > Compute > Images > Canonical Ubuntu 24.04). |

### 4.3 Apply

```bash
$ terraform apply tfplan
...
terraform_data.developers_app[0]: Still creating... [3m0s elapsed]
...
Apply complete! Resources: ~55 added, 0 changed, 0 destroyed.

Outputs:
admin_db_ssh_command = "ssh -J mobadmin@<APP_SSH_IP> mobadmin@10.70.0.74"
admin_ssh_command    = "ssh mobadmin@<APP_SSH_IP>"
app_ssh_ip           = "<APP_SSH_IP>"
db_private_ip        = "10.70.0.74"
lb_public_ip         = "<LB_IP>"
lb_certificate_mode  = "self-signed placeholder ..."
...
```
Takes 15-25 minutes. The longest parts are the 60-second IAM wait, the load balancer, and the developer sync, which
waits for each VM's first boot (`cloud-init status --wait`) before creating accounts.

**If the apply stops part-way:** fix the cause and run `terraform plan -out tfplan && terraform apply tfplan` again.
Terraform resumes from the recorded state.

**If you see `Error saving state ... connection reset`:** Terraform wrote `errored.tfstate`. **Before anything else**:
```bash
terraform state push errored.tfstate
terraform plan        # should show no unexpected changes
rm errored.tfstate
```
(Same recovery as FusionMedia incident 2.)

**If `terraform_data.developers_*` times out:** your admin key isn't in the agent (`ssh-add -l`), or first boot is still
running. Run `ssh-add ~/.ssh/mobileapp_admin`, wait 5 minutes and apply again: only the sync re-runs.

### 4.4 Record the outputs

```bash
terraform output
```
Copy them into [PROVISIONING_RECORD.md](PROVISIONING_RECORD.md).

---

## Phase 5: Verification

### 5.1 Admin SSH to both VMs

```bash
$ ssh -i ~/.ssh/mobileapp_admin mobadmin@<APP_SSH_IP>
Authorised access only. Activity on this system is logged and monitored.
mobadmin@mobapp01:~$ exit

$ ssh -J mobadmin@<APP_SSH_IP> mobadmin@10.70.0.74
mobadmin@mobdb01:~$
```
Add the same two hosts to your own `~/.ssh/config` (copy `terraform output developer_ssh_config`, with `User mobadmin`
and `IdentityFile ~/.ssh/mobileapp_admin`).

### 5.2 First-boot status (both VMs)

```bash
sudo cloud-init status --long          # status: done
sudo ufw status verbose                 # app: 22 LIMIT, 8080 from 10.70.0.0/27 | db: 22 and 5432 from 10.70.0.32/27
sudo sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication|allowgroups|allowtcpforwarding|permitopen)'
sudo fail2ban-client status sshd
```
On the DB VM additionally:
```bash
findmnt /var/lib/postgresql                              # LABEL=pgdata ext4
sudo -u postgres psql -c "show ssl" -c "show listen_addresses" -c "show password_encryption"
#  on | localhost,10.70.0.74 | scram-sha-256
sudo -u postgres psql -c "show data_checksums"           # on
systemctl list-timers pg-backup.timer                    # next run 02:30
sudo cat /var/log/cloud-init-output.log | grep -E 'setup-postgres|ERROR'
```

**A reboot:** first boot installs all updates. If `/var/run/reboot-required` exists, either reboot now
(`sudo reboot`, DB first, then app) or let the scheduled automatic reboot do it at 04:30 / 04:00.

### 5.3 Database credentials and certificate

The application password was generated on the DB VM. Read it there (never paste it into chat or tickets):
```bash
ssh -J mobadmin@<APP_SSH_IP> mobadmin@10.70.0.74 'sudo cat /root/db-app-credentials'
```
Copy the DB server certificate to the app VM, so the app can use `sslmode=verify-full`:
```bash
ssh -J mobadmin@<APP_SSH_IP> mobadmin@10.70.0.74 'cat /etc/mobileapp/db-server-ca.crt' \
  | ssh mobadmin@<APP_SSH_IP> 'sudo install -D -m 644 /dev/stdin /etc/mobileapp/db-server-ca.crt'
```
Test from the app VM:
```bash
psql "host=mobdb01.db.mobileapp.oraclevcn.com dbname=mobileapp user=mobileapp sslmode=verify-full sslrootcert=/etc/mobileapp/db-server-ca.crt" -c "select version()"
```
Hand the password to the developer responsible for deployment through a secure channel (a password manager share),
or put it on the app VM yourself in a root-owned `chmod 600` environment file the service reads.

### 5.4 Run a backup now (don't wait for 02:30)

```bash
ssh -J mobadmin@<APP_SSH_IP> mobadmin@10.70.0.74 'sudo systemctl start pg-backup.service; sudo journalctl -u pg-backup -n 20 --no-pager'
# ... [pg-backup] backup mobdb01/2026...Z complete (1 database(s))
oci os object list -bn mobileapp-db-backups --prefix mobdb01/ --query 'data[].name' --output table
```
**If it fails with `NotAuthorizedOrNotFound`:** the dynamic group policy can take a few minutes to apply after the
first apply. Retry after 5 minutes. If it still fails, see Troubleshooting.

### 5.5 External checks (from your laptop)

```bash
nmap -Pn -p 22,80,443,5432,8080 <APP_SSH_IP>     # only 22 open
nmap -Pn -p 22,80,443,5432,8080 <LB_IP>          # only 80 and 443 open
curl -kI http://<LB_IP>/                         # 301 -> https
curl -kI https://<LB_IP>/                        # 502 until the app is deployed (expected)
curl -k "https://<LB_IP>/?id=1%27%20OR%20%271%27=%271"   # 403 {"error":"request blocked"} (WAF works)
```
The DB VM has no public address, so there's nothing to scan.

### 5.6 Console checks

| Where | Expect |
|---|---|
| Networking > Load balancers > mobileapp-lb | Active, backend set health Critical until the app runs (then OK) |
| Identity & Security > Web application firewall > mobileapp-waf | Active, attached to mobileapp-lb |
| Compute > Instances | Both Running, Shielded, Oracle Cloud Agent plugins: Vulnerability Scanning Running |
| Block Storage > Block volumes > mobileapp-db-data | Attached, encryption: customer-managed key, backup policy assigned |
| Cloud Guard > Targets | mobileapp-cloud-guard-target |
| Observability > Logging > Logs | flow logs for 3 subnets, lb-access, lb-error, waf |
| Billing > Budgets | mobileapp-monthly-budget |

### 5.7 Host key fingerprints for developers

Developers should verify the host keys on first connect. Get them:
```bash
ssh mobadmin@<APP_SSH_IP> 'for f in /etc/ssh/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ecdsa_key.pub; do ssh-keygen -lf $f; done'
ssh -J mobadmin@<APP_SSH_IP> mobadmin@10.70.0.74 'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub'
```
Send them along with the access details in Phase 6.

---

## Phase 6: Onboard developers

### 6.1 Add (or change) developers

Edit the `developers` map in `terraform.tfvars`:
```hcl
developers = {
  "jsmith" = {
    ssh_public_keys = ["ssh-ed25519 AAAA... jsmith@laptop"]
    sudo            = true    # sudo on the app VM
    db_access       = false   # no DB VM login (DB itself is reachable from the app VM)
  }
  "akhan" = {
    ssh_public_keys = ["ssh-ed25519 AAAA... akhan@laptop"]
    db_access       = true
    db_sudo         = false
  }
}
```
Then:
```bash
ssh-add -l || ssh-add ~/.ssh/mobileapp_admin
terraform plan -out tfplan      # shows terraform_data.developers_* "must be replaced" and nothing else
terraform apply tfplan
```
**Why only those resources change:** the VMs ignore cloud-init changes, so adding people never rebuilds a server. The
sync script creates accounts, writes `authorized_keys`, sets sudo, and leaves everything else alone.

**Grant sparingly:** `sudo` on the app VM lets someone change the firewall and SSH config. Prefer giving one or two
developers sudo for deployment. Give DB VM logins (`db_access`) only to whoever administers PostgreSQL. Everyone else
reaches the database from the app VM or through a tunnel.

### 6.2 Send developers their details

Send each developer:
- [DEVELOPER_ACCESS_GUIDE.md](DEVELOPER_ACCESS_GUIDE.md), with the placeholders filled in:
  `<APP_SSH_IP>` = `terraform output -raw app_ssh_ip`, `<DB_PRIVATE_IP>` = `10.70.0.74`,
  `<DB_HOSTNAME>` = `terraform output -raw db_hostname`, `<APP_PORT>` = your `app_backend_port`,
  `<APP_DOMAIN>` = the app's DNS name (or the LB IP until DNS exists);
- their user name;
- the host key fingerprints (5.7);
- the DB password, only to whoever deploys the app, through a password manager.

### 6.3 Remove a developer

Delete their entry from `developers` and apply. Their account is **locked immediately**: keys emptied, login shell
removed, sudo removed, running sessions killed. The home directory is kept so you can review or archive it. To delete
it completely later: `sudo userdel -r <name>` on each VM.

**Emergency (key leaked, no time for Terraform):**
```bash
ssh mobadmin@<APP_SSH_IP> 'sudo usermod -L -e 1 -s /usr/sbin/nologin <name>; sudo truncate -s0 /home/<name>/.ssh/authorized_keys; sudo pkill -KILL -u <name>'
```
Repeat on the DB VM if they had `db_access`, then remove them from `terraform.tfvars` and apply.

---

## Phase 7: Install the real TLS certificate (after developers have access)

Until now the load balancer serves a **self-signed placeholder**, so browsers and the mobile app will show certificate
errors. That's expected until this phase.

### 7.1 Point DNS at the load balancer

Create an `A` record for the app's host name (for example `api.example.com`) pointing to `terraform output -raw lb_public_ip`.
The LB IP is reserved: it never changes, even if the LB is rebuilt.

### 7.2 Get the certificate

**Option A: Sectigo wildcard (`*.example.com`), recommended here.** One-year validity, so renewal is a yearly manual
import.
1. Generate the key and CSR **on your laptop** (WSL), not on a server:
   ```bash
   openssl req -new -newkey rsa:2048 -nodes -keyout wildcard.key -out wildcard.csr -subj "/CN=*.example.com"
   chmod 600 wildcard.key
   ```
2. Submit `wildcard.csr` to Sectigo, complete validation, download the certificate **and the intermediate chain**.

**Option B: Let's Encrypt.** Free, but certificates last 90 days and the LB can't renew them by itself. A wildcard
needs the DNS-01 challenge (`certbot certonly --manual --preferred-challenges dns -d '*.example.com'`), and you must
re-import every ~60 days. Only choose this if you'll automate renewal (a small script with the OCI CLI) or accept a
recurring task.

### 7.3 Import it into the OCI Certificates service

**Why the Certificates service:** the private key is stored there (encrypted), not in Terraform state, and Terraform
only references the certificate by OCID.

Console: **Identity & Security > Certificates > Certificates > Create certificate**
- Compartment: `Mobile_Application`
- Type: **Imported**
- Name: `wildcard-example-com-2027`
- Upload/paste: certificate (`.crt`), certificate chain (intermediates), private key (`wildcard.key`)
- Create, wait for **Active**, copy the **OCID**.

Then securely delete the local key, or store it in your password manager if your process requires a copy:
```bash
shred -u wildcard.key
```

### 7.4 Switch the listener

In `terraform.tfvars`:
```hcl
lb_certificate_ids = ["ocid1.certificate.oc1.uk-london-1.aaaa..."]
```
```bash
terraform plan -out tfplan
#  ~ oci_load_balancer_listener.https (ssl_configuration: certificate_ids)
#  - oci_load_balancer_certificate.placeholder[0], tls_self_signed_cert/tls_private_key placeholder
terraform apply tfplan
```
**Check:**
```bash
curl -sI https://api.example.com/ | head -1
openssl s_client -connect api.example.com:443 -servername api.example.com </dev/null 2>/dev/null | openssl x509 -noout -subject -issuer -enddate
```
Optionally switch the health check to HTTP once the app has a health endpoint: `lb_health_check_protocol = "HTTP"`,
`lb_health_check_path = "/health"`.

### 7.5 Renewal

Import the renewed certificate **as a new version of the same certificate** (Certificates > your certificate > Update
certificate). The OCID stays the same, so no Terraform change is needed and the LB picks up the new version. Set a
calendar reminder 30 days before expiry.

---

## Phase 8: Ongoing operations

| Task | How | Notes |
|---|---|---|
| Add / remove developers | Edit `developers`, plan, apply (Phase 6) | Never rebuilds VMs |
| Tighten SSH sources | Set `ssh_allowed_cidrs` and apply | Confirm everyone's ranges first, or you lock them out |
| WAF false positives | Set `waf_mode = "DETECTION"`, apply, review WAF logs, then exclude or tune and set back to `BLOCK` | Logs: Logging > mobileapp-waf-log |
| Change app port | Set `app_backend_port` and apply, **then** on the app VM: `sudo ufw delete allow from 10.70.0.0/27 to any port <old> proto tcp && sudo ufw allow from 10.70.0.0/27 to any port <new> proto tcp comment 'App port from the load balancer subnet only'` and update `PermitOpen` in `/etc/ssh/sshd_config.d/00-hardening.conf` | cloud-init ran only once, so host settings aren't changed by Terraform |
| Resize a VM | Change `app_ocpus`/`app_memory_gbs` or `db_*`, apply | In-place, the VM reboots. Agree a window. |
| Grow the DB data volume | Raise `db_data_volume_size_gbs`, apply, then on the DB VM: `sudo resize2fs /dev/disk/by-label/pgdata` | Online. Can't shrink. If the OS doesn't see the new size: `echo 1 \| sudo tee /sys/class/block/sdb/device/rescan` |
| Patching | Automatic (unattended-upgrades, security + updates). Reboots when needed at 04:00 (app) / 04:30 (DB). | Check `/var/log/unattended-upgrades/` monthly |
| PostgreSQL minor updates | Come with unattended-upgrades (Ubuntu `postgresql-16`) | Major upgrade (17+) is a planned project |
| Restore test (quarterly) | See 8.1 | A backup you haven't restored isn't a backup |
| Review findings | Cloud Guard > Problems, Scanning > Host vulnerability reports | |
| Rotate the DB app password | `sudo -u postgres psql -c "\password mobileapp"` on the DB VM, update the app config | |
| Key rotation (Vault) | Vault > mobileapp-data-key > Rotate key | New versions for new writes; old versions kept |
| Drift check | `terraform plan` monthly (expect "No changes") | |
| Provider upgrades | `terraform init -upgrade`, plan, review | |

### 8.1 Restore a backup (test or real)

Backups: `mobileapp-db-backups/<host>/<UTC timestamp>/` containing `globals.sql.gz`, `<db>.dump`, `SHA256SUMS`.
The DB VM **can't read** them (by design), so download with your own OCI CLI:
```bash
oci os object bulk-download -bn mobileapp-db-backups --prefix mobdb01/20261212T023000Z/ --download-dir ./restore
cd restore/mobdb01/20261212T023000Z && sha256sum -c SHA256SUMS
scp -J mobadmin@<APP_SSH_IP> mobileapp.dump mobadmin@10.70.0.74:/tmp/
```
On the DB VM, restore into a **scratch database** to test:
```bash
sudo -u postgres createdb restore_test
sudo -u postgres pg_restore --no-owner --dbname=restore_test /tmp/mobileapp.dump
sudo -u postgres psql -d restore_test -c '\dt'
sudo -u postgres dropdb restore_test && rm /tmp/mobileapp.dump
```
For a real restore, stop the app first, then `pg_restore --clean --if-exists --dbname=mobileapp`.

**Whole-volume restore** (corruption, accidental `DROP`): Block Storage > Block volume backups > pick the
`mobileapp-db-data` backup > Restore to a new volume, then swap it in (stop PostgreSQL, detach, attach the restored
volume, `terraform import` or update the code). Ask for help with this one; it isn't routine.

### 8.2 Rebuild a VM deliberately

```bash
terraform apply -replace=oci_core_instance.app     # or .db
```
- **App VM:** boot volume is recreated (take a boot volume backup first if anything on it matters). The reserved SSH IP
  and LB backend IP stay the same. Developer accounts are recreated by the sync; their **home directories are not**.
- **DB VM:** the data volume is kept and re-attached; `setup-postgres` finds the `pgdata` volume and adopts the existing
  cluster. A new TLS certificate is generated (it lives on the boot volume), so copy it to the app VM again (5.3).
  `/root/db-app-credentials` is **not** recreated because the role already exists: keep your copy of the password. The dynamic group is updated to the new instance automatically. Take a fresh backup first.

---

## Phase 9: Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `404 ... Authorization failed` on `oci_cloud_guard_target` | Call went to a non-reporting region, or Cloud Guard isn't ready | Check `cloud_guard_reporting_region`. See FusionMedia incident 1. |
| `404-NotAuthorizedOrNotFound` on `oci_identity_policy.*` or `oci_identity_dynamic_group.db` | Not in the home region, or no `manage policies` / `manage dynamic-groups` | Set `home_region`; check 1.2 permissions. |
| `oci_identity_dynamic_group.db` fails on an Identity Domains tenancy | Rare: legacy API can't write to the Default domain | Create the dynamic group in the Console (Identity > Domains > Default > Dynamic groups) with rule `ALL {instance.id = '<db instance OCID>'}`, then `terraform import oci_identity_dynamic_group.db <OCID>`. |
| Instance create fails about the KMS key | Block Storage policy not propagated yet | Re-run plan and apply. |
| `Out of host capacity` | No E5 capacity in AD1 | Retry later or `availability_domain_number = 2`. |
| LB listener fails mentioning the cipher suite or protocol | Cipher suite/protocol combination not accepted | Set `lb_listener_protocol = "HTTP"` and `lb_cipher_suite_name = "oci-modern-ssl-cipher-suite-v1"` (TLS 1.2), apply, and record the error in the provisioning record so the default can be fixed. |
| `oci_logging_log.service["waf"]` fails | WAF log category differs in your tenancy | Set `enable_lb_waf_logs = false` temporarily, or enable the WAF log in the Console (WAF > Logs). |
| `terraform_data.developers_*` timeout | Admin key not in agent, first boot still running, or fail2ban banned your IP after failed attempts | `ssh-add -l`; wait; try `ssh mobadmin@<APP_SSH_IP>` manually. Unban: `sudo fail2ban-client unban <ip>`. |
| Developer: `administratively prohibited` | Forward to a destination other than the DB VM or app port | Expected (PermitOpen). |
| LB backend health Critical | App not running, wrong port, or app only on 127.0.0.1 | `sudo ss -ltnp` on the app VM; the app must listen on `0.0.0.0:<app_backend_port>`. |
| Browser 502 | Same as above | |
| Browser 403 `request blocked` | WAF match | WAF logs; DETECTION mode while tuning (Phase 8). |
| `setup-postgres` error in cloud-init log | Data volume not attached within 20 min, or apt mirror failure | Check the attachment in the Console, then re-run `sudo /usr/local/sbin/setup-postgres` (safe to re-run: it won't reformat a `pgdata` volume). |
| `pg-backup` fails `NotAuthorizedOrNotFound` | Dynamic group / policy not propagated, or DB rebuilt and DG not yet updated | Wait 5-10 minutes, `terraform plan` for drift, retry. |
| `pg-backup` fails `oci: command not found` | pipx install failed at first boot (network) | `sudo PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install oci-cli` |
| `Error acquiring the state lock` | Interrupted run | Make sure no one else is applying, then `terraform force-unlock <ID>`. |
| Locked out (no working admin key) | Key lost | No password login by design. Stop the VM, attach its boot volume to a temporary VM, fix `/home/mobadmin/.ssh/authorized_keys`, reattach. |

## Phase 10: Rollback and teardown

### Rollback

| Situation | Rollback |
|---|---|
| Apply failed halfway | Fix and re-apply; nothing to undo |
| Bad config change | `git revert` (or restore the previous tfvars values), plan, apply |
| Bad state write | The state bucket is versioned: `oci os object list-object-versions -bn mobileapp-tfstate --prefix mobile-application/terraform.tfstate`, download a good version, `terraform state push good.tfstate` |
| Real certificate broke clients | Set `lb_certificate_ids = []` to go back to the placeholder (or point to the previous certificate version in the Console) |

### Teardown

**This permanently deletes both VMs and, once guards are removed, the database and its backups.** Take a final
`pg_dump` you keep outside OCI first.

1. Remove the guards on purpose: delete the `lifecycle { prevent_destroy = true }` blocks in `kms.tf` (2),
   `loadbalancer.tf` (LB IP), `compute-app.tf` (SSH IP), `compute-db.tf` (data volume) and `storage.tf` (bucket),
   and set `lb_delete_protection = false` and **apply** that first.
2. Empty the backup bucket (Console > bucket > select all > Delete), because a bucket with objects can't be deleted.
3. ```bash
   terraform plan -destroy -out destroy.tfplan
   terraform apply destroy.tfplan
   ```
4. The vault and key go into "Pending deletion" (30 days by default, cancellable). The compartment and the state
   bucket are not deleted. Delete the state bucket last, from the Console.
