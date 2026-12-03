# STEP 1: the "before" picture. One root module, resources indexed by count.

locals {
  # path.module is "." in a root module, so this string is identical in every
  # step directory and the file names never change between steps.
  output_dir = "${path.module}/../out"
}

resource "local_file" "service" {
  count = length(var.services)

  filename        = "${local.output_dir}/${var.services[count.index]}.conf"
  file_permission = "0644"
  content         = "service=${var.services[count.index]}\nmanaged_by=terraform\n"
}

# A leftover file that a later step stops managing without deleting it.
resource "local_file" "legacy_notes" {
  filename        = "${local.output_dir}/LEGACY_NOTES.txt"
  file_permission = "0644"
  content         = "Owned by the old ops team. Do not delete.\n"
}
