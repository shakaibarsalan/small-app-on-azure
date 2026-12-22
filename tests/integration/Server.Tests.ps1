# Runs on a machine that vm/setup.sh has just set up, as root, with the storage emulator standing in for Azure.
# It deletes the server's data on purpose: never run it on a server anyone uses.
BeforeAll {
    if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This test destroys the server it runs on. It only runs in GitHub Actions.' }
    foreach ($line in Get-Content /etc/register/server.env) { $k, $v = $line -split '=', 2; Set-Item "env:$k" $v }
    Import-Module /opt/register/ops/AppOps -Force
    $account = @{ AccountName = $env:BACKUP_ACCOUNT }
    $storage = New-AzStorageContext -ConnectionString $env:BACKUP_CONNECTION_STRING
    $null = New-AzStorageContainer -Name database-backups -Context $storage

    function Get-AppItem { (Invoke-WebRequest https://localhost/items -SkipCertificateCheck).Content.Trim() }
    function Add-AppItem([string]$Serial, [string]$Name, [string]$Person) {
        $body = @{ serial = $Serial; name = $Name; assigned_to = $Person } | ConvertTo-Json
        $null = Invoke-RestMethod https://localhost/items -Method Post -Body $body -ContentType application/json -SkipCertificateCheck
    }
    function Get-Database { docker exec register-db psql -XAtU register -c 'SELECT datname FROM pg_database WHERE datname LIKE ''register%'' ORDER BY 1' }
    function Get-Log([string]$Unit) { journalctl -t $Unit -o cat --no-pager }

    Add-AppItem 'LT-001' 'Laptop 14"' 'Ayesha'
    Add-AppItem 'PH-007' "Phone, O'Neill's" 'Zoë'
    Add-AppItem 'MN-100' 'Monitor' ''
}

Describe 'A new server' {
    It 'serves the app over HTTPS' { (Get-AppItem | ConvertFrom-Json).serial | Should -Be 'LT-001', 'MN-100', 'PH-007' }
    It 'sends HTTP visitors to HTTPS' {
        (Invoke-WebRequest http://localhost/ -MaximumRedirection 0 -SkipHttpErrorCheck -ErrorAction Ignore).Headers.Location | Should -Be 'https://localhost/'
    }
    It 'does not open the database to the network' { docker port register-db | Should -BeNullOrEmpty }
    It 'keeps its settings readable by root only' { (Get-Item /etc/register/server.env).UnixMode | Should -Be '-rw-------' }
    It 'has its timers running' {
        foreach ($t in 'backup', 'health', 'restore-test') { systemctl is-active "register-$t.timer" | Should -Be 'active' }
    }
}

Describe 'Running the setup again' {
    It 'keeps the records and the password' {
        $items, $settings = (Get-AppItem), (Get-Content /etc/register/server.env -Raw)
        /opt/register/vm/setup.sh
        Get-AppItem | Should -Be $items
        Get-Content /etc/register/server.env -Raw | Should -Be $settings
    }
}

Describe 'Backups' {
    It 'are made by the nightly service, which writes the line the alert looks for' {
        systemctl start register-backup.service
        Get-Log register-backup | Select-String '^backup ok: \d{8}T\d{6}Z, 3 rows in 1 tables' | Should -Not -BeNullOrEmpty
    }
    It 'match exactly even when people add records during the backup' {
        $writer = Start-Job { 1..150 | ForEach-Object { docker exec register-db psql -qXU register -c "INSERT INTO items (serial, name) VALUES ('busy-$_', 'x')" } }
        while ((docker exec register-db psql -XAtU register -c 'SELECT count(*) FROM items') -lt 10) { Start-Sleep -Milliseconds 100 }
        $backup = Backup-AppDatabase @account
        $writer.State | Should -Be 'Running' -Because 'otherwise this did not test anything'
        $writer | Wait-Job | Remove-Job
        $backup.Rows | Should -BeLessThan 153
        (Test-AppBackup @account).Rows | Should -Be $backup.Rows
        docker exec register-db psql -qXU register -c "DELETE FROM items WHERE serial LIKE 'busy-%'"
    }
    It 'can be restored without touching the live database' {
        $null = Backup-AppDatabase @account
        $before = Get-AppItem
        systemctl start register-restore-test.service
        Get-Log register-restore-test | Select-String '^restore test ok: .* 3 rows' | Should -Not -BeNullOrEmpty
        Get-AppItem | Should -Be $before
        Get-Database | Should -Be 'register'
    }
    It 'are refused when the file was changed' {
        $good = (Backup-AppDatabase @account).Name
        $null = Get-AzStorageBlobContent -Container database-backups -Blob "register/$good/db.dump" -Destination $TestDrive/db.dump -Context $storage
        Add-Content $TestDrive/db.dump 'x'
        $null = Set-AzStorageBlobContent -File $TestDrive/db.dump -Container database-backups -Blob "register/$good/db.dump" -Context $storage -Force
        { Restore-AppDatabase @account -Name $good } | Should -Throw '*is damaged*'
        Get-Database | Should -Be 'register'
        Remove-AzStorageBlob -Container database-backups -Blob "register/$good/manifest.json" -Context $storage
    }
}

Describe 'When someone deletes the records by mistake' {
    It 'the backup is swapped in, and the damaged database is kept' {
        $before = Get-AppItem
        Start-Sleep -Seconds 1
        $null = Backup-AppDatabase @account
        docker exec register-db psql -qXU register -c 'DELETE FROM items'
        Get-AppItem | Should -Be '[]'

        /opt/register/ops/Restore.ps1 -SwapIn
        Get-AppItem | Should -Be $before
        $kept = Get-Database | Where-Object { $_ -like 'register_before_*' }
        docker exec register-db psql -XAtU register -d $kept -c 'SELECT count(*) FROM items' | Should -Be 0
    }
}

Describe 'When the whole server is lost' {
    It 'a new one is running with the same records after setup and one restore' {
        $before = Get-AppItem
        Start-Sleep -Seconds 1
        $null = Backup-AppDatabase @account
        docker compose --env-file /etc/register/server.env -f /opt/register/app/compose.yaml down --volumes
        $kept = Get-Content /etc/register/server.env | Where-Object { $_ -notmatch '^DB_PASSWORD=' }  # what first boot would write again
        $kept | Set-Content /etc/register/server.env

        $timer = [Diagnostics.Stopwatch]::StartNew()
        /opt/register/vm/setup.sh
        Get-AppItem | Should -Be '[]'
        { Backup-AppDatabase @account } | Should -Throw 'The database is empty but there are earlier backups.*'
        /opt/register/ops/Restore.ps1 -SwapIn
        Get-AppItem | Should -Be $before
        Write-Information ('recovered in {0:n0} s, not counting the time Azure needs to create a VM' -f $timer.Elapsed.TotalSeconds) -InformationAction Continue
    }
}

Describe 'The health check' {
    It 'passes on a healthy server' {
        systemctl start register-health.service
        $lines = Get-Log register-health | Select-Object -Last 4
        $lines | Should -HaveCount 4
        $lines | Should -Not -Match 'FAILED'
    }
    It 'fails, and writes the word the alert looks for, when the database is down' {
        docker stop register-db
        $PSNativeCommandUseErrorActionPreference = $false
        systemctl start register-health.service
        $LASTEXITCODE | Should -Not -Be 0
        Get-Log register-health | Select-Object -Last 4 | Select-String '^health FAILED: app' | Should -Not -BeNullOrEmpty
        docker start register-db
    }
}
