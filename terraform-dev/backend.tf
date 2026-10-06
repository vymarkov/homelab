# Isolated local state for iterating on terraform/ against the local k3d
# cluster. Do not use the production or DR pg backends here.
terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
}
