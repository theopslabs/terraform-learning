# STEP 4: give worker its own module block and stop managing the legacy file.

locals {
  output_dir = "${path.module}/../out"
}

module "service" {
  source   = "../modules/service"
  for_each = toset(var.services)

  name       = each.key
  output_dir = local.output_dir
}

# worker is about to get worker-only settings, so it leaves the shared
# for_each call and gets a dedicated module block.
module "worker" {
  source = "../modules/service"

  name       = "worker"
  output_dir = local.output_dir
}

# Move a whole module instance (and everything inside it) to another call.
moved {
  from = module.service["worker"]
  to   = module.worker
}

# Forget the legacy file without deleting it. After apply, the file is still
# on disk but no longer in state. Requires Terraform 1.7+.
removed {
  from = local_file.legacy_notes

  lifecycle {
    destroy = false
  }
}

# History from steps 2 and 3, kept so older states still upgrade cleanly.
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
