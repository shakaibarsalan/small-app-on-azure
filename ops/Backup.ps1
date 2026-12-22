# Run by register-backup.service. The word "ok" is what the "no recent backup" alert looks for.
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/AppOps"
$b = Backup-AppDatabase -AccountName $env:BACKUP_ACCOUNT
"backup ok: $($b.Name), $($b.Rows) rows in $($b.Tables) tables, $($b.Bytes) bytes"
