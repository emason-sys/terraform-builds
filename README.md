# terraform-builds

Terraform builds for Oracle Cloud Infrastructure (OCI). Each build lives in its own folder, with its own
variables, documentation and **its own remote state file**, so a change to one build can never touch another.

| Folder | What it builds | Docs |
|---|---|---|
| [`mobile-application/`](mobile-application/) | Mobile app backend: load balancer + WAF, hardened Ubuntu app VM, private PostgreSQL VM, in the existing `Mobile_Application` compartment (uk-london-1) | [README](mobile-application/README.md), [runbook](mobile-application/docs/DEPLOYMENT_RUNBOOK.md), [developer guide](mobile-application/docs/DEVELOPER_ACCESS_GUIDE.md) |

## Rules for every build

- Never commit `terraform.tfvars`, `backend.hcl`, state files, private keys or `.terraform.lock.hcl` from someone else's
  machine. `.gitignore` and the CI `secrets` job enforce this.
- Remote state lives in OCI Object Storage (native `oci` backend, Terraform 1.12+), one state key per build.
- Run `terraform plan -out tfplan` and review it before every `terraform apply tfplan`.
- CI (`.github/workflows/terraform.yml`) runs `fmt`, `validate` and `shellcheck` for each build folder. To add a build,
  add its folder to the workflow matrix.
