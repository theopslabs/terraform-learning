# The default provider uses whatever credentials you already have. In a real
# multi-account setup this is the management or shared-services account.
provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "terraform-course"
      Lab       = "m07-multi-account"
      ManagedBy = "terraform"
    }
  }
}

# The "target" provider assumes the deploy role. In a two-account setup
# local.target_account_id is a different account; in this lab it defaults to
# the account you are already in, so the role assumption is same-account.
#
# Nothing in this file may depend on a resource attribute: a provider
# configuration must be resolvable before Terraform starts planning. That is
# why the role ARN is built from variables and locals only.
provider "aws" {
  alias  = "target"
  region = var.region

  assume_role {
    role_arn     = local.deploy_role_arn
    session_name = "terraform-m07-lab"
    external_id  = var.external_id
  }
}
