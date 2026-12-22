# The VM may use its backup container and nothing else. That includes deleting: soft delete keeps a copy for 30 days.
resource "azurerm_role_assignment" "vm_backups" {
  scope                = azurerm_storage_container.backups.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_linux_virtual_machine.app.identity[0].principal_id
}

# People get roles through one Entra ID group, never one by one.
locals {
  operator_roles = var.operators_group_id == "" ? {} : {
    "Virtual Machine Contributor" = azurerm_linux_virtual_machine.app.id
    "Backup Operator"             = azurerm_recovery_services_vault.app.id
    "Monitoring Reader"           = azurerm_resource_group.app.id
  }
}

resource "azurerm_role_assignment" "operators" {
  for_each             = local.operator_roles
  scope                = each.value
  role_definition_name = each.key
  principal_id         = var.operators_group_id
  principal_type       = "Group"
}
