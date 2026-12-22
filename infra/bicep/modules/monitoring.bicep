param name string
param location string
param tags object
param vmName string
param alertEmail string
param monthlyBudgetUsd int
param budgetStart string
param operatorsGroupId string

var virtualMachineContributor = '9980e02c-c2be-4d73-94e8-173b1dc7cf3c'
var monitoringReader = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' existing = {
  name: vmName
}

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-${name}'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
    workspaceCapping: { dailyQuotaGb: 1 } // a noisy log can't run up the bill
  }
}

resource collect 'Microsoft.Insights/dataCollectionRules@2023-03-11' = {
  name: 'dcr-${name}'
  location: location
  tags: tags
  kind: 'Linux'
  properties: {
    destinations: { logAnalytics: [{ name: 'logs', workspaceResourceId: logs.id }] }
    dataSources: {
      performanceCounters: [
        {
          name: 'disk-and-memory'
          streams: ['Microsoft-Perf']
          samplingFrequencyInSeconds: 300
          counterSpecifiers: ['\\Logical Disk(*)\\% Used Space', '\\Memory(*)\\% Used Memory']
        }
      ]
      syslog: [
        {
          name: 'services'
          streams: ['Microsoft-Syslog']
          facilityNames: ['daemon', 'syslog']
          logLevels: ['Info', 'Notice', 'Warning', 'Error', 'Critical', 'Alert', 'Emergency']
        }
      ]
    }
    dataFlows: [{ streams: ['Microsoft-Perf', 'Microsoft-Syslog'], destinations: ['logs'] }]
  }
}

resource collectFromVm 'Microsoft.Insights/dataCollectionRuleAssociations@2023-03-11' = {
  scope: vm
  name: 'vm'
  properties: { dataCollectionRuleId: collect.id }
}

resource email 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-${name}'
  location: 'global'
  tags: tags
  properties: {
    enabled: true
    groupShortName: 'register'
    emailReceivers: [{ name: 'owner', emailAddress: alertEmail, useCommonAlertSchema: false }]
  }
}

var metricAlerts = [
  { name: 'vm-down', metric: 'VmAvailabilityMetric', operator: 'LessThan', threshold: 1, window: 'PT5M', severity: 1 }
  { name: 'cpu-high', metric: 'Percentage CPU', operator: 'GreaterThan', threshold: 85, window: 'PT30M', severity: 3 }
]

resource vmAlerts 'Microsoft.Insights/metricAlerts@2018-03-01' = [
  for a in metricAlerts: {
    name: '${a.name}-${name}'
    location: 'global'
    tags: tags
    properties: {
      enabled: true
      scopes: [vm.id]
      severity: a.severity
      windowSize: a.window
      evaluationFrequency: 'PT5M'
      autoMitigate: true
      criteria: {
        'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
        allOf: [
          {
            name: 'main'
            criterionType: 'StaticThresholdCriterion'
            metricNamespace: 'Microsoft.Compute/virtualMachines'
            metricName: a.metric
            timeAggregation: 'Average'
            operator: a.operator
            threshold: a.threshold
          }
        ]
      }
      actions: [{ actionGroupId: email.id }]
    }
  }
]

// The queries are in infra/shared/alerts. Each one returns rows only when something is wrong.
var logAlerts = [
  {
    name: 'disk-nearly-full'
    query: loadTextContent('../../shared/alerts/disk-nearly-full.kql')
    severity: 2
    every: 'PT15M'
    window: 'PT15M'
    lookBack: null
    threshold: 0
  }
  {
    name: 'app-unhealthy'
    query: loadTextContent('../../shared/alerts/app-unhealthy.kql')
    severity: 1
    every: 'PT5M'
    window: 'PT15M'
    lookBack: null
    threshold: 1
  }
  {
    name: 'no-recent-backup'
    query: loadTextContent('../../shared/alerts/no-recent-backup.kql')
    severity: 1
    every: 'PT1H'
    window: 'P1D'
    lookBack: 'P2D'
    threshold: 0
  }
]

resource alerts 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = [
  for a in logAlerts: {
    name: '${a.name}-${name}'
    location: location
    tags: tags
    kind: 'LogAlert'
    properties: {
      enabled: true
      scopes: [logs.id]
      severity: a.severity
      evaluationFrequency: a.every
      windowSize: a.window
      overrideQueryTimeRange: a.lookBack
      autoMitigate: true
      criteria: {
        allOf: [{ query: a.query, timeAggregation: 'Count', operator: 'GreaterThan', threshold: a.threshold }]
      }
      actions: { actionGroups: [email.id] }
    }
  }
]

resource budget 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: 'budget-${name}'
  properties: {
    category: 'Cost'
    amount: monthlyBudgetUsd
    timeGrain: 'Monthly'
    timePeriod: { startDate: budgetStart }
    notifications: {
      Actual: {
        enabled: true
        thresholdType: 'Actual'
        threshold: 80
        operator: 'GreaterThan'
        contactEmails: [alertEmail]
      }
      Forecasted: {
        enabled: true
        thresholdType: 'Forecasted'
        threshold: 100
        operator: 'GreaterThan'
        contactEmails: [alertEmail]
      }
    }
  }
}

// People get roles through one Entra ID group, never one by one.
resource operateVm 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(operatorsGroupId)) {
  scope: vm
  name: guid(vm.id, operatorsGroupId, virtualMachineContributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', virtualMachineContributor)
    principalId: operatorsGroupId
    principalType: 'Group'
  }
}

resource readMonitoring 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(operatorsGroupId)) {
  name: guid(resourceGroup().id, operatorsGroupId, monitoringReader)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', monitoringReader)
    principalId: operatorsGroupId
    principalType: 'Group'
  }
}
