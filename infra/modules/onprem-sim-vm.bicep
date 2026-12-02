// OPTIONAL: Ubuntu VM in a separate VNet that SIMULATES the hospital data centre (not Azure Local).
// cloud-init installs Docker and starts onprem/docker-compose.yml (self-hosted gateway + local model).

@description('Azure region for the simulation VM.')
param location string

@description('Name prefix for the VM resources.')
param namePrefix string

@description('VM size. CPU-only inference: 4+ vCPU and 16 GiB RAM recommended for a ~4B model.')
param vmSize string = 'Standard_D4s_v5'

@description('Admin user name.')
param adminUsername string = 'azureuser'

@description('SSH public key (ssh-rsa or ssh-ed25519 ...). Password login is disabled.')
param sshPublicKey string

@description('Source address prefix (your public IP in CIDR, e.g. 203.0.113.10/32) allowed for SSH and gateway port 8080.')
param allowedSourceAddressPrefix string

@description('Self-hosted gateway configuration endpoint, e.g. <apim>.configuration.azure-api.net')
param apimConfigurationEndpoint string

@description('Self-hosted gateway access token (value returned by gateways/generateToken, without the "GatewayKey " prefix).')
@secure()
param gatewayToken string

@description('Local model tag for Ollama.')
param localModelName string

@description('Container image tag of the self-hosted gateway.')
param gatewayImageTag string = 'v2'

@description('Tags applied to all resources.')
param tags object = {}

var vnetName = '${namePrefix}-spital-rz-vnet'
var nsgName = '${namePrefix}-spital-rz-nsg'
var pipName = '${namePrefix}-spital-rz-pip'
var nicName = '${namePrefix}-spital-rz-nic'
var vmName = '${namePrefix}-spital-rz-vm'

var envFile = 'APIM_CONFIG_ENDPOINT=${apimConfigurationEndpoint}\nAPIM_GATEWAY_TOKEN=${gatewayToken}\nLOCAL_MODEL=${localModelName}\nGATEWAY_IMAGE_TAG=${gatewayImageTag}\nOLLAMA_IMAGE_TAG=latest\nGATEWAY_HTTP_PORT=8080\nGATEWAY_HTTPS_PORT=8081\n'

var cloudInit = replace(replace(replace(replace(loadTextContent('../../onprem/vm-cloud-init.yaml'), '__COMPOSE_B64__', base64(loadTextContent('../../onprem/docker-compose.yml'))), '__OFFLINE_B64__', base64(loadTextContent('../../onprem/offline-link.sh'))), '__ENV_B64__', base64(envFile)), '__ADMIN_USER__', adminUsername)

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: nsgName
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'Allow-SSH-From-Presenter'
        properties: {
          priority: 1000
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: allowedSourceAddressPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '22'
        }
      }
      {
        name: 'Allow-Gateway-From-Presenter'
        properties: {
          priority: 1010
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: allowedSourceAddressPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '8080'
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: vnetName
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.60.0.0/16'
      ]
    }
    subnets: [
      {
        name: 'spital-rz'
        properties: {
          addressPrefix: '10.60.1.0/24'
          networkSecurityGroup: {
            id: nsg.id
          }
        }
      }
    ]
  }
}

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: pipName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
  }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: nicName
  location: location
  tags: tags
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: {
            id: vnet.properties.subnets[0].id
          }
          publicIPAddress: {
            id: pip.id
          }
        }
      }
    ]
  }
}

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: vmName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    osProfile: {
      computerName: 'spital-rz-sim'
      adminUsername: adminUsername
      customData: base64(cloudInit)
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        diskSizeGB: 64
        managedDisk: {
          storageAccountType: 'StandardSSD_LRS'
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nic.id
        }
      ]
    }
    securityProfile: {
      securityType: 'TrustedLaunch'
      uefiSettings: {
        secureBootEnabled: true
        vTpmEnabled: true
      }
    }
  }
}

output vmName string = vm.name
output vmPrincipalId string = vm.identity.principalId
output publicIpAddress string = pip.properties.ipAddress
output nsgName string = nsg.name
output sshTarget string = '${adminUsername}@${pip.properties.ipAddress}'
