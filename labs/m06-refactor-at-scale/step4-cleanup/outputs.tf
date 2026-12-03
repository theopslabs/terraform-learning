output "service_files" {
  description = "Generated service config files"
  value = merge(
    { for name, svc in module.service : name => svc.filename },
    { worker = module.worker.filename },
  )
}
