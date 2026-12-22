param name string
param location string
param tags object
param vmSize string
param adminSshPublicKey string
param nicId string
param customData string

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: 'vm-${name}'
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    hardwareProfile: { vmSize: vmSize }
    securityProfile: {
      securityType: 'TrustedLaunch'
      uefiSettings: { secureBootEnabled: true, vTpmEnabled: true }
    }
    osProfile: {
      computerName: 'vm-${name}'
      adminUsername: 'azureadmin'
      customData: base64(customData)
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: { publicKeys: [{ path: '/home/azureadmin/.ssh/authorized_keys', keyData: adminSshPublicKey }] }
        // Updates are installed by the maintenance window below and at no other time.
        patchSettings: {
          patchMode: 'AutomaticByPlatform'
          assessmentMode: 'AutomaticByPlatform'
          automaticByPlatformSettings: { bypassPlatformSafetyChecksOnUserSchedule: true }
        }
      }
    }
    storageProfile: {
      imageReference: { publisher: 'Canonical', offer: 'ubuntu-24_04-lts', sku: 'server', version: 'latest' }
      osDisk: {
        createOption: 'FromImage'
        caching: 'ReadWrite'
        diskSizeGB: 32
        managedDisk: { storageAccountType: 'StandardSSD_LRS' }
      }
    }
    networkProfile: { networkInterfaces: [{ id: nicId }] }
    diagnosticsProfile: { bootDiagnostics: { enabled: true } }
  }

  resource monitorAgent 'extensions' = {
    name: 'AzureMonitorLinuxAgent'
    location: location
    tags: tags
    properties: {
      publisher: 'Microsoft.Azure.Monitor'
      type: 'AzureMonitorLinuxAgent'
      typeHandlerVersion: '1.33'
      autoUpgradeMinorVersion: true
      enableAutomaticUpgrade: true
    }
  }
}

// Sunday 03:00 UTC, after the nightly backup at 01:30 and the VM backup at 02:00.
resource patches 'Microsoft.Maintenance/maintenanceConfigurations@2023-04-01' = {
  name: 'mc-${name}'
  location: location
  tags: tags
  properties: {
    maintenanceScope: 'InGuestPatch'
    extensionProperties: { InGuestPatchMode: 'User' }
    maintenanceWindow: {
      startDateTime: '2027-01-03 03:00'
      duration: '02:00'
      timeZone: 'UTC'
      recurEvery: '1Week Sunday'
    }
    installPatches: {
      rebootSetting: 'IfRequired'
      linuxParameters: { classificationsToInclude: ['Critical', 'Security'] }
    }
  }
}

resource patchAssignment 'Microsoft.Maintenance/configurationAssignments@2023-04-01' = {
  scope: vm
  name: 'patches'
  location: location
  properties: { maintenanceConfigurationId: patches.id }
}

output name string = vm.name
output principalId string = vm.identity.principalId
