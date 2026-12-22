# Database backups, written every night by the VM. Copied to the paired region by Azure.
resource "azurerm_storage_account" "backups" {
  name                            = var.backup_account_name
  resource_group_name             = azurerm_resource_group.app.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "GRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false # Entra ID sign-in only
  allow_nested_items_to_be_public = false
  tags                            = local.tags

  blob_properties {
    versioning_enabled = true # an overwritten or deleted backup can be brought back
    delete_retention_policy {
      days = 30
    }
    container_delete_retention_policy {
      days = 30
    }
  }

  network_rules {
    default_action             = "Deny"
    bypass                     = ["AzureServices"]
    virtual_network_subnet_ids = [azurerm_subnet.app.id]
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_storage_container" "backups" {
  name               = "database-backups"
  storage_account_id = azurerm_storage_account.backups.id

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_storage_management_policy" "backups" {
  storage_account_id = azurerm_storage_account.backups.id

  rule {
    name    = "age-out"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["database-backups/"]
    }
    actions {
      base_blob {
        tier_to_cool_after_days_since_modification_greater_than = 30
        delete_after_days_since_modification_greater_than       = 90
      }
      version {
        delete_after_days_since_creation = 90
      }
    }
  }
}

# The whole VM, for when the machine is the problem.
resource "azurerm_recovery_services_vault" "app" {
  name                         = "rsv-${local.name}"
  resource_group_name          = azurerm_resource_group.app.name
  location                     = var.location
  sku                          = "Standard"
  storage_mode_type            = "GeoRedundant"
  cross_region_restore_enabled = true
  immutability                 = "Unlocked" # backups can't be deleted before their time unless this is turned off first
  tags                         = local.tags
}

resource "azurerm_backup_policy_vm" "daily" {
  name                = "daily"
  resource_group_name = azurerm_resource_group.app.name
  recovery_vault_name = azurerm_recovery_services_vault.app.name
  policy_type         = "V2" # needed for a VM with secure boot

  backup {
    frequency = "Daily"
    time      = "02:00"
  }
  retention_daily {
    count = 14
  }
  retention_weekly {
    count    = 8
    weekdays = ["Sunday"]
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_backup_protected_vm" "app" {
  resource_group_name = azurerm_resource_group.app.name
  recovery_vault_name = azurerm_recovery_services_vault.app.name
  source_vm_id        = azurerm_linux_virtual_machine.app.id
  backup_policy_id    = azurerm_backup_policy_vm.daily.id

  lifecycle {
    prevent_destroy = true
    # A rebuilt server has the same name and so the same ID. Without this, Terraform would want to
    # drop the old server's backups along with it.
    ignore_changes = [source_vm_id]
  }
}
