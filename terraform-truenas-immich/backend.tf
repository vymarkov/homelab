terraform {
  # Isolated schema so this root never writes k3s state (terraform_remote)
  # or examples/disaster-recovery / terraform-talos schemas. Connection string still comes
  # only from PG_CONN_STR — never put conn_str here.
  backend "pg" {
    schema_name = "terraform_truenas_immich"
  }
}
