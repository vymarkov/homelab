# Isolated local state for iterating on terraform/ against a disposable
# Talos cluster. Do not use the production or DR pg backends here.
terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
}
