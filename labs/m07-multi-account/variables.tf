variable "region" {
  description = "Region used by both provider configurations. IAM is global, but a region is still required."
  type        = string
  default     = "us-east-1"
}

variable "expected_account_id" {
  description = "The AWS account ID this stack is allowed to run against. The guard rail compares it with the caller's real account."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.expected_account_id))
    error_message = "expected_account_id must be exactly 12 digits. Run: aws sts get-caller-identity --query Account --output text"
  }
}

variable "target_account_id" {
  description = "Account that owns the deploy role. Leave empty for the single-account version of this lab; set it to the workload account for a real two-account setup."
  type        = string
  default     = ""

  validation {
    condition     = var.target_account_id == "" || can(regex("^[0-9]{12}$", var.target_account_id))
    error_message = "target_account_id must be empty or exactly 12 digits."
  }
}

variable "name_prefix" {
  description = "Prefix for every IAM name created by this lab."
  type        = string
  default     = "m07-lab"

  validation {
    condition     = can(regex("^[a-z0-9-]{3,24}$", var.name_prefix))
    error_message = "name_prefix must be 3-24 lowercase letters, digits or hyphens."
  }
}

variable "external_id" {
  description = "ExternalId that the caller must present when assuming the deploy role. Treat it as a shared, non-guessable string, not as a credential."
  type        = string
  default     = "course-m07-handshake"

  validation {
    condition     = length(var.external_id) >= 12
    error_message = "external_id must be at least 12 characters so it cannot be guessed."
  }
}

variable "organization_id" {
  description = "Optional AWS Organizations ID (o-xxxxxxxxxx). When set, the trust policy also requires aws:PrincipalOrgID."
  type        = string
  default     = ""

  validation {
    condition     = var.organization_id == "" || can(regex("^o-[a-z0-9]{10,32}$", var.organization_id))
    error_message = "organization_id must be empty or look like o-abc1234567."
  }
}

variable "allowed_regions" {
  description = "Regions the deploy role and the permission boundary allow. Global services are exempted."
  type        = list(string)
  default     = ["us-east-1"]

  validation {
    condition     = length(var.allowed_regions) > 0
    error_message = "allowed_regions must list at least one region."
  }
}

variable "state_bucket_name" {
  description = "Name of the shared Terraform state bucket the deploy role may read and write. The lab does not create it."
  type        = string
  default     = "example-terraform-state"
}

variable "verify_target_account" {
  description = "When true, Terraform assumes the deploy role through the aws.target provider and verifies the account it lands in. Leave false on the first apply, when the role does not exist yet."
  type        = bool
  default     = false
}
