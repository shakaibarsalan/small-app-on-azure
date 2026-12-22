resource "azurerm_virtual_network" "app" {
  name                = "vnet-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  location            = var.location
  address_space       = ["10.20.0.0/24"]
  tags                = local.tags
}

resource "azurerm_subnet" "app" {
  name                 = "app"
  resource_group_name  = azurerm_resource_group.app.name
  virtual_network_name = azurerm_virtual_network.app.name
  address_prefixes     = ["10.20.0.0/26"]

  service_endpoint {
    service = "Microsoft.Storage" # lets the backup account accept this subnet and nothing else
  }
}

# Only the website is open. For a shell, use Run Command or the serial console: see docs/runbook.md.
resource "azurerm_network_security_group" "app" {
  name                = "nsg-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  location            = var.location
  tags                = local.tags

  security_rule {
    name                       = "allow-web"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = "Internet"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_ranges    = ["80", "443"]
  }

  # A web server has no reason to log in to other machines.
  security_rule {
    name                       = "deny-remote-management-out"
    priority                   = 200
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "Tcp"
    source_address_prefix      = "*"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_ranges    = ["22", "3389"]
  }
}

resource "azurerm_subnet_network_security_group_association" "app" {
  subnet_id                 = azurerm_subnet.app.id
  network_security_group_id = azurerm_network_security_group.app.id
}

resource "azurerm_public_ip" "app" {
  name                = "pip-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  location            = var.location
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = var.dns_label
  tags                = local.tags
}

resource "azurerm_network_interface" "app" {
  name                = "nic-${local.name}"
  resource_group_name = azurerm_resource_group.app.name
  location            = var.location
  tags                = local.tags

  ip_configuration {
    name                          = "main"
    subnet_id                     = azurerm_subnet.app.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.app.id
  }
}
