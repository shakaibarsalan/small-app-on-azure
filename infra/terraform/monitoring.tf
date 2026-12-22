resource "azurerm_log_analytics_workspace" "app" {
  name                = "log-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  location            = var.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 1 # a noisy log can't run up the bill
  tags                = local.tags
}

resource "azurerm_monitor_data_collection_rule" "vm" {
  name                = "dcr-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  location            = var.location
  kind                = "Linux"
  tags                = local.tags

  destinations {
    log_analytics {
      name                  = "logs"
      workspace_resource_id = azurerm_log_analytics_workspace.app.id
    }
  }
  data_sources {
    performance_counter {
      name                          = "disk-and-memory"
      streams                       = ["Microsoft-Perf"]
      sampling_frequency_in_seconds = 300
      counter_specifiers            = ["\\Logical Disk(*)\\% Used Space", "\\Memory(*)\\% Used Memory"]
    }
    syslog {
      name           = "services"
      streams        = ["Microsoft-Syslog"]
      facility_names = ["daemon", "syslog"]
      log_levels     = ["Info", "Notice", "Warning", "Error", "Critical", "Alert", "Emergency"]
    }
  }
  data_flow {
    streams      = ["Microsoft-Perf", "Microsoft-Syslog"]
    destinations = ["logs"]
  }
}

resource "azurerm_monitor_data_collection_rule_association" "vm" {
  name                    = "vm"
  target_resource_id      = azurerm_linux_virtual_machine.app.id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.vm.id
}

resource "azurerm_monitor_action_group" "email" {
  name                = "ag-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  short_name          = "register"
  tags                = local.tags

  email_receiver {
    name          = "owner"
    email_address = var.alert_email
  }
}

resource "azurerm_monitor_metric_alert" "vm" {
  for_each = {
    vm-down  = { metric = "VmAvailabilityMetric", operator = "LessThan", threshold = 1, window = "PT5M", severity = 1 }
    cpu-high = { metric = "Percentage CPU", operator = "GreaterThan", threshold = 85, window = "PT30M", severity = 3 }
  }
  name                = "${each.key}-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  scopes              = [azurerm_linux_virtual_machine.app.id]
  severity            = each.value.severity
  window_size         = each.value.window
  frequency           = "PT5M"
  tags                = local.tags

  criteria {
    metric_namespace = "Microsoft.Compute/virtualMachines"
    metric_name      = each.value.metric
    aggregation      = "Average"
    operator         = each.value.operator
    threshold        = each.value.threshold
  }
  action {
    action_group_id = azurerm_monitor_action_group.email.id
  }
}

# The queries are in infra/shared/alerts. Two look for bad lines, one for a good line that is missing.
resource "azurerm_monitor_scheduled_query_rules_alert_v2" "logs" {
  for_each = {
    disk-nearly-full = { severity = 2, every = "PT15M", window = "PT15M", look_back = null, operator = "GreaterThan", threshold = 0 }
    app-unhealthy    = { severity = 1, every = "PT5M", window = "PT15M", look_back = null, operator = "GreaterThan", threshold = 1 }
    no-recent-backup = { severity = 1, every = "PT1H", window = "P1D", look_back = "P2D", operator = "LessThan", threshold = 1 }
  }
  name                      = "${each.key}-${local.name}"
  resource_group_name       = azurerm_resource_group.app.name
  location                  = var.location
  scopes                    = [azurerm_log_analytics_workspace.app.id]
  severity                  = each.value.severity
  evaluation_frequency      = each.value.every
  window_duration           = each.value.window
  query_time_range_override = each.value.look_back
  auto_mitigation_enabled   = true
  tags                      = local.tags

  criteria {
    query                   = file("${path.module}/../shared/alerts/${each.key}.kql")
    time_aggregation_method = "Count"
    operator                = each.value.operator
    threshold               = each.value.threshold
  }
  action {
    action_groups = [azurerm_monitor_action_group.email.id]
  }
}

resource "azurerm_consumption_budget_resource_group" "monthly" {
  name              = "budget-${local.name}"
  resource_group_id = azurerm_resource_group.app.id
  amount            = var.monthly_budget_usd
  time_grain        = "Monthly"

  time_period {
    start_date = var.budget_start
  }
  dynamic "notification" {
    for_each = { Actual = 80, Forecasted = 100 }
    content {
      threshold_type = notification.key
      threshold      = notification.value
      operator       = "GreaterThan"
      contact_emails = [var.alert_email]
    }
  }
}
