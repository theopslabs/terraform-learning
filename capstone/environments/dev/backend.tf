# Partial backend configuration.
#
# The bucket, key, and region come from backend.hcl so the same code can be
# initialised against any state bucket:
#
#   terraform init -backend-config=backend.hcl
#
# Backend blocks cannot use variables, which is why those values live in a
# separate file instead of terraform.tfvars.
terraform {
  backend "s3" {}
}
