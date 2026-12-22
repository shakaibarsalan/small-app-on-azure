resource "azurerm_linux_virtual_machine" "app" {
  name                  = "vm-${local.name}"
  resource_group_name   = azurerm_resource_group.app.name
  location              = var.location
  size                  = var.vm_size
  network_interface_ids = [azurerm_network_interface.app.id]
  secure_boot_enabled   = true
  vtpm_enabled          = true
  tags                  = local.tags

  admin_username                  = "azureadmin"
  disable_password_authentication = true

  # Updates are installed by the maintenance window in patching.tf and at no other time.
  patch_mode                                             = "AutomaticByPlatform"
  patch_assessment_mode                                  = "AutomaticByPlatform"
  bypass_platform_safety_checks_on_user_schedule_enabled = true

  custom_data = base64encode(replace(replace(replace(file("${path.module}/../shared/cloud-init.yaml"),
    "__DOMAIN__", local.domain),
    "__BACKUP_ACCOUNT__", var.backup_account_name),
  "__APP_VERSION__", var.app_version))

  admin_ssh_key {
    username   = "azureadmin"
    public_key = var.admin_ssh_public_key
  }

  identity {
    type = "SystemAssigned"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 32
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  boot_diagnostics {}

  lifecycle {
    # Only the first boot reads it. Without this, editing the script would replace the server and its data.
    ignore_changes = [custom_data]
  }
}

resource "azurerm_virtual_machine_extension" "monitor_agent" {
  name                       = "AzureMonitorLinuxAgent"
  virtual_machine_id         = azurerm_linux_virtual_machine.app.id
  publisher                  = "Microsoft.Azure.Monitor"
  type                       = "AzureMonitorLinuxAgent"
  type_handler_version       = "1.33"
  auto_upgrade_minor_version = true
  automatic_upgrade_enabled  = true
  tags                       = local.tags
}
