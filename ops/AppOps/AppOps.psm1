#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true  # a failing docker, psql or pg_dump stops the function

$Database = 'register'
$DbContainer = 'register-db'
$BlobContainer = 'database-backups'

# Database

function Invoke-Sql {
    param([Parameter(Mandatory)][string]$Sql, [string]$Database = $script:Database)
    $Sql | docker exec -i $DbContainer psql -X -q -A -t -v ON_ERROR_STOP=1 -U register -d $Database
}

function Get-Fingerprint {
    param([Parameter(Mandatory)][string]$Database)
    Invoke-Sql -Database $Database -Sql (Get-Content "$PSScriptRoot/sql/fingerprint.sql" -Raw) | ConvertFrom-Json -AsHashtable
}

function Compare-Fingerprint {
    <# What differs between two fingerprints, one line per table. Nothing when they are the same. #>
    param([Parameter(Mandatory)][hashtable]$Expected, [Parameter(Mandatory)][hashtable]$Actual)
    foreach ($table in @($Expected.Keys) + @($Actual.Keys) | Sort-Object -Unique) {
        if (-not $Actual.ContainsKey($table)) { "$table is missing" }
        elseif (-not $Expected.ContainsKey($table)) { "$table was not in the backup" }
        elseif ($Expected[$table].rows -ne $Actual[$table].rows) { "$table has $($Actual[$table].rows) rows, expected $($Expected[$table].rows)" }
        elseif ($Expected[$table].md5 -ne $Actual[$table].md5) { "$table has different content" }
    }
}

# Backup storage

function Connect-BackupStorage {
    <# On the VM this signs in with the VM's own identity. The connection string is only for the storage emulator. #>
    param([Parameter(Mandatory)][string]$AccountName)
    if ($env:BACKUP_CONNECTION_STRING) { return New-AzStorageContext -ConnectionString $env:BACKUP_CONNECTION_STRING }
    if (-not (Get-AzContext)) { $null = Connect-AzAccount -Identity -Scope Process }
    New-AzStorageContext -StorageAccountName $AccountName -UseConnectedAccount
}

function Get-BackupName {
    <# Names of finished backups, oldest first. The manifest is uploaded last, so a backup without one never finished. #>
    param([Parameter(Mandatory)]$Context)
    Get-AzStorageBlob -Container $BlobContainer -Prefix "$Database/" -Context $Context |
        Where-Object Name -Like '*/manifest.json' | ForEach-Object { ($_.Name -split '/')[1] } | Sort-Object
}

function ConvertFrom-BackupName {
    param([Parameter(Mandatory)][string]$Name)
    [datetime]::ParseExact($Name, 'yyyyMMddTHHmmssZ', [cultureinfo]::InvariantCulture, 'AssumeUniversal, AdjustToUniversal')
}

function New-WorkFolder {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'A private temporary folder.')]
    param()
    $path = Join-Path ([IO.Path]::GetTempPath()) "register-$([guid]::NewGuid().ToString('n'))"
    [IO.Directory]::CreateDirectory($path, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute').FullName  # it holds a copy of the data
}

