# Isolated local state, same pattern as examples/complete.
# Do not copy this backend to terraform/ (Neon pg).
terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
}
