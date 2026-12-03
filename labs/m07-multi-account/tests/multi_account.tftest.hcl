# These tests run offline. mock_provider replaces every AWS call with
# generated data, so `terraform test` passes with no credentials and creates
# nothing. One mock is needed per provider configuration, including the alias.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition  = "aws"
      dns_suffix = "amazonaws.com"
    }
  }
}

mock_provider "aws" {
  alias = "target"

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition  = "aws"
      dns_suffix = "amazonaws.com"
    }
  }
}

variables {
  expected_account_id = "111122223333"
  name_prefix         = "acme"
}

run "names_use_the_prefix" {
  command = plan

  assert {
    condition     = aws_iam_role.deploy.name == "acme-deploy"
    error_message = "The deploy role name should be name_prefix plus -deploy."
  }

  assert {
    condition     = aws_iam_policy.boundary.name == "acme-boundary"
    error_message = "The boundary policy name should be name_prefix plus -boundary."
  }
}

run "role_arn_matches_the_provider_configuration" {
  command = plan

  # The aws.target provider builds its role ARN from variables alone. If this
  # drifts from the role the stack creates, the assumption silently breaks.
  assert {
    condition     = output.deploy_role_arn_expected == "arn:aws:iam::111122223333:role/acme-deploy"
    error_message = "A single-account run should target the caller's own account."
  }
}

run "target_account_id_overrides_the_default" {
  command = plan

  variables {
    target_account_id = "444455556666"
  }

  assert {
    condition     = output.deploy_role_arn_expected == "arn:aws:iam::444455556666:role/acme-deploy"
    error_message = "Setting target_account_id should point the aws.target provider at the other account."
  }
}

run "boundary_is_attached_to_the_role" {
  command = plan

  # The boundary ARN is only known after apply, so override it during plan
  # (Terraform 1.11+) and check that the role picks it up.
  override_resource {
    target          = aws_iam_policy.boundary
    override_during = plan

    values = {
      arn = "arn:aws:iam::111122223333:policy/acme-boundary"
    }
  }

  assert {
    condition     = aws_iam_role.deploy.permissions_boundary == "arn:aws:iam::111122223333:policy/acme-boundary"
    error_message = "The deploy role must carry the permission boundary."
  }
}

run "verification_is_skipped_by_default" {
  command = plan

  assert {
    condition     = length(data.aws_caller_identity.target) == 0
    error_message = "verify_target_account defaults to false, so the aws.target provider should not be used."
  }
}

run "wrong_account_is_rejected" {
  command = plan

  variables {
    expected_account_id = "999988887777"
  }

  # The guard rail aborts the plan before any IAM resource is considered.
  expect_failures = [terraform_data.account_guard]
}

run "expected_account_id_must_be_twelve_digits" {
  command = plan

  variables {
    expected_account_id = "12345"
  }

  expect_failures = [var.expected_account_id]
}

run "short_external_id_is_rejected" {
  command = plan

  variables {
    external_id = "short"
  }

  expect_failures = [var.external_id]
}

run "assumed_account_mismatch_warns" {
  command = plan

  variables {
    verify_target_account = true
    target_account_id     = "444455556666"
  }

  # The mocked aws.target provider lands in 111122223333, not 444455556666,
  # so the check block warns. A check never blocks the run.
  expect_failures = [check.assumed_role_lands_in_target_account]
}
