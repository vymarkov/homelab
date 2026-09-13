# Catalog values match ix-dev/community/immich/questions.yaml
# (https://github.com/truenas/apps/blob/master/ix-dev/community/immich/questions.yaml).
locals {
  immich_data_host_path   = var.fast_pool_enabled ? truenas_dataset.main_immich_data[0].mount_point : ""
  immich_pgdata_host_path = var.fast_pool_enabled ? truenas_dataset.fast_immich_pgdata[0].mount_point : ""

  immich_app_values = {
    TZ = var.immich_timezone
    immich = {
      postgres_image_selector = "vectorchord_18_image"
      db_storage_type         = var.immich_db_storage_type
      db_password             = var.immich_db_password
      redis_password          = var.immich_redis_password
      enable_ml               = var.immich_enable_ml
      ml_image_selector       = "ml_image"
      log_level               = "log"
      hugging_face_endpoint   = ""
      additional_envs         = []
    }
    run_as = {
      user  = var.immich_run_as_user
      group = var.immich_run_as_group
    }
    network = {
      web_port = {
        bind_mode   = "published"
        port_number = var.immich_web_port
        host_ips    = []
      }
      api_metrics_port = {
        bind_mode   = ""
        port_number = 30363
        host_ips    = []
      }
      microservices_metrics_port = {
        bind_mode   = ""
        port_number = 30364
        host_ips    = []
      }
      networks = []
    }
    storage = {
      data = {
        type = "host_path"
        host_path_config = {
          acl_enable = false
          path       = local.immich_data_host_path
        }
      }
      ml_cache = {
        type = "temporary"
      }
      postgres_data = {
        type = "host_path"
        host_path_config = {
          acl_enable       = false
          path             = local.immich_pgdata_host_path
          auto_permissions = true
        }
      }
      additional_storage = []
    }
    labels = []
    resources = {
      limits = {
        cpus   = var.immich_cpu_limit
        memory = var.immich_memory_mb
      }
    }
  }
}

resource "truenas_app" "immich" {
  count = var.immich_app_enabled ? 1 : 0

  app_name    = var.immich_app_name
  catalog_app = "immich"
  train       = var.immich_app_train
  version     = var.immich_app_version
  values      = jsonencode(local.immich_app_values)

  remove_images     = false
  remove_ix_volumes = false

  timeouts {
    create = "30m"
    update = "30m"
    delete = "20m"
  }

  lifecycle {
    precondition {
      condition     = var.fast_pool_enabled
      error_message = "Enable fast_pool_enabled (pool + datasets) before installing the Immich app."
    }

    precondition {
      condition     = var.immich_db_storage_type == "SSD"
      error_message = "ADR-001 requires db_storage_type = SSD because pgData lives on pool fast."
    }
  }

  depends_on = [
    truenas_dataset.main_immich_data,
    truenas_dataset.fast_immich_pgdata,
  ]
}
