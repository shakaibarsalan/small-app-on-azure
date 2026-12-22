using 'main.bicep'

param location = 'eastus'
param backupAccountName = 'registerbackupsexample'
param dnsLabel = 'register-example'
param adminSshPublicKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFR/rSEaNPqyjb7pX+OEcNn4nxt9y83DRMQSMRZ6HEPi example'
param alertEmail = 'ops@example.com'
param operatorsGroupId = '00000000-0000-0000-0000-000000000001'
