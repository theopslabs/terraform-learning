output "service_files" {
  description = "Generated service config files"
  value       = { for name, svc in module.service : name => svc.filename }
}
