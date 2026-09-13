mock_provider "proxmox" {}
mock_provider "truenas" {}

override_resource {
  target = proxmox_virtual_environment_vm.truenas
  values = {
    vm_id = 101
    name  = "truenas"
  }
}

variables {
  proxmox_endpoint     = "https://pve.example.test:8006"
  proxmox_api_token    = "user@pam!terraform=test"
  truenas_url          = "https://truenas.example.test"
  truenas_api_key      = "test-key"
  truenas_username     = "truenas_admin"
  truenas_vm_name      = "truenas"
  truenas_vm_cores     = 4
  truenas_vm_memory_mb = 8192
  immich_db_password   = "test-db"
  immich_redis_password = "test-redis"
  truenas_vm_existing_disks = [
    {
      interface    = "scsi0"
      datastore_id = "local-zfs"
      size         = 32
      file_format  = "raw"
    },
    {
      interface         = "scsi1"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk1"
      size              = 7452
      file_format       = "raw"
    },
    {
      interface         = "scsi2"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk2"
      size              = 7452
      file_format       = "raw"
    },
    {
      interface         = "scsi3"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk3"
      size              = 7452
      file_format       = "raw"
    },
    {
      interface         = "scsi4"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk4"
      size              = 7452
      file_format       = "raw"
    },
  ]
}

run "defaults_do_not_create_pool_or_app" {
  command = plan

  assert {
    condition     = length(truenas_pool.fast) == 0
    error_message = "fast_pool_enabled defaults to false; pool fast must not be in the plan."
  }

  assert {
    condition     = length(truenas_app.immich) == 0
    error_message = "immich_app_enabled defaults to false; the catalog app must not be in the plan."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.truenas.vm_id == 101
    error_message = "Module must target imported TrueNAS VM 101."
  }
}

run "app_requires_fast_pool" {
  command = plan

  variables {
    immich_app_enabled = true
    fast_pool_enabled  = false
  }

  expect_failures = [
    truenas_app.immich,
  ]
}

run "existing_disks_must_include_scsi0_to_scsi4" {
  command = plan

  variables {
    truenas_vm_existing_disks = [
      {
        interface    = "scsi0"
        datastore_id = "local-zfs"
        size         = 32
      },
    ]
  }

  expect_failures = [
    var.truenas_vm_existing_disks,
  ]
}
