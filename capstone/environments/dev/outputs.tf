# Outputs from disabled layers are null rather than an error, so
# terraform output works at every stage of a staged deployment.
# one() takes the single element of a count list, or null when empty.

# Network

output "vpc_id" {
  description = "ID of the capstone VPC"
  value       = module.network.vpc_id
}

output "vpc_cidr" {
  description = "CIDR block of the capstone VPC"
  value       = module.network.vpc_cidr
}

output "availability_zones" {
  description = "Availability zones the stack is spread across"
  value       = module.network.availability_zones
}

output "public_subnet_ids" {
  description = "Public subnet IDs, which hold the ALB and NAT Gateway"
  value       = module.network.public_subnet_ids
}

output "private_subnet_ids" {
  description = "Private subnet IDs, which hold the instances and database"
  value       = module.network.private_subnet_ids
}

output "nat_gateway_public_ip" {
  description = "Public IP that private subnets use for outbound traffic, or null when the NAT Gateway is disabled"
  value       = module.network.nat_gateway_public_ip
}

# Compute

output "alb_url" {
  description = "URL of the application load balancer. Open this in a browser once the instances pass their health checks."
  value       = one(module.compute[*].alb_url)
}

output "alb_dns_name" {
  description = "DNS name of the application load balancer"
  value       = one(module.compute[*].alb_dns_name)
}

output "autoscaling_group_name" {
  description = "Name of the Auto Scaling Group, for use with the aws autoscaling CLI"
  value       = one(module.compute[*].autoscaling_group_name)
}

output "target_group_arn" {
  description = "ARN of the target group, for checking instance health"
  value       = one(module.compute[*].target_group_arn)
}

# Data

output "db_endpoint" {
  description = "RDS endpoint including the port. Reachable only from the application security group."
  value       = one(module.data[*].db_endpoint)
}

output "db_address" {
  description = "RDS hostname without the port"
  value       = one(module.data[*].db_address)
}

output "db_name" {
  description = "Name of the initial database"
  value       = one(module.data[*].db_name)
}

output "db_master_user_secret_arn" {
  description = "ARN of the Secrets Manager secret holding the RDS master password. The password itself is never stored in Terraform state."
  value       = one(module.data[*].master_user_secret_arn)
}

# Summary

output "deployed_layers" {
  description = "Which layers this apply created, for a quick check during a staged deployment"
  value = {
    network = true
    compute = var.enable_compute
    data    = var.enable_data
  }
}
