// The same server as infra/terraform, for a resource group that already exists.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

@allowed(['dev', 'test', 'prod', 'dr'])
param environment string = 'prod'

@description('Storage account for database backups. Has to be unique in all of Azure.')
@minLength(3)
@maxLength(24)
param backupAccountName string

@description('The app is served at https://<label>.<region>.cloudapp.azure.com.')
param dnsLabel string

@description('Azure wants a key to create the VM. Port 22 is closed, so it is only for emergencies.')
param adminSshPublicKey string

@description('Who hears about alerts and the budget.')
param alertEmail string

@description('Object ID of the Entra ID group that runs this app. Leave empty to give nobody access.')
param operatorsGroupId string = ''

param vmSize string = 'Standard_B2als_v2'

@description('Git tag or branch to run. Read on first boot only.')
param appVersion string = 'main'

param monthlyBudgetUsd int = 60

@description('First day of a month, not in the past when the budget is created.')
param budgetStart string = '2027-01-01T00:00:00Z'

var name = 'register-${environment}'
var domain = '${dnsLabel}.${location}.cloudapp.azure.com'
var tags = { app: 'register', environment: environment, owner: alertEmail }

module network 'modules/network.bicep' = {
  params: { name: name, location: location, tags: tags, dnsLabel: dnsLabel }
}

module vm 'modules/vm.bicep' = {
  params: {
    name: name
    location: location
    tags: tags
    vmSize: vmSize
    adminSshPublicKey: adminSshPublicKey
    nicId: network.outputs.nicId
    customData: replace(
      replace(
        replace(loadTextContent('../shared/cloud-init.yaml'), '__DOMAIN__', domain),
        '__BACKUP_ACCOUNT__',
        backupAccountName
      ),
      '__APP_VERSION__',
      appVersion
    )
  }
}

module backup 'modules/backup.bicep' = {
  params: {
    name: name
    location: location
    tags: tags
    accountName: backupAccountName
    subnetId: network.outputs.subnetId
    vmName: vm.outputs.name
    vmPrincipalId: vm.outputs.principalId
    operatorsGroupId: operatorsGroupId
  }
}

module monitoring 'modules/monitoring.bicep' = {
  params: {
    name: name
    location: location
    tags: tags
    vmName: vm.outputs.name
    alertEmail: alertEmail
    monthlyBudgetUsd: monthlyBudgetUsd
    budgetStart: budgetStart
    operatorsGroupId: operatorsGroupId
  }
}

output url string = 'https://${domain}'
output vmName string = vm.outputs.name
