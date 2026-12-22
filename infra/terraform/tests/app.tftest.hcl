# Runs without an Azure account: the provider is a mock, so this checks what we ask for, not what Azure says.
mock_provider "azurerm" {}

variables {
  backup_account_name  = "registerbackupsexample"
  dns_label            = "register-example"
  admin_ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFR/rSEaNPqyjb7pX+OEcNn4nxt9y83DRMQSMRZ6HEPi example"
  alert_email          = "ops@example.com"
  operators_group_id   = "00000000-0000-0000-0000-000000000001"
}

run "defaults" {
  command = plan

  assert {
    condition     = alltrue([for r in azurerm_network_security_group.app.security_rule : toset(r.destination_port_ranges) == toset(["80", "443"]) if r.direction == "Inbound" && r.access == "Allow"])
    error_message = "Only the website may be open."
  }
  assert {
    condition     = azurerm_linux_virtual_machine.app.disable_password_authentication && azurerm_linux_virtual_machine.app.secure_boot_enabled
    error_message = "The VM must use a key and secure boot."
  }
  assert {
    condition     = !azurerm_storage_account.backups.shared_access_key_enabled && azurerm_storage_account.backups.network_rules[0].default_action == "Deny"
    error_message = "Backups must be reachable only with an Entra ID sign-in and only from the app's subnet."
  }
  assert {
    condition     = azurerm_storage_account.backups.account_replication_type == "GRS"
    error_message = "Backups must survive the loss of a region."
  }
  assert {
    condition     = strcontains(base64decode(azurerm_linux_virtual_machine.app.custom_data), "DOMAIN=register-example.eastus.cloudapp.azure.com")
    error_message = "The VM is not told its own address."
  }
  assert {
    condition     = !can(regex("__[A-Z_]+__", base64decode(azurerm_linux_virtual_machine.app.custom_data)))
    error_message = "A placeholder in cloud-init.yaml was not replaced."
  }
  assert {
    condition     = length(azurerm_role_assignment.operators) == 3
    error_message = "The operators group should get its three roles."
  }
}

run "nobody_gets_access_without_a_group" {
  command = plan
  variables {
    operators_group_id = ""
  }
  assert {
    condition     = length(azurerm_role_assignment.operators) == 0
    error_message = "No group, no roles."
  }
}

run "bad_input_is_refused" {
  command = plan
  variables {
    backup_account_name = "Not-Valid"
    alert_email         = "nobody"
    environment         = "production"
  }
  expect_failures = [var.backup_account_name, var.alert_email, var.environment]
}