function Backup-AppDatabase {
    <#
    .SYNOPSIS
    Dumps the database and uploads it with a manifest that says what a restore must contain.
    .DESCRIPTION
    The row counts and hashes in the manifest come from the same snapshot as the dump, so people can keep
    working during the backup and a later restore can still be compared exactly.
    An empty database is not backed up unless there are no backups yet: right after a rebuild it would become
    the newest backup, and the next restore would bring back nothing.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$AccountName)

    $context = Connect-BackupStorage $AccountName
    $name = [datetime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
    $folder = New-WorkFolder
    try {
        $fingerprintSql = Get-Content "$PSScriptRoot/sql/fingerprint.sql" -Raw
        $tables = Invoke-Sql @"
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT pg_export_snapshot() AS snapshot \gset
$fingerprintSql
\setenv SNAPSHOT :snapshot
\! pg_dump -U register -d $Database -Fc --snapshot="`$SNAPSHOT" -f /tmp/backup.dump
\if :SHELL_ERROR
DO `$`$ BEGIN RAISE EXCEPTION 'pg_dump failed'; END `$`$;
\endif
COMMIT;
"@ | ConvertFrom-Json -AsHashtable
        $rows = ($tables.Values.rows | Measure-Object -Sum).Sum
        if (-not $rows -and (Get-BackupName $context)) {
            throw 'The database is empty but there are earlier backups. Restore one of them, or delete them if starting over is intended.'
        }
        $dump = Join-Path $folder 'db.dump'
        docker cp -q "${DbContainer}:/tmp/backup.dump" $dump
        docker exec $DbContainer rm /tmp/backup.dump

        $manifest = [ordered]@{ name = $name; sha256 = (Get-FileHash $dump).Hash; bytes = (Get-Item $dump).Length; tables = $tables }
        $manifest | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $folder 'manifest.json')
        foreach ($file in 'db.dump', 'manifest.json') {
            $null = Set-AzStorageBlobContent -File (Join-Path $folder $file) -Container $BlobContainer -Blob "$Database/$name/$file" -Context $context -Force
        }
        [pscustomobject]@{ Name = $name; Bytes = $manifest.bytes; Tables = $tables.Count; Rows = $rows }
    }
    finally { Remove-Item $folder -Recurse -Force }
}

function Restore-AppDatabase {
    <#
    .SYNOPSIS
    Restores a backup into a spare database and checks every table against the manifest.
    .DESCRIPTION
    The live database is not touched unless -SwapIn is given and the check has passed. The database that was
    live is then kept under another name, so the swap can be undone.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)][string]$AccountName,
        [string]$Name,  # a backup's name, such as 20270113T013000Z; the newest one if left out
        [switch]$SwapIn
    )

    $started = [Diagnostics.Stopwatch]::StartNew()
    $context = Connect-BackupStorage $AccountName
    $names = @(Get-BackupName $context)
    if (-not $Name) { $Name = $names | Select-Object -Last 1 }
    if (-not $Name -or $Name -notin $names) { throw "There is no finished backup$(if ($Name) { " called $Name" })." }

    $stamp = [datetime]::UtcNow.ToString('yyyyMMddHHmmss')
    $spare = "${Database}_restore_$stamp"
    $folder = New-WorkFolder
    try {
        foreach ($file in 'db.dump', 'manifest.json') {
            $null = Get-AzStorageBlobContent -Container $BlobContainer -Blob "$Database/$Name/$file" -Destination (Join-Path $folder $file) -Context $context -Force
        }
        $manifest = Get-Content (Join-Path $folder 'manifest.json') -Raw | ConvertFrom-Json -AsHashtable
        $dump = Join-Path $folder 'db.dump'
        if ((Get-FileHash $dump).Hash -ne $manifest.sha256) { throw "Backup $Name is damaged: the file does not match its hash. Try an older one." }

        Invoke-Sql -Database postgres -Sql "CREATE DATABASE $spare;"
        try {
            docker cp -q $dump "${DbContainer}:/tmp/restore.dump"
            docker exec $DbContainer pg_restore -U register -d $spare --exit-on-error --no-owner /tmp/restore.dump
            $problems = @(Compare-Fingerprint -Expected $manifest.tables -Actual (Get-Fingerprint $spare))
            if ($problems) { throw "Backup $Name did not restore correctly: $($problems -join '; ')" }
        }
        catch {
            Invoke-Sql -Database postgres -Sql "DROP DATABASE $spare;"
            throw
        }
        finally { docker exec $DbContainer rm -f /tmp/restore.dump }
    }
    finally { Remove-Item $folder -Recurse -Force }

    $previous = $null
    if ($SwapIn -and $PSCmdlet.ShouldProcess($Database, "Replace with backup $Name")) {
        $previous = "${Database}_before_$stamp"
        try {
            Invoke-Sql -Database postgres -Sql @"
ALTER DATABASE $Database ALLOW_CONNECTIONS false;
SELECT count(pg_terminate_backend(pid, 5000)) AS closed FROM pg_stat_activity WHERE datname = '$Database' \gset
BEGIN;
ALTER DATABASE $Database RENAME TO $previous;
ALTER DATABASE $spare RENAME TO $Database;
COMMIT;
"@
        }
        catch {
            # The renames are one transaction, so the old database still has its name. Let the app back in.
            Invoke-Sql -Database postgres -Sql "ALTER DATABASE $Database ALLOW_CONNECTIONS true;"
            throw
        }
        Invoke-Sql -Database postgres -Sql "ALTER DATABASE $previous ALLOW_CONNECTIONS true;"
        $spare = $null
    }
    [pscustomobject]@{
        Name = $Name; Age = [datetime]::UtcNow - (ConvertFrom-BackupName $Name); Took = $started.Elapsed
        Rows = ($manifest.tables.Values.rows | Measure-Object -Sum).Sum; RestoredTo = $spare ?? $Database; Previous = $previous
    }
}

