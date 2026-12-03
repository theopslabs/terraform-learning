# STEP 2: count -> for_each. Instances are now keyed by name instead of
# position, so removing "web" later only affects "web".

locals {
  output_dir = "${path.module}/../out"
}

resource "local_file" "service" {
  for_each = toset(var.services)

  filename        = "${local.output_dir}/${each.key}.conf"
  file_permission = "0644"
  content         = "service=${each.key}\nmanaged_by=terraform\n"
}

resource "local_file" "legacy_notes" {
  filename        = "${local.output_dir}/LEGACY_NOTES.txt"
  file_permission = "0644"
  content         = "Owned by the old ops team. Do not delete.\n"
}

# moved blocks do not support for_each, so each instance is listed. The index
# must match the order of var.services in step 1.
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
