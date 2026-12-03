# Capstone: dev environment
#
# This root module wires the three capstone modules together. It holds no
# resources of its own: every resource comes from a module, so the same
# composition can be copied to staging and production with different
# variable values and a different state key.

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}

locals {
  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "terraform"
      Course      = "terraform-deep-dive-capstone"
    },
    var.tags,
  )
}

# Layer 1: network
#
# Always deployed. Compute and data both depend on its subnets and
# security groups.
module "network" {
  source = "../../modules/network"

  project_name       = var.project_name
  vpc_cidr           = var.vpc_cidr
  az_count           = var.az_count
  enable_nat_gateway = var.enable_nat_gateway
  tags               = local.common_tags
}

# Layer 2: compute
#
# count turns the layer on and off. With enable_compute = false the module
# produces no resources and its outputs become null, which is how the
# staged deployment in docs/runbook.md works.
module "compute" {
  source = "../../modules/compute"
  count  = var.enable_compute ? 1 : 0

  project_name = var.project_name

  vpc_id                = module.network.vpc_id
  public_subnet_ids     = module.network.public_subnet_ids
  private_subnet_ids    = module.network.private_subnet_ids
  alb_security_group_id = module.network.alb_security_group_id
  app_security_group_id = module.network.app_security_group_id

  instance_type    = var.instance_type
  min_size         = var.min_size
  max_size         = var.max_size
  desired_capacity = var.desired_capacity

  tags = local.common_tags
}

# Layer 3: data
#
# The RDS master password is generated and rotated by AWS and stored in
# Secrets Manager, so no password value ever reaches this state file.
module "data" {
  source = "../../modules/data"
  count  = var.enable_data ? 1 : 0

  project_name = var.project_name

  private_subnet_ids   = module.network.private_subnet_ids
  db_security_group_id = module.network.db_security_group_id

  db_name                 = var.db_name
  instance_class          = var.db_instance_class
  allocated_storage       = var.db_allocated_storage
  multi_az                = var.db_multi_az
  deletion_protection     = var.db_deletion_protection
  skip_final_snapshot     = var.db_skip_final_snapshot
  backup_retention_period = var.environment == "prod" ? 7 : 1

  tags = local.common_tags
}

# Guard rails
#
# These conditions fail the plan rather than letting an expensive or
# unsafe combination reach AWS.
check "production_safeguards" {
  assert {
    condition     = var.environment != "prod" || var.db_multi_az
    error_message = "Production should run RDS in Multi-AZ. Set db_multi_az = true, or accept the single-AZ risk deliberately."
  }

  assert {
    condition     = var.environment != "prod" || var.db_deletion_protection
    error_message = "Production databases should have deletion protection. Set db_deletion_protection = true."
  }

  assert {
    condition     = var.environment != "prod" || !var.db_skip_final_snapshot
    error_message = "Production databases should take a final snapshot on destroy. Set db_skip_final_snapshot = false."
  }
}

check "private_egress" {
  assert {
    condition     = var.enable_nat_gateway || !var.enable_compute
    error_message = "The application instances install httpd from the internet at boot. Without a NAT Gateway they cannot reach it, so the ALB health checks will fail. Set enable_nat_gateway = true or enable_compute = false."
  }
}
