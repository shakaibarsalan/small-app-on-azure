# Run by register-health.service. A line with "FAILED" sets off the "unhealthy" alert.
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/AppOps"
$options = $env:DOMAIN -eq 'localhost' ? @{ SkipCertificateCheck = $true; MinCertificateDays = 0 } : @{}  # Caddy's own localhost certificates last 12 hours
$checks = Test-AppHealth -Url "https://$env:DOMAIN" -AccountName $env:BACKUP_ACCOUNT @options
foreach ($c in $checks) { "health $($c.Ok ? 'ok' : 'FAILED'): $($c.Check): $($c.Detail)" }
exit ($checks.Ok -contains $false ? 1 : 0)