function Test-AppBackup {
    <#
    .SYNOPSIS
    Proves the newest backup can be restored: restores it beside the live database, compares it, and removes it again.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$AccountName)
    $result = Restore-AppDatabase -AccountName $AccountName -Confirm:$false
    Invoke-Sql -Database postgres -Sql "DROP DATABASE $($result.RestoredTo);"
    $result | Select-Object Name, Age, Took, Rows
}

# Health

function Get-CertificateDaysLeft {
    param([Parameter(Mandatory)][uri]$Url)
    $tcp = [Net.Sockets.TcpClient]::new($Url.Host, $Url.Port)
    try {
        # Only the date is read here. Whether the certificate is trusted is checked by the web request.
        $tls = [Net.Security.SslStream]::new($tcp.GetStream(), $false, { $true })
        $tls.AuthenticateAsClient($Url.Host)
        [math]::Floor(($tls.RemoteCertificate.GetExpirationDateString() -as [datetime]).Subtract([datetime]::Now).TotalDays)
    }
    finally { $tcp.Dispose() }
}

function Get-DiskFreePercent {
    $disk = [IO.DriveInfo]::new('/')
    [math]::Round(100 * $disk.AvailableFreeSpace / $disk.TotalSize)
}

function Test-AppHealth {
    <#
    .SYNOPSIS
    Runs every check and returns one line for each, so one failure doesn't hide another.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][uri]$Url,
        [Parameter(Mandatory)][string]$AccountName,
        [int]$MaxResponseMs = 2000,
        [int]$MinDiskFreePercent = 15,
        [int]$MinCertificateDays = 14,
        [int]$MaxBackupHours = 26,
        [switch]$SkipCertificateCheck  # for a local stack with its own certificate
    )
    $checks = [ordered]@{
        app         = {
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $r = Invoke-RestMethod "$($Url.AbsoluteUri.TrimEnd('/'))/health" -TimeoutSec 10 -SkipCertificateCheck:$SkipCertificateCheck
            $ms = $timer.ElapsedMilliseconds
            ($r.status -eq 'ok' -and $ms -le $MaxResponseMs), "status $($r.status), database $($r.database), $ms ms"
        }
        certificate = { $days = Get-CertificateDaysLeft $Url; ($days -ge $MinCertificateDays), "$days days left" }
        disk        = { $free = Get-DiskFreePercent; ($free -ge $MinDiskFreePercent), "$free% free" }
        backup      = {
            $last = Get-BackupName (Connect-BackupStorage $AccountName) | Select-Object -Last 1
            if (-not $last) { $false, 'there is no finished backup'; return }
            $hours = ([datetime]::UtcNow - (ConvertFrom-BackupName $last)).TotalHours
            ($hours -le $MaxBackupHours), ('last one {0:n1} hours ago' -f $hours)
        }
    }
    if ($Url.Scheme -ne 'https') { $checks.Remove('certificate') }
    foreach ($check in $checks.GetEnumerator()) {
        try { $ok, $detail = & $check.Value }
        catch { $ok, $detail = $false, $_.Exception.Message }
        [pscustomobject]@{ Check = $check.Key; Ok = $ok; Detail = $detail }
    }
}

