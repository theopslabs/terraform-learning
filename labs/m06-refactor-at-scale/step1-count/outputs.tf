output "service_files" {
  description = "Generated service config files"
  value       = local_file.service[*].filename
}
