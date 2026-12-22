terraform {
  required_version = ">= 1.9"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
  }
  # Which storage account holds the state is given at init: see docs/runbook.md.
  backend "azurerm" {}
}

provider "azurerm" {
  features {
    recovery_service {
      vm_backup_stop_protection_and_retain_data_on_destroy = true # never delete backups with the server
    }
  }
  storage_use_azuread = true # the backup account has its shared keys turned off
}