# Patching and cost, across the subscription

function Get-PatchReport {
    <#
    .SYNOPSIS
    What Azure Update Manager last found on each VM, and what needs attention.
    #>
    [CmdletBinding()]
    param([int]$MaxAssessmentDays = 7)
    foreach ($vm in Search-AzGraph -Query (Get-Content "$PSScriptRoot/queries/patches.kql" -Raw) -First 1000) {
        $attention = @(
            if ($vm.status -ne 'Succeeded') { "the last assessment ended as '$($vm.status)'" }
            if ($vm.assessedAt -lt [datetime]::UtcNow.AddDays(-$MaxAssessmentDays)) { "not assessed for more than $MaxAssessmentDays days" }
            if ($vm.critical + $vm.security -gt 0) { "$($vm.critical + $vm.security) critical or security updates waiting" }
            if ($vm.rebootPending) { 'needs a reboot to finish' }
        )
        [pscustomobject]@{
            VM = $vm.vm; AssessedAt = $vm.assessedAt; Critical = $vm.critical; Security = $vm.security; Other = $vm.other
            Attention = $attention -join '; '
        }
    }
}

function Find-UnusedResource {
    <#
    .SYNOPSIS
    Things that cost money and look unused. It only lists them: someone has to check before anything is deleted.
    #>
    [CmdletBinding()]
    param()
    Search-AzGraph -Query (Get-Content "$PSScriptRoot/queries/unused.kql" -Raw) -First 1000 |
        Select-Object name, resourceGroup, finding, sku, sizeGb, owner
}

function Get-CostEstimate {
    <#
    .SYNOPSIS
    Monthly list price of what the templates create, from Azure's public price list. No sign-in needed.
    .PARAMETER VmSize
    One or more sizes to compare.
    #>
    [CmdletBinding()]
    param([string[]]$VmSize = 'Standard_B2als_v2', [string]$Region = 'eastus', [string]$ItemsPath = "$PSScriptRoot/cost-items.json")

    $getPrice = {
        param($Filter)
        $query = "armRegionName eq '$Region' and priceType eq 'Consumption' and $Filter"
        $found = (Invoke-RestMethod "https://prices.azure.com/api/retail/prices?`$filter=$([uri]::EscapeDataString($query))").Items |
            Where-Object { $_.tierMinimumUnits -eq 0 -and $_.productName -notmatch 'Windows|Cloud Services' -and $_.skuName -notmatch 'Spot|Low Priority' }
        $prices = @($found.retailPrice | Sort-Object -Unique)
        if ($prices.Count -ne 1) { throw "Expected one price for: $Filter. Found $($prices.Count)." }
        $prices[0]
    }
    $fixed = foreach ($item in Get-Content $ItemsPath -Raw | ConvertFrom-Json) {
        [pscustomobject]@{ Item = $item.item; Monthly = [math]::Round((& $getPrice $item.filter) * $item.unitsPerMonth, 2) }
    }
    foreach ($size in $VmSize) {
        $vm = [math]::Round((& $getPrice "serviceName eq 'Virtual Machines' and armSkuName eq '$size'") * 730, 2)
        [pscustomobject]@{
            VmSize = $size; Vm = $vm; Rest = ($fixed.Monthly | Measure-Object -Sum).Sum
            Total = $vm + ($fixed.Monthly | Measure-Object -Sum).Sum; Items = $fixed
        }
    }
}

Export-ModuleMember -Function Backup-AppDatabase, Restore-AppDatabase, Test-AppBackup, Test-AppHealth, Get-PatchReport, Find-UnusedResource, Get-CostEstimate
