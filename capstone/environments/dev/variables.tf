variable "aws_region" {
  description = "AWS region for every resource in this environment"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix used in resource names and tags. Keep it short: ALB and target group names are capped at 32 characters."
  type        = string
  default     = "capstone-dev"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,24}$", var.project_name))
    error_message = "project_name must be 3-25 characters, lowercase letters, digits, and hyphens, starting with a letter."
  }
}

variable "environment" {
  description = "Environment name recorded in tags"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging, or prod."
  }
}

# Staged deployment
#
# Apply the stack one layer at a time by flipping these flags instead of
# commenting out module blocks. Each change is a reviewable diff, and
# terraform plan tells you exactly what the next layer adds.

variable "enable_compute" {
  description = "Deploy the ALB and Auto Scaling Group. Set false to apply the network layer on its own."
  type        = bool
  default     = true
}

variable "enable_data" {
  description = "Deploy the RDS instance. Set false while you are still working on the network and compute layers."
  type        = bool
  default     = true
}

# Network

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block, for example 10.0.0.0/16."
  }
}

variable "az_count" {
  description = "Number of availability zones. The ALB requires at least two."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3. An ALB needs subnets in at least two availability zones."
  }
}

variable "enable_nat_gateway" {
  description = "Create a NAT Gateway so private subnets can reach the internet. This is the single largest idle cost in the stack."
  type        = bool
  default     = true
}

# Compute

variable "instance_type" {
  description = "EC2 instance type for the application tier"
  type        = string
  default     = "t3.micro"
}

variable "min_size" {
  description = "Minimum Auto Scaling Group size"
  type        = number
  default     = 1
}

variable "max_size" {
  description = "Maximum Auto Scaling Group size"
  type        = number
  default     = 3
}

variable "desired_capacity" {
  description = "Desired Auto Scaling Group capacity"
  type        = number
  default     = 2
}

# Data

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "appdb"
}

variable "db_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.micro"
}

variable "db_allocated_storage" {
  description = "Initial RDS storage in GiB"
  type        = number
  default     = 20
}

variable "db_multi_az" {
  description = "Run an RDS standby in a second availability zone. Roughly doubles the database cost."
  type        = bool
  default     = false
}

variable "db_deletion_protection" {
  description = "Block deletion of the database. Leave false in dev so terraform destroy works."
  type        = bool
  default     = false
}

variable "db_skip_final_snapshot" {
  description = "Skip the final snapshot on destroy. True in dev keeps teardown fast and free."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Additional tags applied to every resource"
  type        = map(string)
  default     = {}
}
