# NOTE: proxmox_virtual_environment_vm.truenas has `disk`, `on_boot`, and
# `protection` in lifecycle.ignore_changes (see truenas_vm.tf) specifically
# so a live scsi5 discovered during a real refresh is never read as a
# detach. That behavior depends on real provider refresh/drift and can't
# be exercised against the mock provider below (mocks don't simulate
# drift between a prior state and live infra), so it isn't covered by a
# `terraform test` run here — verify it with a real `terraform plan`
# against VM 101 instead.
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
  proxmox_endpoint      = "https://pve.example.test:8006"
  proxmox_api_token     = "user@pam!terraform=test"
  truenas_url           = "https://truenas.example.test"
  truenas_api_key       = "test-key"
  truenas_username      = "truenas_admin"
  truenas_vm_name       = "truenas"
  truenas_vm_cores      = 4
  truenas_vm_memory_mb  = 8192
  immich_db_password    = "test-db"
  immich_redis_password = "test-redis"
  # file_format intentionally omitted on scsi0-4: forcing it creates a
  # config-vs-state diff on already-attached disks that makes the
  # provider resend path_in_datastore on apply, which a non-root API
  # token cannot do (see variables.tf / README "Safety rails").
  truenas_vm_existing_disks = [
    {
      interface    = "scsi0"
      datastore_id = "local-zfs"
      size         = 32
    },
    {
      interface         = "scsi1"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk1"
      size              = 7452
    },
    {
      interface         = "scsi2"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk2"
      size              = 7452
    },
    {
      interface         = "scsi3"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk3"
      size              = 7452
    },
    {
      interface         = "scsi4"
      datastore_id      = ""
      path_in_datastore = "/dev/disk/by-id/ata-disk4"
      size              = 7452
    },
  ]
}

run "existing_disks_default_file_format_to_null" {
  command = plan

  assert {
    condition     = alltrue([for d in var.truenas_vm_existing_disks : d.file_format == null])
    error_message = "file_format must stay null when omitted from truenas_vm_existing_disks so the provider's own computed value stands; a forced default here caused apply to resend path_in_datastore for scsi1-4 to a non-root API token (bpg/terraform-provider-proxmox#1780)."
  }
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

run "existing_disks_must_not_include_scsi5" {
  command = plan

  variables {
    truenas_vm_existing_disks = [
      {
        interface    = "scsi0"
        datastore_id = "local-zfs"
        size         = 32
      },
      {
        interface         = "scsi1"
        datastore_id      = ""
        path_in_datastore = "/dev/disk/by-id/ata-disk1"
        size              = 7452
      },
      {
        interface         = "scsi2"
        datastore_id      = ""
        path_in_datastore = "/dev/disk/by-id/ata-disk2"
        size              = 7452
      },
      {
        interface         = "scsi3"
        datastore_id      = ""
        path_in_datastore = "/dev/disk/by-id/ata-disk3"
        size              = 7452
      },
      {
        interface         = "scsi4"
        datastore_id      = ""
        path_in_datastore = "/dev/disk/by-id/ata-disk4"
        size              = 7452
      },
      {
        # scsi5 is attached manually in the Proxmox UI (immich_pg_ssd_attached),
        # never via truenas_vm_existing_disks. This must fail validation.
        interface    = "scsi5"
        datastore_id = "local-zfs"
        size         = 100
      },
    ]
  }

  expect_failures = [
    var.truenas_vm_existing_disks,
  ]
}

run "pool_requires_immich_pg_ssd_attached" {
  command = plan

  override_data {
    target = data.truenas_disk.immich_pg_ssd
    values = {
      serial = "immich-pg-ssd"
    }
  }

  variables {
    fast_pool_enabled      = true
    fast_pool_disk_name    = "sde"
    immich_pg_ssd_attached = false
  }

  expect_failures = [
    truenas_pool.fast,
  ]
}
