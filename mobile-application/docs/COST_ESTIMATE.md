# Cost estimate: mobile application stack

Pay-as-you-go **USD list prices**, `uk-london-1`, 730 hours a month. OCI charges the same list price in every
commercial region. Your contract (Universal Credits, discounts) or billing currency may change the totals, so
**confirm with the [OCI Cost Estimator](https://www.oracle.com/cloud/costestimator.html)** and the budget report after
the first month.

| Item | Quantity | Unit price (list) | Monthly |
|---|---|---|---|
| App VM: E5.Flex OCPU | 2 OCPU × 730 h | $0.03 / OCPU-hour | $43.80 |
| App VM: E5.Flex memory | 8 GB × 730 h | $0.002 / GB-hour | $11.68 |
| DB VM: E5.Flex OCPU | 2 OCPU × 730 h | $0.03 / OCPU-hour | $43.80 |
| DB VM: E5.Flex memory | 8 GB × 730 h | $0.002 / GB-hour | $11.68 |
| Boot volumes (Balanced) | 2 × 50 GB | $0.0255 storage + 10 VPU × $0.0017 = $0.0425 / GB-month | $4.25 |
| DB data volume (Balanced) | 100 GB | $0.0425 / GB-month | $4.25 |
| Block-volume backups (incremental, 7 days) | ~30-60 GB stored, depends on change rate | $0.0255 / GB-month | ~$1-2 |
| pg_dump backups (Object Storage, 30 days) | first 10 GB free | $0.0255 / GB-month after 10 GB | $0 at small sizes |
| Flexible load balancer 10 Mbps | 1 | Always Free covers one 10 Mbps flexible LB per tenancy | $0 * |
| Web Application Firewall | 1 instance | Free tier covers the first WAF instance and first 10 million requests a month | $0 * |
| Reserved public IPs | 2 | No charge while assigned | $0 |
| NAT gateway, service gateway, VCN | 1 each | No charge | $0 |
| Vault (DEFAULT/virtual) + HSM key | 1 key | First 20 HSM key versions free; virtual vault free | $0 |
| Cloud Guard, Vulnerability Scanning | | No charge | $0 |
| Logging (flow, LB, WAF logs) | first 10 GB/month free | $0.05 / GB after | ~$0-2 |
| Outbound data transfer | first 10 TB/month free | | $0 |
| **Total** | | | **≈ $120-125 / month** |

\* **Check these two in your tenancy.** The Always Free load balancer is one per tenancy: if another 10 Mbps flexible
LB already uses it, this one costs about **$8.25/month** base ($0.0113/hour) plus a negligible bandwidth charge.
The WAF free allowance is per tenancy too; past it, budget roughly **$5/month per WAF instance** plus about **$0.60 per
million requests**. Worst case the total is about **$135/month**.

Block volume: the tenancy's Always Free 200 GB of block storage (shared with the FusionMedia VM) may reduce the volume
lines a little.

## How this compares

| | Monthly |
|---|---|
| This stack (2 VMs, LB, WAF, backups) | ≈ $120-135 |
| FusionMedia single VM (for reference) | ≈ $58 |

## Levers to reduce cost

| Lever | Saving | Trade-off |
|---|---|---|
| DB VM to 1 OCPU / 8 GB | ~$22/month | Fine for light load. Resize later in place (`db_ocpus`, reboot). |
| App VM to 1 OCPU / 6 GB | ~$26/month | Check CPU in Monitoring first. |
| OCI Database with PostgreSQL (managed) instead of the DB VM | Usually costs **more** for this size | Patching, HA and backups managed by Oracle. Worth considering if the team doesn't want to run PostgreSQL. |
| Stop the VMs outside working hours | Up to ~60% of compute | Only if the app isn't needed 24/7. Stopped flex VMs aren't charged for OCPU/memory; storage still is. |

## Budget

`budget_amount = 175` (default) with alerts at 80% actual and 100% forecast, emailed to `budget_alert_emails`.
That leaves room for the worst case above plus some growth. Lower it after the first bill.

Prices checked 2026-12-11 against Oracle's published price list (block volume, object storage and logging figures)
and Oracle's pricing pages. Compute E5, load balancer and WAF figures are Oracle's list prices as last published; verify
them in the Cost Estimator before approving the budget.
