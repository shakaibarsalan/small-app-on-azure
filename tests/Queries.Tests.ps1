# Checks every query with Microsoft's own KQL parser: syntax, table and column names, types. No Azure needed.
# It can't show that a query finds the right things in a real workspace.
BeforeDiscovery {
    $queries = Get-ChildItem "$PSScriptRoot/../infra/shared/alerts/*.kql", "$PSScriptRoot/../ops/AppOps/queries/*.kql" |
        ForEach-Object { @{ name = $_.Name; path = $_.FullName } }
}

BeforeAll {
    $version = '12.4.1'
    $folder = "$PSScriptRoot/../out/kusto-$version"
    if (-not (Test-Path $folder)) {
        $zip = "$TestDrive/kusto.zip"
        Invoke-WebRequest "https://www.nuget.org/api/v2/package/Microsoft.Azure.Kusto.Language/$version" -OutFile $zip
        Expand-Archive $zip $folder
    }
    Add-Type -Path (Get-ChildItem "$folder/lib/netstandard2.0/Kusto.Language.dll")
    # The columns these queries may use, as documented for each table.
    $tables = @(
        '(TimeGenerated: datetime, Computer: string, ObjectName: string, CounterName: string, InstanceName: string, CounterValue: real)' | ForEach-Object { [Kusto.Language.Symbols.TableSymbol]::From($_).WithName('Perf') }
        '(TimeGenerated: datetime, Computer: string, Facility: string, SeverityLevel: string, ProcessName: string, SyslogMessage: string)' | ForEach-Object { [Kusto.Language.Symbols.TableSymbol]::From($_).WithName('Syslog') }
        foreach ($name in 'resources', 'patchassessmentresources') {
            [Kusto.Language.Symbols.TableSymbol]::From('(id: string, name: string, type: string, location: string, resourceGroup: string, sku: dynamic, tags: dynamic, properties: dynamic)').WithName($name)
        }
    )
    $database = [Kusto.Language.Symbols.DatabaseSymbol]::new('db', [Kusto.Language.Symbols.Symbol[]]$tables)
    $globals = [Kusto.Language.GlobalState]::Default.WithDatabase($database)
    function Get-Problem([string]$Query) {
        [Kusto.Language.KustoCode]::ParseAndAnalyze($Query, $globals).GetDiagnostics() | ForEach-Object Message
    }
}

Describe 'Queries' {
    It '<name> is valid' -ForEach $queries { Get-Problem (Get-Content $path -Raw) | Should -BeNullOrEmpty }
    It 'would notice a wrong column' { Get-Problem 'Syslog | where Proces == "x"' | Should -Not -BeNullOrEmpty }
}
