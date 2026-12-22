# Run by register-health.service. A line with "FAILED" sets off the "unhealthy" alert.
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/AppOps"
$checks = Test-AppHealth -Url "https://$env:DOMAIN" -AccountName $env:BACKUP_ACCOUNT -SkipCertificateCheck:($env:DOMAIN -eq 'localhost')
foreach ($c in $checks) { "health $($c.Ok ? 'ok' : 'FAILED'): $($c.Check): $($c.Detail)" }
exit ($checks.Ok -contains $false ? 1 : 0)
