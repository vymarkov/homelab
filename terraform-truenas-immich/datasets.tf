# Library on existing HDD pool main. Parent + data so the path is main/immich/data.
resource "truenas_dataset" "main_immich" {
  count = var.fast_pool_enabled ? 1 : 0

  pool       = var.main_pool_name
  name       = "immich"
  share_type = "APPS"
  comments   = "Immich parent dataset (library on pool main)"

  lifecycle {
    prevent_destroy = true
  }
}

resource "truenas_dataset" "main_immich_data" {
  count = var.fast_pool_enabled ? 1 : 0

  pool           = var.main_pool_name
  parent_dataset = truenas_dataset.main_immich[0].name
  name           = "data"
  share_type     = "APPS"
  comments       = "Immich photo library / upload"

  lifecycle {
    prevent_destroy = true
  }
}

# Postgres on the NVMe-backed pool. Parent + pgData so the path is fast/immich/pgData.
resource "truenas_dataset" "fast_immich" {
  count = var.fast_pool_enabled ? 1 : 0

  pool       = truenas_pool.fast[0].name
  name       = "immich"
  share_type = "APPS"
  comments   = "Immich parent dataset on pool fast"
  atime      = "OFF"

  lifecycle {
    prevent_destroy = true
  }
}

resource "truenas_dataset" "fast_immich_pgdata" {
  count = var.fast_pool_enabled ? 1 : 0

  pool           = truenas_pool.fast[0].name
  parent_dataset = truenas_dataset.fast_immich[0].name
  name           = "pgData"
  share_type     = "APPS"
  record_size    = "16K"
  atime          = "OFF"
  comments       = "Immich Postgres (UID 999 via Immich auto_permissions)"

  lifecycle {
    prevent_destroy = true
  }
}
