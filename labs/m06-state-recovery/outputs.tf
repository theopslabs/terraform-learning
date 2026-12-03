output "suffix_hex" {
  description = "Random suffix; it must stay the same after every recovery step"
  value       = random_id.suffix.hex
}

output "suffix_b64_url" {
  description = "Import ID for random_id.suffix (used in the state rm recovery exercise)"
  value       = random_id.suffix.b64_url
}

output "web_id" {
  description = "ID of terraform_data.web"
  value       = terraform_data.web.id
}

output "config_path" {
  description = "Path of the generated config file"
  value       = local_file.app_config.filename
}
