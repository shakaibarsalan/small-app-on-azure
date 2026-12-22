# Runbook

How to look after the equipment register. Commands assume the `prod` environment: resource group `rg-register-prod`, server `vm-register-prod`.

Steps marked "rehearsed" run in the checks on every push, on a machine with the same operating system as the server. The others have not been run against Azure yet. Try them on a `test` environment before you need them.

## Running a command on the server

Port 22 is closed. Run Command works for anyone in the operators group:

```
az vm run-command invoke -g rg-register-prod -n vm-register-prod \
  --command-id RunShellScript --query 'value[0].message' -o tsv \
  --scripts 'journalctl -t register-health -n 20 --no-pager'
```

If the server doesn't answer Run Command either, look at the boot log in the portal under Help, Serial console. The commands below are what goes after `--scripts`.

## When an alert arrives

| Alert | First check | Likely cause |
|---|---|---|
| `vm-down` | Service health in the portal, then the VM's activity log | Azure maintenance, or someone stopped it |
| `app-unhealthy` | `journalctl -t register-health -n 20 --no-pager` names the check that failed | See below |
| `no-recent-backup` | `journalctl -t register-backup -n 50 --no-pager` | Storage access, or the database is down or empty |
| `disk-nearly-full` | `df -h /; docker system df` | Old images (`docker image prune -a`), or databases kept after a restore |
| `cpu-high` | `docker stats --no-stream` | Too much traffic, or a slow query |

When the health check fails:

- `app`: `docker ps -a`, then `docker logs --tail 50 register-web`. Start again with `/opt/register/vm/setup.sh`, which is safe to repeat (rehearsed).
- `certificate`: `docker logs --tail 50 register-proxy`. Caddy renews certificates by itself and needs port 80 open.
- `backup`: run one now with `systemctl start register-backup` and read its log.

Pass it on if the cause isn't clear within 30 minutes, if data may be lost, or if you find an access you can't explain. Say what you saw, what you changed and when.

## Backups

Two kinds are made every night, in UTC:

- 01:30, the database, to the storage account. Kept for 90 days, moved to cheaper storage after 30, and copied to a second region. An overwritten or deleted file can be brought back for 30 days.
- 02:00, the whole VM, to the Recovery Services vault. 14 daily and 8 weekly copies.

On the first of the month at 03:30 the server restores its newest database backup next to the live one, compares every table and removes it again. The result is in `journalctl -t register-restore-test`. At most one day of records can be lost.

## Restoring the database

For records deleted or changed by mistake (rehearsed):

1. Tell the users. Everything entered after the backup will be gone from the app.
2. See what a backup contains, without touching the live database: `/opt/register/ops/Restore.ps1`. It prints the name of the new database, for example `register_restore_20270113091500`. Look inside with `docker exec register-db psql -U register -d <that name> -c 'SELECT count(*) FROM items'`.
3. Put it in place: `/opt/register/ops/Restore.ps1 -SwapIn`. For an older backup, add `-Name 20270113T013000Z`.
4. Check the app, then tell the users.

The database that was live is kept as `register_before_<time>`, so records entered since the backup can still be copied out of it. Drop both kinds of copies when nobody needs them any more:
`docker exec register-db psql -U register -d postgres -c 'DROP DATABASE <name>'`

## Rebuilding the server

When the server is beyond repair but the region is fine (the setup and restore are rehearsed, creating the VM is not):

1. `terraform plan -replace=azurerm_linux_virtual_machine.app -out=tfplan` with the usual variables. Read it: the server, its extension, its assignments and its role may be replaced. The backup account, the vault and the public IP must not be. Then `terraform apply tfplan`. With Bicep, delete the VM and its disk, then deploy again.
2. The first boot takes a few minutes. Follow it with `tail /var/log/cloud-init-output.log`.
3. `/opt/register/ops/Restore.ps1 -SwapIn`.
4. In the vault, start a backup of the VM by hand to see that the new one is covered.

If the server is needed exactly as it was, for example to investigate, restore the VM from the vault under a new name instead.

## When the whole region is down

Not rehearsed. Expect a few hours.

1. Make the second copy of the backups the main one: `az storage account failover --name <backup account>`. This can't be undone quickly, so agree on it first.
2. Deploy to another region with `environment = "dr"`, a new backup account name and a new state key.
3. Copy the newest folder under `database-backups/register/` to the new account with `azcopy`. Both accounts refuse outside networks, so add your address with `az storage account network-rule add` and remove it afterwards.
4. `/opt/register/ops/Restore.ps1 -SwapIn`, then tell the users the new address.

## Patching

Critical and security updates install on Sundays at 03:00 UTC, with a restart if needed. Every Monday:

```
Import-Module ./ops/AppOps
Connect-AzAccount
Get-PatchReport | Format-List
```

Anything in `Attention` needs a person. The containers are not part of this: `/opt/register/vm/setup.sh` rebuilds the app, and `docker compose pull` gets newer versions of the database and the web server. Keep PostgreSQL on 17, because a new major version can't read the old files.

## Cost

A mail goes out at 80% of the budget and when the forecast passes 100%. Once a month:

```
Find-UnusedResource | Format-Table
Get-CostEstimate -VmSize Standard_B2als_v2, Standard_B2ls_v2
```

`Find-UnusedResource` only lists. Ask the owner in the last column before deleting anything. Before moving to a smaller VM, look at two weeks of CPU and memory.

## Changing something

1. Open a pull request. The template asks what changes, how it was tested and how to go back.
2. If the change is in `infra/`, make it in Terraform and in Bicep. The checks compare the two.
3. After the review, run the `deploy` workflow. It shows the plan and waits for approval. Stop if the plan destroys or replaces anything you didn't expect.
4. For a change to the app or the scripts, update the server: `git -C /opt/register pull --ff-only && /opt/register/vm/setup.sh`.

Changes made in the portal are undone by the next deployment, so bring them back into the code the same day.

## First deployment

Needed once, by someone who is Owner of the subscription:

1. A storage account for Terraform's state, with a container called `state` and versioning on.
2. An app registration with a federated credential for this repository's `production` environment and one for its `main` branch. Give it Contributor and Role Based Access Control Administrator on the subscription, and Storage Blob Data Contributor on the state account.
3. The repository variables that `.github/workflows/deploy.yml` reads, and a required reviewer on the `production` environment.
4. `budget_start` set to the first day of the current month.
5. After the deployment, `systemctl start register-backup` on the server. It proves that the VM can reach its backup account. Until the first backup exists, the health check fails and its alert goes off.

By hand, with either tool:

```
cd infra/terraform
terraform init -backend-config=storage_account_name=<state account> -backend-config=container_name=state -backend-config=key=register.tfstate -backend-config=use_azuread_auth=true
terraform plan -var-file=prod.tfvars -out=tfplan
terraform apply tfplan
```

```
az group create -n rg-register-prod -l eastus
az deployment group create -g rg-register-prod -f infra/bicep/main.bicep -p infra/bicep/prod.bicepparam --confirm-with-what-if
```

Use one of them for a given environment, not both.
