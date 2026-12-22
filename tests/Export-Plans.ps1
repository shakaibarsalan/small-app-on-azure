# Writes what Terraform and Bicep would create to out/, without an Azure account.
# Needs terraform, bicep and the PSRule.Rules.Azure module, which can work out a template's values offline.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Resolve-Path "$PSScriptRoot/.."
$out = New-Item -ItemType Directory -Force "$root/out"

$plans = terraform "-chdir=$root/infra/terraform" test -json -verbose | ConvertFrom-Json -Depth 100 | Where-Object { $_.type -eq 'test_plan' -and $_.'@testrun' -eq 'defaults' }
if (@($plans).Count -ne 1) { throw "expected one plan for the 'defaults' test run, found $(@($plans).Count)" }
$plans.test_plan | ConvertTo-Json -Depth 100 | Set-Content "$out/terraform-plan.json"

bicep build-params "$root/infra/bicep/example.bicepparam" --outfile "$out/parameters.json"
bicep build "$root/infra/bicep/main.bicep" --outfile "$out/main.json"
Import-Module PSRule.Rules.Azure
$group = @{ name = 'rg-register-prod'; location = 'eastus' }
$null = Export-AzRuleTemplateData -TemplateFile "$out/main.json" -ParameterFile "$out/parameters.json" -ResourceGroup $group -OutputPath "$out/bicep-resources.json"
Write-Output "terraform: $(@($plans.test_plan.resource_changes).Count) resources, bicep: $(@(Get-Content "$out/bicep-resources.json" -Raw | ConvertFrom-Json).Count)"
