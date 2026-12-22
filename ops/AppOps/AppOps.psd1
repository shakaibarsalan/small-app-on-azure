@{
    RootModule        = 'AppOps.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '5f0a5f0e-6f0c-4a55-9a0b-0f5e3b1c7a41'
    Author            = 'Muhammad Shakaib Arsalan'
    Description       = 'Backup, restore, health, patch and cost checks for the equipment register.'
    PowerShellVersion = '7.4'
    FunctionsToExport = 'Backup-AppDatabase', 'Restore-AppDatabase', 'Test-AppBackup', 'Test-AppHealth', 'Get-PatchReport', 'Find-UnusedResource', 'Get-CostEstimate'
    CmdletsToExport   = @()
    AliasesToExport   = @()
    VariablesToExport = @()
}
