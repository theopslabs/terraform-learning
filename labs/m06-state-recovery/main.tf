# Everything in this lab is local: no cloud provider, no credentials, no cost.
# State lives in terraform.tfstate next to this file (local backend).

# A random suffix. random_id supports import, which Exercise 2 uses to
# recover it after an accidental `terraform state rm`.
resource "random_id" "suffix" {
  byte_length = 4
}

# Stands in for a "real" infrastructure object. Exercise 4 renames it with
# `terraform state mv` and then with a `moved` block.
resource "terraform_data" "web" {
  input = {
    name        = "${var.app_name}-${random_id.suffix.hex}"
    environment = var.environment
  }
}

# A file on disk that Terraform owns. Exercise 3 edits it by hand to
# simulate drift (someone "changing it in the console").
resource "local_file" "app_config" {
  filename        = "${path.module}/generated/app.conf"
  file_permission = "0644"
  content         = <<-EOT
    app_name    = ${var.app_name}
    environment = ${var.environment}
    instance_id = ${terraform_data.web.id}
  EOT
}
