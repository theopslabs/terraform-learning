output "service_files" {
  description = "Generated service config files"
  value       = { for name, file in local_file.service : name => file.filename }
}
