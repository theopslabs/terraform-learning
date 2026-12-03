# -----------------------------------------------------------------------------
# Input from "another team": platform limits. A postcondition on the data
# source verifies the file has the shape this configuration depends on.
# -----------------------------------------------------------------------------
data "local_file" "platform" {
  filename = "${path.module}/${var.platform_config_file}"

  lifecycle {
    postcondition {
      condition     = try(jsondecode(self.content).max_replicas >= 1, false)
      error_message = "${var.platform_config_file} must be valid JSON with \"max_replicas\" set to 1 or more."
    }
  }
}

locals {
  platform = jsondecode(data.local_file.platform.content)
  scheme   = var.enable_tls ? "https" : "http"
}

# -----------------------------------------------------------------------------
# A "port allocation". The seed makes the result deterministic for a given
# service and environment, so the postcondition can be triggered on purpose.
# -----------------------------------------------------------------------------
resource "random_integer" "port" {
  min  = var.port_range.min
  max  = var.port_range.max
  seed = "${var.service_name}-${var.environment}"

  lifecycle {
    # Postcondition: checks the object AFTER Terraform knows its attributes.
    # `self` refers to this resource instance.
    postcondition {
      condition     = !contains(var.reserved_ports, self.result)
      error_message = "Allocated port ${self.result} is in reserved_ports. Change port_range or the seed inputs."
    }
  }
}

# -----------------------------------------------------------------------------
# The generated service configuration.
# -----------------------------------------------------------------------------
resource "local_file" "service_config" {
  filename        = "${path.module}/out/${var.service_name}-${var.environment}.json"
  file_permission = "0644"

  content = jsonencode({
    service     = var.service_name
    environment = var.environment
    replicas    = var.replicas
    port        = random_integer.port.result
    url         = "${local.scheme}://${var.service_name}.${var.environment}.internal:${random_integer.port.result}"
    owner       = local.platform.owner
  })

  lifecycle {
    # Precondition: checks an assumption BEFORE Terraform plans this resource.
    # It compares an input variable with data from somewhere else.
    precondition {
      condition     = var.replicas <= local.platform.max_replicas
      error_message = "replicas (${var.replicas}) exceeds the platform limit of ${local.platform.max_replicas} set in ${var.platform_config_file}."
    }
  }
}

# -----------------------------------------------------------------------------
# A check block: a continuous assertion. Failures are WARNINGS, never errors,
# so they report problems without blocking plan or apply.
# -----------------------------------------------------------------------------
check "certificate_not_expired" {
  # Scoped data source: only visible inside this check block. If it fails to
  # read, Terraform reports a warning instead of an error.
  data "local_file" "certificate" {
    filename = "${path.module}/${var.certificate_status_file}"
  }

  assert {
    condition     = timecmp(jsondecode(data.local_file.certificate.content).expires_at, plantimestamp()) > 0
    error_message = "The TLS certificate in ${var.certificate_status_file} has expired. Renew it before the next release."
  }
}
