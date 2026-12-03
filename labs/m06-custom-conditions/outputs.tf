output "port" {
  description = "Port allocated to the service"
  value       = random_integer.port.result
}

output "config_file" {
  description = "Path of the generated configuration file"
  value       = local_file.service_config.filename
}

output "service_url" {
  description = "URL clients use to reach the service"
  value       = "${local.scheme}://${var.service_name}.${var.environment}.internal:${random_integer.port.result}"
}
