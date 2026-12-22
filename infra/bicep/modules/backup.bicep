param name string
param location string
param tags object
param accountName string
param subnetId string
param vmName string
param vmPrincipalId string
param operatorsGroupId string

var blobDataContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
var backupOperator = '00c29273-979b-4161-815c-10b084fb9324'

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' existing = {
  name: vmName
}

// Database backups, written every night by the VM. Copied to the paired region by Azure.
resource account 'Microsoft.Storage/storageAccounts@2024-01-01' = {
  name: accountName
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: { name: 'Standard_GRS' }
  properties: {
    accessTier: 'Hot'
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowSharedKeyAccess: false // Entra ID sign-in only
    allowBlobPublicAccess: false
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'
      virtualNetworkRules: [{ id: subnetId, action: 'Allow' }]
    }
  }

  resource blobs 'blobServices' = {
    name: 'default'
    properties: {
      isVersioningEnabled: true // an overwritten or deleted backup can be brought back
      deleteRetentionPolicy: { enabled: true, days: 30 }
      containerDeleteRetentionPolicy: { enabled: true, days: 30 }
    }

    resource container 'containers' = {
      name: 'database-backups'
      properties: { publicAccess: 'None' }
    }
  }

  resource lifecycle 'managementPolicies' = {
    name: 'default'
    dependsOn: [blobs]
    properties: {
      policy: {
        rules: [
          {
            name: 'age-out'
            enabled: true
            type: 'Lifecycle'
            definition: {
              filters: { blobTypes: ['blockBlob'], prefixMatch: ['database-backups/'] }
              actions: {
                baseBlob: {
                  tierToCool: { daysAfterModificationGreaterThan: 30 }
                  delete: { daysAfterModificationGreaterThan: 90 }
                }
                version: { delete: { daysAfterCreationGreaterThan: 90 } }
              }
            }
          }
        ]
      }
    }
  }
}

// The VM may use its backup container and nothing else. That includes deleting: soft delete keeps a copy for 30 days.
resource vmBackups 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: account::blobs::container
  name: guid(account::blobs::container.id, vmName, blobDataContributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataContributor)
    principalId: vmPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// The whole VM, for when the machine is the problem.
resource vault 'Microsoft.RecoveryServices/vaults@2024-04-01' = {
  name: 'rsv-${name}'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: {
    publicNetworkAccess: 'Enabled'
    // Backups can't be deleted before their time unless this is turned off first.
    securitySettings: { immutabilitySettings: { state: 'Unlocked' } }
    redundancySettings: { standardTierStorageRedundancy: 'GeoRedundant', crossRegionRestore: 'Enabled' }
  }

  resource daily 'backupPolicies' = {
    name: 'daily'
    properties: {
      backupManagementType: 'AzureIaasVM'
      policyType: 'V2' // needed for a VM with secure boot
      timeZone: 'UTC'
      schedulePolicy: {
        schedulePolicyType: 'SimpleSchedulePolicyV2'
        scheduleRunFrequency: 'Daily'
        dailySchedule: { scheduleRunTimes: ['2027-01-01T02:00:00Z'] }
      }
      retentionPolicy: {
        retentionPolicyType: 'LongTermRetentionPolicy'
        dailySchedule: {
          retentionTimes: ['2027-01-01T02:00:00Z']
          retentionDuration: { count: 14, durationType: 'Days' }
        }
        weeklySchedule: {
          daysOfTheWeek: ['Sunday']
          retentionTimes: ['2027-01-01T02:00:00Z']
          retentionDuration: { count: 8, durationType: 'Weeks' }
        }
      }
    }
  }
}

resource protectedVm 'Microsoft.RecoveryServices/vaults/backupFabrics/protectionContainers/protectedItems@2024-04-01' = {
  name: '${vault.name}/Azure/iaasvmcontainer;iaasvmcontainerv2;${resourceGroup().name};${vmName}/vm;iaasvmcontainerv2;${resourceGroup().name};${vmName}'
  properties: {
    protectedItemType: 'Microsoft.Compute/virtualMachines'
    policyId: vault::daily.id
    sourceResourceId: vm.id
  }
}

resource operators 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(operatorsGroupId)) {
  scope: vault
  name: guid(vault.id, operatorsGroupId, backupOperator)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', backupOperator)
    principalId: operatorsGroupId
    principalType: 'Group'
  }
}
