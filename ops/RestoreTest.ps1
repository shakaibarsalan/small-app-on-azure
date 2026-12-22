# Run by register-restore-test.service.
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/AppOps"
$r = Test-AppBackup -AccountName $env:BACKUP_ACCOUNT
'restore test ok: {0}, {1} rows, backup was {2:n1} hours old, took {3:n0} s' -f $r.Name, $r.Rows, $r.Age.TotalHours, $r.Took.TotalSeconds
