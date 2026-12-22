# No Azure, Docker or network needed: everything outside the module is replaced.
BeforeAll {
    foreach ($name in 'Get-AzContext', 'Connect-AzAccount', 'Get-AzStorageBlob', 'Set-AzStorageBlobContent', 'Search-AzGraph', 'docker') {
        Set-Item "function:global:$name" { }
    }
    function global:New-AzStorageContext { 'context' }
    function global:Get-AzStorageBlobContent { param($Container, $Blob, $Destination, $Context, [switch]$Force) }
    Import-Module "$PSScriptRoot/../../ops/AppOps" -Force
    $now = [datetime]::UtcNow
    function Get-Name([double]$HoursAgo) { $now.AddHours(-$HoursAgo).ToString('yyyyMMddTHHmmssZ') }
    function Get-Blob([string[]]$Path) { $Path | ForEach-Object { [pscustomobject]@{ Name = "register/$_" } } }
}

Describe 'Comparing a restored database with its manifest' {
    It 'finds <what>' -ForEach @(
        @{ what = 'nothing when they are the same'; actual = @{ items = @{ rows = 2; md5 = 'a' } }; expected = $null }
        @{ what = 'missing rows'; actual = @{ items = @{ rows = 1; md5 = 'b' } }; expected = 'items has 1 rows, expected 2' }
        @{ what = 'changed content with the same row count'; actual = @{ items = @{ rows = 2; md5 = 'b' } }; expected = 'items has different content' }
        @{ what = 'a missing table'; actual = @{}; expected = 'items is missing' }
        @{ what = 'an extra table'; actual = @{ items = @{ rows = 2; md5 = 'a' }; notes = @{ rows = 0; md5 = 'c' } }; expected = 'notes was not in the backup' }
    ) {
        InModuleScope AppOps -Parameters @{ Actual = $actual } {
            Compare-Fingerprint -Expected @{ items = @{ rows = 2; md5 = 'a' } } -Actual $Actual
        } | Should -Be $expected
    }
}

Describe 'Restoring' {
    BeforeEach {
        $newest = Get-Name 2
        Mock -ModuleName AppOps Get-AzStorageBlob { Get-Blob "$(Get-Name 50)/db.dump", "$(Get-Name 50)/manifest.json", "$(Get-Name 2)/db.dump", "$(Get-Name 2)/manifest.json", "$(Get-Name 1)/db.dump" }
        Mock -ModuleName AppOps docker { throw 'the database must not be touched' }
        Mock -ModuleName AppOps Get-AzStorageBlobContent {
            $Blob -like '*manifest.json' ? '{"sha256":"0000","tables":{}}' : 'dump' | Set-Content $Destination
        }
    }
    It 'takes the newest finished backup, and stops before the database when the file is damaged' {
        { Restore-AppDatabase -AccountName x } | Should -Throw "Backup $newest is damaged*"
        Should -Invoke -ModuleName AppOps docker -Times 0
    }
    It 'says so when the backup does not exist' {
        { Restore-AppDatabase -AccountName x -Name 20200101T000000Z } | Should -Throw 'There is no finished backup called 20200101T000000Z.'
    }
    It 'says so when there are no backups' {
        Mock -ModuleName AppOps Get-AzStorageBlob { }
        { Restore-AppDatabase -AccountName x } | Should -Throw 'There is no finished backup.'
    }
}

Describe 'Signing in to the backup account' {
    It 'uses the VM identity, not a key' {
        Mock -ModuleName AppOps Connect-AzAccount { }
        Mock -ModuleName AppOps New-AzStorageContext { 'context' }
        InModuleScope AppOps { Connect-BackupStorage myaccount } | Should -Be 'context'
        Should -Invoke -ModuleName AppOps Connect-AzAccount -Times 1 -ParameterFilter { "$args" -match 'Identity' }
        Should -Invoke -ModuleName AppOps New-AzStorageContext -Times 1 -ParameterFilter { "$args" -match 'UseConnectedAccount' -and "$args" -notmatch 'Key' }
    }
}

