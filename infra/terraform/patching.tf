# Sunday 03:00 UTC, after the nightly backup at 01:30 and the VM backup at 02:00.
resource "azurerm_maintenance_configuration" "patches" {
  name                     = "mc-${local.name}"
  resource_group_name      = azurerm_resource_group.app.name
  location                 = var.location
  scope                    = "InGuestPatch"
  in_guest_user_patch_mode = "User"
  tags                     = local.tags

  window {
    start_date_time = "2027-01-03 03:00"
    duration        = "02:00"
    time_zone       = "UTC"
    recur_every     = "1Week Sunday"
  }

  install_patches {
    reboot = "IfRequired"
    linux {
      classifications_to_include = ["Critical", "Security"]
    }
  }
}

resource "azurerm_maintenance_assignment_virtual_machine" "app" {
  location                     = var.location
  maintenance_configuration_id = azurerm_maintenance_configuration.patches.id
  virtual_machine_id           = azurerm_linux_virtual_machine.app.id
}
