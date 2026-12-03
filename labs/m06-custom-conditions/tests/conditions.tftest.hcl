# These tests run offline: the local and random providers never call a cloud
# API, and every run uses `command = plan`, so nothing is written to disk.

variables {
  service_name = "orders"
}

run "valid_dev_configuration" {
  command = plan

  assert {
    condition     = local_file.service_config.filename == "./out/orders-dev.json"
    error_message = "The config file name should combine service name and environment."
  }

  assert {
    condition     = random_integer.port.seed == "orders-dev"
    error_message = "The port seed should be stable for a given service and environment."
  }
}

run "valid_prod_configuration" {
  command = plan

  variables {
    environment = "prod"
    replicas    = 3
    enable_tls  = true
  }

  assert {
    condition     = local_file.service_config.filename == "./out/orders-prod.json"
    error_message = "A valid prod configuration should plan the prod config file."
  }
}

run "rejects_unknown_environment" {
  command = plan

  variables {
    environment = "production"
  }

  expect_failures = [var.environment]
}

run "prod_requires_two_replicas" {
  command = plan

  variables {
    environment = "prod"
    replicas    = 1
    enable_tls  = true
  }

  # Cross-variable validation on var.replicas reads var.environment.
  expect_failures = [var.replicas]
}

run "prod_requires_tls" {
  command = plan

  variables {
    environment = "prod"
    replicas    = 2
    enable_tls  = false
  }

  expect_failures = [var.enable_tls]
}

run "replicas_above_platform_limit" {
  command = plan

  variables {
    replicas = 10
  }

  # Precondition on the local_file resource.
  expect_failures = [local_file.service_config]
}

run "broken_platform_file" {
  command = plan

  variables {
    platform_config_file = "tests/fixtures/broken-platform.json"
  }

  # Postcondition on the data source.
  expect_failures = [data.local_file.platform]
}

run "allocated_port_is_reserved" {
  command = plan

  # Pretend the random provider picked 8080. `override_during = plan`
  # (Terraform 1.11+) makes the value known at plan time, so the
  # postcondition can be evaluated without applying.
  override_resource {
    target          = random_integer.port
    override_during = plan
    values = {
      result = 8080
    }
  }

  expect_failures = [random_integer.port]
}

run "expired_certificate_warns" {
  command = plan

  variables {
    certificate_status_file = "tests/fixtures/expired-certificate.json"
  }

  # A failing check block is only a warning during normal runs. In a test you
  # can still assert that it fails.
  expect_failures = [check.certificate_not_expired]
}
