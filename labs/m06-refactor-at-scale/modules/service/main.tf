# Same content as the root-level resource in step1/step2, so moving the
# resource into this module does not change any attribute.
resource "local_file" "this" {
  filename        = "${var.output_dir}/${var.name}.conf"
  file_permission = "0644"
  content         = "service=${var.name}\nmanaged_by=terraform\n"
}
