locals {
  name   = "register-${var.environment}"
  domain = "${var.dns_label}.${var.location}.cloudapp.azure.com"
  tags   = { app = "register", environment = var.environment, owner = var.alert_email }
}

resource "azurerm_resource_group" "app" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}

output "url" {
  value = "https://${local.domain}"
}

output "vm_name" {
  value = azurerm_linux_virtual_machine.app.name
}

output "vm_id" {
  value = azurerm_linux_virtual_machine.app.id
}
