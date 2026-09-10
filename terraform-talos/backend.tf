terraform {
  # Separate schema so Talos cluster state never collides with terraform/ (Hetzner apps).
  # Connection string still comes only from PG_CONN_STR (never put conn_str here).
  backend "pg" {
    schema_name = "talos"
  }
}
