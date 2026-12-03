output "caller_account_id" {
  description = "Account the default provider resolved to."
  value       = data.aws_caller_identity.current.account_id
}

output "deploy_role_arn" {
  description = "ARN of the role the aws.target provider assumes."
  value       = aws_iam_role.deploy.arn
}

output "deploy_role_arn_expected" {
  description = "ARN the provider configuration was built from. It must match deploy_role_arn."
  value       = local.deploy_role_arn
}

output "boundary_policy_arn" {
  description = "Permission boundary attached to the deploy role."
  value       = aws_iam_policy.boundary.arn
}

output "deploy_policy_json" {
  description = "The merged policy document, so you can read what source_policy_documents produced."
  value       = data.aws_iam_policy_document.deploy.json
}

output "assumed_account_id" {
  description = "Account reached through the assumed role, or null when verify_target_account is false."
  value       = one(data.aws_caller_identity.target[*].account_id)
}
