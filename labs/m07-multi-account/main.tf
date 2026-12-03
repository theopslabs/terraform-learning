data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  # Single account by default: the deploy role is created in, and assumed from,
  # the account you are already authenticated to.
  target_account_id = var.target_account_id != "" ? var.target_account_id : var.expected_account_id

  deploy_role_name     = "${var.name_prefix}-deploy"
  boundary_policy_name = "${var.name_prefix}-boundary"

  deploy_role_arn = "arn:aws:iam::${local.target_account_id}:role/${local.deploy_role_name}"

  # Services that have no region and must never be caught by a region deny.
  global_services = [
    "iam",
    "sts",
    "organizations",
    "cloudfront",
    "route53",
    "support",
  ]
}

# --------------------------------------------------------------------------
# Guard rail: refuse to touch the wrong account
# --------------------------------------------------------------------------
# terraform_data needs no provider, so this guard also works in offline tests.
# The precondition is evaluated during plan, and a failed precondition aborts
# the whole plan, so nothing else in the stack is created.
resource "terraform_data" "account_guard" {
  input = data.aws_caller_identity.current.account_id

  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.expected_account_id
      error_message = "Wrong AWS account. Credentials resolve to ${data.aws_caller_identity.current.account_id} but expected_account_id is ${var.expected_account_id}. Switch your AWS profile instead of changing the variable."
    }
  }
}

# --------------------------------------------------------------------------
# Trust policy for the deploy role
# --------------------------------------------------------------------------
data "aws_iam_policy_document" "deploy_trust" {
  statement {
    sid     = "AllowAccountToAssumeWithExternalId"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    # ExternalId turns "any principal in that account" into "any principal in
    # that account that also knows the agreed handshake value".
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [var.external_id]
    }

    # Optional belt and braces: only principals inside this organization.
    dynamic "condition" {
      for_each = var.organization_id != "" ? [var.organization_id] : []

      content {
        test     = "StringEquals"
        variable = "aws:PrincipalOrgID"
        values   = [condition.value]
      }
    }
  }
}

# --------------------------------------------------------------------------
# Permission boundary
# --------------------------------------------------------------------------
# A boundary never grants anything. It caps the maximum permissions any role
# that carries it can ever have, no matter what policies get attached later.
data "aws_iam_policy_document" "boundary" {
  statement {
    sid       = "AllowServicesTheBoundaryCovers"
    effect    = "Allow"
    actions   = ["ec2:*", "s3:*", "logs:*", "kms:*", "sts:*", "iam:Get*", "iam:List*"]
    resources = ["*"]
  }

  statement {
    sid       = "DenyIdentityCreationOutsideThisLab"
    effect    = "Deny"
    actions   = ["iam:CreateUser", "iam:CreateAccessKey", "iam:CreateLoginProfile"]
    resources = ["*"]
  }

  statement {
    sid       = "DenyRemovingOrLoweringTheBoundary"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary", "iam:DeleteUserPermissionsBoundary"]
    resources = ["*"]
  }

  statement {
    sid       = "DenyWorkOutsideAllowedRegions"
    effect    = "Deny"
    resources = ["*"]

    not_actions = [for service in local.global_services : "${service}:*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = var.allowed_regions
    }
  }
}

resource "aws_iam_policy" "boundary" {
  name        = local.boundary_policy_name
  description = "Permission boundary for roles created by the ${var.name_prefix} platform stack"
  policy      = data.aws_iam_policy_document.boundary.json
}

# --------------------------------------------------------------------------
# Deploy permissions, composed from two documents
# --------------------------------------------------------------------------
# The base document is the part a platform team would publish and reuse.
data "aws_iam_policy_document" "deploy_base" {
  statement {
    sid       = "ReadOnlyDiscovery"
    effect    = "Allow"
    actions   = ["ec2:Describe*", "s3:List*", "s3:GetBucket*", "logs:Describe*", "iam:Get*", "iam:List*"]
    resources = ["*"]
  }

  statement {
    sid       = "ReadRemoteState"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket_name}/*"]
  }
}

# source_policy_documents merges whole documents. A statement with the same
# Sid replaces the one it came from, so "ReadRemoteState" below wins over the
# version in deploy_base instead of appearing twice.
data "aws_iam_policy_document" "deploy" {
  source_policy_documents = [data.aws_iam_policy_document.deploy_base.json]

  statement {
    sid    = "ReadRemoteState"
    effect = "Allow"

    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]

    resources = ["arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket_name}/*"]
  }

  statement {
    sid       = "DenyWorkOutsideAllowedRegions"
    effect    = "Deny"
    resources = ["*"]

    not_actions = [for service in local.global_services : "${service}:*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = var.allowed_regions
    }
  }
}

resource "aws_iam_policy" "deploy" {
  name        = "${var.name_prefix}-deploy"
  description = "Permissions granted to the ${local.deploy_role_name} role"
  policy      = data.aws_iam_policy_document.deploy.json
}

resource "aws_iam_role" "deploy" {
  name                 = local.deploy_role_name
  description          = "Role Terraform assumes to deploy into the target account"
  assume_role_policy   = data.aws_iam_policy_document.deploy_trust.json
  permissions_boundary = aws_iam_policy.boundary.arn
  max_session_duration = 3600

  depends_on = [terraform_data.account_guard]
}

resource "aws_iam_role_policy_attachment" "deploy" {
  role       = aws_iam_role.deploy.name
  policy_arn = aws_iam_policy.deploy.arn
}

# --------------------------------------------------------------------------
# Second pass: prove the role assumption works
# --------------------------------------------------------------------------
# count keeps this out of the first apply, when the role does not exist yet.
data "aws_caller_identity" "target" {
  count    = var.verify_target_account ? 1 : 0
  provider = aws.target
}

# A check block reports a mismatch as a warning rather than failing the run,
# which is what you want for an observation made after everything is applied.
check "assumed_role_lands_in_target_account" {
  assert {
    condition     = !var.verify_target_account || one(data.aws_caller_identity.target[*].account_id) == local.target_account_id
    error_message = "Assuming ${local.deploy_role_arn} landed in account ${coalesce(one(data.aws_caller_identity.target[*].account_id), "unknown")}, not ${local.target_account_id}."
  }
}
