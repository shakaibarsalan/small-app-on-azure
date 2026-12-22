# Terraform and Bicep describe the same server. This compares what each of them would create, so that a change
# made in one and forgotten in the other fails here. It reads the files written by tests/Export-Plans.ps1.
BeforeDiscovery {
    # What is compared: a name, where it is in the Terraform plan, and where it is in the expanded Bicep template.
    $same = @(
        @{ what = 'VM size'; tf = { (Tf linux_virtual_machine).size }; bicep = { (Arm Compute/virtualMachines).properties.hardwareProfile.vmSize } }
        @{ what = 'VM image'; tf = { $i = (Tf linux_virtual_machine).source_image_reference[0]; $i.publisher, $i.offer, $i.sku, $i.version }; bicep = { $i = (Arm Compute/virtualMachines).properties.storageProfile.imageReference; $i.publisher, $i.offer, $i.sku, $i.version } }
        @{ what = 'first-boot script'; tf = { (Tf linux_virtual_machine).custom_data }; bicep = { (Arm Compute/virtualMachines).properties.osProfile.customData } }
        @{ what = 'secure boot'; tf = { (Tf linux_virtual_machine).secure_boot_enabled }; bicep = { (Arm Compute/virtualMachines).properties.securityProfile.uefiSettings.secureBootEnabled } }
        @{ what = 'password sign-in off'; tf = { (Tf linux_virtual_machine).disable_password_authentication }; bicep = { (Arm Compute/virtualMachines).properties.osProfile.linuxConfiguration.disablePasswordAuthentication } }
        @{ what = 'disk type and size'; tf = { $d = (Tf linux_virtual_machine).os_disk[0]; $d.storage_account_type, $d.disk_size_gb }; bicep = { $d = (Arm Compute/virtualMachines).properties.storageProfile.osDisk; $d.managedDisk.storageAccountType, $d.diskSizeGB } }
        @{ what = 'patch mode'; tf = { (Tf linux_virtual_machine).patch_mode }; bicep = { (Arm Compute/virtualMachines).properties.osProfile.linuxConfiguration.patchSettings.patchMode } }
        @{ what = 'patch window'; tf = { $w = (Tf maintenance_configuration).window[0]; $w.start_date_time, $w.duration, $w.recur_every, $w.time_zone }; bicep = { $w = (Arm Maintenance/maintenanceConfigurations).properties.maintenanceWindow; $w.startDateTime, $w.duration, $w.recurEvery, $w.timeZone } }
        @{ what = 'patch classes'; tf = { (Tf maintenance_configuration).install_patches[0].linux[0].classifications_to_include }; bicep = { (Arm Maintenance/maintenanceConfigurations).properties.installPatches.linuxParameters.classificationsToInclude } }
        @{ what = 'network range'; tf = { (Tf virtual_network).address_space; (Tf subnet).address_prefixes }; bicep = { $n = (Arm Network/virtualNetworks).properties; $n.addressSpace.addressPrefixes; $n.subnets[0].properties.addressPrefix } }
        @{ what = 'firewall rules'; tf = { (Tf network_security_group).security_rule | Sort-Object priority | ForEach-Object { "$($_.priority) $($_.name) $($_.direction) $($_.access) $($_.protocol) $($_.source_address_prefix) $($_.destination_port_ranges | Sort-Object)" } }; bicep = { (Arm Network/networkSecurityGroups).properties.securityRules | Sort-Object { $_.properties.priority } | ForEach-Object { $r = $_.properties; "$($r.priority) $($_.name) $($r.direction) $($r.access) $($r.protocol) $($r.sourceAddressPrefix) $($r.destinationPortRanges | Sort-Object)" } } }
        @{ what = 'DNS label'; tf = { (Tf public_ip).domain_name_label }; bicep = { (Arm Network/publicIPAddresses).properties.dnsSettings.domainNameLabel } }
        @{ what = 'backup copies'; tf = { $a = Tf storage_account; "$($a.account_tier)_$($a.account_replication_type)" }; bicep = { (Arm Storage/storageAccounts).sku.name } }
        @{ what = 'backup account rules'; tf = { $a = Tf storage_account; $a.min_tls_version, $a.shared_access_key_enabled, $a.allow_nested_items_to_be_public, $a.network_rules[0].default_action }; bicep = { $a = (Arm Storage/storageAccounts).properties; $a.minimumTlsVersion, $a.allowSharedKeyAccess, $a.allowBlobPublicAccess, $a.networkAcls.defaultAction } }
        @{ what = 'backup soft delete'; tf = { $b = (Tf storage_account).blob_properties[0]; $b.versioning_enabled, $b.delete_retention_policy[0].days }; bicep = { $b = (Arm Storage/storageAccounts/blobServices).properties; $b.isVersioningEnabled, $b.deleteRetentionPolicy.days } }
        @{ what = 'backup age-out'; tf = { $r = (Tf storage_management_policy).rule[0].actions[0].base_blob[0]; $r.tier_to_cool_after_days_since_modification_greater_than, $r.delete_after_days_since_modification_greater_than }; bicep = { $r = (Arm Storage/storageAccounts/managementPolicies).properties.policy.rules[0].definition.actions.baseBlob; $r.tierToCool.daysAfterModificationGreaterThan, $r.delete.daysAfterModificationGreaterThan } }
        @{ what = 'VM backups kept'; tf = { $p = Tf backup_policy_vm; $p.retention_daily[0].count, $p.retention_weekly[0].count }; bicep = { $p = (Arm RecoveryServices/vaults/backupPolicies).properties.retentionPolicy; $p.dailySchedule.retentionDuration.count, $p.weeklySchedule.retentionDuration.count } }
        @{ what = 'log retention and cap'; tf = { $l = Tf log_analytics_workspace; $l.retention_in_days, $l.daily_quota_gb }; bicep = { $l = (Arm OperationalInsights/workspaces).properties; $l.retentionInDays, $l.workspaceCapping.dailyQuotaGb } }
        @{ what = 'metric alerts'; tf = { Tf monitor_metric_alert | Sort-Object name | ForEach-Object { "$($_.name) $($_.criteria[0].metric_name) $($_.criteria[0].operator) $($_.criteria[0].threshold) $($_.window_size) $($_.severity) $($_.auto_mitigate)" } }; bicep = { Arm Insights/metricAlerts | Sort-Object name | ForEach-Object { $c = $_.properties.criteria.allOf[0]; "$($_.name) $($c.metricName) $($c.operator) $($c.threshold) $($_.properties.windowSize) $($_.properties.severity) $($_.properties.autoMitigate)" } } }
        @{ what = 'log alerts'; tf = { Tf monitor_scheduled_query_rules_alert_v2 | Sort-Object name | ForEach-Object { "$($_.name) $($_.criteria[0].operator) $($_.criteria[0].threshold) $($_.evaluation_frequency) $($_.window_duration) $($_.query_time_range_override) $($_.severity) $($_.criteria[0].query)" } }; bicep = { Arm Insights/scheduledQueryRules | Sort-Object name | ForEach-Object { $c = $_.properties.criteria.allOf[0]; "$($_.name) $($c.operator) $($c.threshold) $($_.properties.evaluationFrequency) $($_.properties.windowSize) $($_.properties.overrideQueryTimeRange) $($_.properties.severity) $($c.query)" } } }
        @{ what = 'who hears about alerts'; tf = { (Tf monitor_action_group).email_receiver.email_address }; bicep = { (Arm Insights/actionGroups).properties.emailReceivers.emailAddress } }
        @{ what = 'budget'; tf = { $b = Tf consumption_budget_resource_group; $b.amount; $b.notification | Sort-Object threshold_type | ForEach-Object { "$($_.threshold_type) $($_.threshold)" } }; bicep = { $b = (Arm Consumption/budgets).properties; $b.amount; $b.notifications.PSObject.Properties.Value | Sort-Object thresholdType | ForEach-Object { "$($_.thresholdType) $($_.threshold)" } } }
        @{ what = 'vault protection'; tf = { $v = Tf recovery_services_vault; $v.storage_mode_type, $v.immutability }; bicep = { $v = (Arm RecoveryServices/vaults).properties; $v.redundancySettings.standardTierStorageRedundancy, $v.securitySettings.immutabilitySettings.state } }
        @{ what = 'roles'; tf = { (Tf role_assignment).role_definition_name | ForEach-Object { $roles[$_] } | Sort-Object }; bicep = { (Arm Authorization/roleAssignments).properties.roleDefinitionId | ForEach-Object { ($_ -split '/')[-1] } | Sort-Object } }
        @{ what = 'names'; tf = { 'linux_virtual_machine', 'virtual_network', 'network_security_group', 'public_ip', 'network_interface', 'maintenance_configuration', 'storage_account', 'recovery_services_vault', 'log_analytics_workspace', 'monitor_data_collection_rule', 'monitor_action_group', 'consumption_budget_resource_group' | ForEach-Object { (Tf $_).name } }; bicep = { 'Compute/virtualMachines', 'Network/virtualNetworks', 'Network/networkSecurityGroups', 'Network/publicIPAddresses', 'Network/networkInterfaces', 'Maintenance/maintenanceConfigurations', 'Storage/storageAccounts', 'RecoveryServices/vaults', 'OperationalInsights/workspaces', 'Insights/dataCollectionRules', 'Insights/actionGroups', 'Consumption/budgets' | ForEach-Object { (Arm $_).name } } }
    )
}

