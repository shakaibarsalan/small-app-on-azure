# Small app on Azure

[![checks](https://github.com/shakaibarsalan/small-app-on-azure/actions/workflows/checks.yml/badge.svg)](https://github.com/shakaibarsalan/small-app-on-azure/actions/workflows/checks.yml)

One small web app, an equipment register, and everything needed to run it on Azure: the server and its surroundings written in Terraform and again in Bicep, PowerShell for backup, restore, health, patching and cost, and a [runbook](docs/runbook.md).

**It has never been deployed to a real Azure subscription.** I built and tested it without a cloud account, so the next section says what has been tested and what hasn't.

The app is a stand-in and has no sign-in. Don't put real data in it.

## What is tested

Every push runs three jobs on GitHub's machines:

| | How |
|---|---|
| Losing the server | A clean Ubuntu 24.04 machine is set up with the same script the VM would run. The test adds records, backs up, destroys every container and volume, sets up again, restores, and compares the records. |
| Backups under load | Records are added while a backup runs. The restored copy has to match the backup table by table. A backup file that was changed afterwards is refused. |
| Health and alerts | The database is stopped, and the health check has to fail and log the line the alert looks for. |
| Terraform | Format, validate, tflint, and `terraform test` with a mocked provider. |
| Bicep | Format, lint, and [PSRule for Azure](https://azure.github.io/PSRule.Rules.Azure/), Microsoft's own rule set. The rules I turned off are listed with reasons in [ps-rule.yaml](ps-rule.yaml). |
| Terraform against Bicep | Both are worked out to the resources they would create, and 25 things are compared: sizes, firewall rules, roles, retention, alerts, budget. A change made in only one of them fails. |
| Scripts | 21 unit tests, PSScriptAnalyzer and shellcheck. The queries go through Microsoft's KQL parser. |

Not tested, because it needs a subscription:

- Azure accepting the templates. A mock can't know about quotas, name clashes or a setting that Azure refuses, or which changes would make Azure replace something. The runbook says what to look for in the plan.
- Signing in with the VM's identity. The tests use Azurite, the storage emulator, with its published key.
- The alerts firing, and the patch and unused-resource queries finding anything in a real workspace.
- The [deploy workflow](.github/workflows/deploy.yml).

## What it sets up

- An Ubuntu 24.04 VM with the app, PostgreSQL and Caddy in containers. Caddy gets the HTTPS certificate.
- A network where only ports 80 and 443 are open. There is no SSH from outside: commands go through Azure's Run Command, which is logged and controlled by roles.
- A storage account for nightly database backups, copied to a second region. It accepts only the app's subnet and only Entra ID sign-in, its shared keys are off, and deleted files can be recovered for 30 days.
- A daily backup of the whole VM in a Recovery Services vault.
- Security updates in a weekly window, after the backups.
- Five alerts (server down, app unhealthy, no recent backup, disk, CPU), and a monthly budget with a warning at 80%.
- Roles for one Entra ID group. The VM itself can only reach its backup container.

At list price that is about $46 a month in East US, checked on 23 December 2026 with `Get-CostEstimate`, which reads Azure's public price list and needs no account:

```
VmSize               Vm  Rest Total
------               --  ---- -----
Standard_B2als_v2 27.45 18.07 45.52
Standard_B2ls_v2  30.37 18.07 48.44
Standard_D2as_v5  62.78 18.07 80.85
```

"Rest" is the disk, the public IP and the backups. Logs and traffic are not included.

## How the backup works

`Backup-AppDatabase` opens one database transaction, takes the dump from it and, from the same moment, a row count and a hash for every table. Those go into a manifest that is uploaded after the dump, so an unfinished backup has no manifest and is ignored. If the database is empty while older backups exist, it refuses: on a server that was just rebuilt, an empty backup would otherwise become the newest one.

`Restore-AppDatabase` always restores into a spare database first and compares it with the manifest. Only then, and only with `-SwapIn`, does it change places with the live one, which is kept under another name. Once a month the server does this to its newest backup by itself and removes the copy.

## Running the checks yourself

You need PowerShell 7.4 or later, Terraform and Bicep.

```
terraform -chdir=infra/terraform init -backend=false
terraform -chdir=infra/terraform test
```

```
Install-Module Pester -MinimumVersion 5.5
Install-Module PSRule.Rules.Azure
Invoke-Pester tests/unit, tests/Queries.Tests.ps1
./tests/Export-Plans.ps1
Invoke-Pester tests/Parity.Tests.ps1
```

The server test deletes data, so it refuses to run anywhere but in GitHub Actions. See [checks.yml](.github/workflows/checks.yml).

To try only the app, with Docker:

```
cd app
DOMAIN=localhost DB_PASSWORD=pick-one docker compose up --build
```

Then open https://localhost/items. The browser will warn about the certificate, because Caddy makes its own for localhost.

## Where things are

```
app/              the web app, its database schema and the containers
vm/               setup.sh turns a fresh machine into the server; systemd timers
ops/              the PowerShell module and the scripts the timers run
infra/terraform   the Azure resources
infra/bicep       the same resources again
infra/shared      used by both: first-boot script and alert queries
docs/runbook.md   alerts, restoring, rebuilding, patching, cost, making a change
```

## What I would change for something bigger

One VM is a single point of failure, and up to a day of records can be lost. With more users I would move the database to Azure Database for PostgreSQL, which can restore to any minute, and put the app on Container Apps. This setup is for the size where one cheap server is enough and what matters is getting it back.

---

Muhammad Shakaib Arsalan, [shakaib.dev](https://shakaib.dev). MIT license.