Describe 'Health' {
    BeforeEach {
        Mock -ModuleName AppOps Invoke-RestMethod { [pscustomobject]@{ status = 'ok'; database = 'ok' } }
        Mock -ModuleName AppOps Get-CertificateDaysLeft { 60 }
        Mock -ModuleName AppOps Get-DiskFreePercent { 70 }
        Mock -ModuleName AppOps Get-AzStorageBlob { Get-Blob "$(Get-Name 3)/manifest.json" }
        function Get-Failed { (Test-AppHealth -Url https://example.test -AccountName x | Where-Object Ok -EQ $false).Check }
    }
    It 'passes when all is well' { Get-Failed | Should -BeNullOrEmpty }
    It 'reports every failure, not only the first' {
        Mock -ModuleName AppOps Invoke-RestMethod { throw 'connection refused' }
        Mock -ModuleName AppOps Get-DiskFreePercent { 4 }
        Get-Failed | Should -Be 'app', 'disk'
    }
    It 'fails when the certificate is about to run out' {
        Mock -ModuleName AppOps Get-CertificateDaysLeft { 5 }
        Get-Failed | Should -Be 'certificate'
    }
    It 'fails when the last backup is too old' {
        Mock -ModuleName AppOps Get-AzStorageBlob { Get-Blob "$(Get-Name 27)/manifest.json" }
        Get-Failed | Should -Be 'backup'
    }
    It 'does not count a backup that never finished' {
        Mock -ModuleName AppOps Get-AzStorageBlob { Get-Blob "$(Get-Name 1)/db.dump" }
        Get-Failed | Should -Be 'backup'
    }
}

Describe 'Patch report' {
    BeforeAll {
        $fine = @{ vm = 'vm-a'; assessedAt = [datetime]::UtcNow.AddDays(-1); status = 'Succeeded'; critical = 0; security = 0; other = 4; rebootPending = $false }
    }
    It 'says <expected>' -ForEach @(
        @{ change = @{}; expected = '' }
        @{ change = @{ critical = 1; security = 2 }; expected = '3 critical or security updates waiting' }
        @{ change = @{ assessedAt = [datetime]::UtcNow.AddDays(-9) }; expected = 'not assessed for more than 7 days' }
        @{ change = @{ status = 'Failed'; rebootPending = $true }; expected = "the last assessment ended as 'Failed'; needs a reboot to finish" }
    ) {
        $row = $fine.Clone()
        $change.Keys | ForEach-Object { $row[$_] = $change[$_] }
        Mock -ModuleName AppOps Search-AzGraph { [pscustomobject]$row }.GetNewClosure()
        (Get-PatchReport).Attention | Should -Be $expected
    }
}

Describe 'Cost' {
    BeforeAll {
        function Get-Price($Price, $Product = 'Virtual Machines Basv2 Series', $Sku = 'B2als v2') {
            [pscustomobject]@{ retailPrice = $Price; productName = $Product; skuName = $Sku; tierMinimumUnits = 0 }
        }
        $items = Join-Path $TestDrive 'items.json'
        '[{"item":"IP","unitsPerMonth":730,"filter":"one"},{"item":"Disk","unitsPerMonth":1,"filter":"one"}]' | Set-Content $items
    }
    It 'adds up a month and leaves out Windows, spot and Cloud Services prices' {
        Mock -ModuleName AppOps Invoke-RestMethod {
            [pscustomobject]@{ Items = @((Get-Price 0.01), (Get-Price 0.02 'Virtual Machines Basv2 Series Windows'), (Get-Price 0.002 -Sku 'B2als v2 Spot'), (Get-Price 0.03 'Basv2 Series Cloud Services')) }
        }
        $r = Get-CostEstimate -VmSize a, b -ItemsPath $items
        $r.VmSize | Should -Be 'a', 'b'
        $r[0].Vm | Should -Be 7.3
        $r[0].Total | Should -Be 14.61  # 7.30 for the VM, 7.30 for the IP, 0.01 for the disk
    }
    It 'stops when the price list has no clear answer' {
        Mock -ModuleName AppOps Invoke-RestMethod { [pscustomobject]@{ Items = @((Get-Price 0.01), (Get-Price 0.05)) } }
        { Get-CostEstimate -ItemsPath $items } | Should -Throw 'Expected one price for*Found 2.'
    }
}

Describe 'Safety' {
    It 'has no command that deletes or changes Azure resources' {
        $source = Get-Content "$PSScriptRoot/../../ops/AppOps/AppOps.psm1" -Raw
        [regex]::Matches($source, '\b(Remove|Stop|Update|Set|Restart)-Az\w+').Value | Sort-Object -Unique | Should -Be 'Set-AzStorageBlobContent'
    }
}
