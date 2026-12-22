# For a person to run on the server, as root. docs/runbook.md says when.
# Without -SwapIn the backup is restored next to the live database, which stays as it is.
param(
    [string]$Name = '',  # a backup such as 20270113T013000Z; the newest one if left out
    [switch]$SwapIn
)
$ErrorActionPreference = 'Stop'
foreach ($line in Get-Content /etc/register/server.env) {
    $key, $value = $line -split '=', 2
    Set-Item "env:$key" $value
}
Import-Module "$PSScriptRoot/AppOps"
Restore-AppDatabase -AccountName $env:BACKUP_ACCOUNT -Name $Name -SwapIn:$SwapIn -Confirm:$false