BeforeAll {
    $plan = Get-Content "$PSScriptRoot/../out/terraform-plan.json" -Raw | ConvertFrom-Json
    $template = Get-Content "$PSScriptRoot/../out/bicep-resources.json" -Raw | ConvertFrom-Json
    function Tf([string]$Type) { $plan.resource_changes | Where-Object type -EQ "azurerm_$Type" | ForEach-Object { $_.change.after } }
    function Expand-Resource { process { $_; if ($_.PSObject.Properties['resources']) { $_.resources | Expand-Resource } } }  # children are listed inside their parent
    function Arm([string]$Type) { $template | Expand-Resource | Where-Object type -EQ "Microsoft.$Type" }
    $roles = @{  # Terraform takes a role's name, Bicep its ID
        'Storage Blob Data Contributor' = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
        'Virtual Machine Contributor'   = '9980e02c-c2be-4d73-94e8-173b1dc7cf3c'
        'Backup Operator'               = '00c29273-979b-4161-815c-10b084fb9324'
        'Monitoring Reader'             = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
    }
}

Describe 'Terraform and Bicep agree on' {
    It '<what>' -ForEach $same {
        $fromTerraform, $fromBicep = @(& $tf), @(& $bicep)
        $fromTerraform | Should -Not -BeNullOrEmpty
        $fromBicep | Should -Be $fromTerraform
    }
}
