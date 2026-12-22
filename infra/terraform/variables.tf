variable "location" {
  type        = string
  default     = "eastus"
  description = "Azure region."
}

variable "environment" {
  type        = string
  default     = "prod"
  description = "Goes into names and tags."
  validation {
    condition     = contains(["dev", "test", "prod", "dr"], var.environment)
    error_message = "Use dev, test, prod or dr."
  }
}

variable "backup_account_name" {
  type        = string
  description = "Storage account for database backups. Has to be unique in all of Azure."
  validation {
    condition     = can(regex("^[a-z0-9]{3,24}$", var.backup_account_name))
    error_message = "3 to 24 lowercase letters and digits."
  }
}

variable "dns_label" {
  type        = string
  description = "The app is served at https://<label>.<region>.cloudapp.azure.com."
}

variable "admin_ssh_public_key" {
  type        = string
  description = "Azure wants a key to create the VM. Port 22 is closed, so it is only for emergencies."
}

variable "alert_email" {
  type        = string
  description = "Who hears about alerts and the budget."
  validation {
    condition     = can(regex("^[^@ ]+@[^@ ]+$", var.alert_email))
    error_message = "That is not an email address."
  }
}

variable "operators_group_id" {
  type        = string
  default     = ""
  description = "Object ID of the Entra ID group that runs this app. Leave empty to give nobody access."
}

variable "vm_size" {
  type        = string
  default     = "Standard_B2als_v2"
  description = "Compare prices with Get-CostEstimate before changing this."
}

variable "app_version" {
  type        = string
  default     = "main"
  description = "Git tag or branch to run. Read on first boot only: see docs/runbook.md for updates."
}

variable "monthly_budget_usd" {
  type    = number
  default = 60
}

variable "budget_start" {
  type        = string
  default     = "2027-01-01T00:00:00Z"
  description = "First day of a month, not in the past when the budget is created."
}
