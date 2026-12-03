# STEP 3: move the per-service resource into a reusable module.

locals {
  output_dir = "${path.module}/../out"
}

module "service" {
  source   = "../modules/service"
  for_each = toset(var.services)

  name       = each.key
  output_dir = local.output_dir
}

resource "local_file" "legacy_notes" {
  filename        = "${local.output_dir}/LEGACY_NOTES.txt"
  file_permission = "0644"
  content         = "Owned by the old ops team. Do not delete.\n"
}

# Kept from step 2. Terraform chains moved blocks, so a state that is still
# on step 1 (count indexes) upgrades straight to the module addresses.
moved {
  from = local_file.service[0]
  to   = local_file.service["api"]
}

moved {
  from = local_file.service[1]
  to   = local_file.service["web"]
}

moved {
  from = local_file.service[2]
  to   = local_file.service["worker"]
}

# New in step 3: root resource instance -> resource inside a module instance.
moved {
  from = local_file.service["api"]
  to   = module.service["api"].local_file.this
}

moved {
  from = local_file.service["web"]
  to   = module.service["web"].local_file.this
}

moved {
  from = local_file.service["worker"]
  to   = module.service["worker"].local_file.this
}
