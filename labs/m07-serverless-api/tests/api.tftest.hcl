# Every run uses `command = plan` against a mocked AWS provider, so the whole
# suite runs offline with no AWS credentials and creates nothing.
#
# The archive provider is NOT mocked: data.archive_file really zips src/ at
# plan time, which is what lets the source_code_hash assertion below be real.

mock_provider "aws" {
  # aws_iam_policy_document is rendered by the provider, so a mocked provider
  # would return a random string for `json`. aws_iam_role validates that the
  # value is JSON, so give the mock something valid to hand back.
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

run "function_is_configured" {
  command = plan

  assert {
    condition     = aws_lambda_function.api.function_name == "tf-course-items-api"
    error_message = "The function name should be the project name plus -api."
  }

  assert {
    condition     = aws_lambda_function.api.handler == "handler.handler"
    error_message = "The handler should point at handler.handler in src/handler.py."
  }

  assert {
    condition     = aws_lambda_function.api.runtime == "python3.13"
    error_message = "The default runtime should be python3.13."
  }

  assert {
    condition     = aws_lambda_function.api.architectures == tolist(["arm64"])
    error_message = "The default architecture should be arm64 for the Graviton discount."
  }

  assert {
    condition     = aws_lambda_function.api.timeout == 10
    error_message = "The default timeout should be 10 seconds, not Lambda's 3 second default."
  }

  assert {
    condition     = aws_lambda_function.api.memory_size == 256
    error_message = "The default memory size should be 256 MB."
  }
}

run "source_code_hash_tracks_the_zip" {
  command = plan

  assert {
    condition     = aws_lambda_function.api.source_code_hash == data.archive_file.handler.output_base64sha256
    error_message = "source_code_hash must come from archive_file, or code changes never deploy."
  }

  assert {
    condition     = data.archive_file.handler.output_size > 0
    error_message = "archive_file should have produced a non-empty zip from src/."
  }
}

run "environment_carries_config_not_secrets" {
  command = plan

  assert {
    condition     = aws_lambda_function.api.environment[0].variables["TABLE_NAME"] == "tf-course-items-table"
    error_message = "TABLE_NAME should be wired to the DynamoDB table name."
  }

  assert {
    condition     = aws_lambda_function.api.environment[0].variables["LOG_LEVEL"] == "INFO"
    error_message = "LOG_LEVEL should default to INFO."
  }

  assert {
    condition     = aws_lambda_function.api.environment[0].variables["TTL_SECONDS"] == "86400"
    error_message = "TTL_SECONDS should be the item_ttl_seconds variable rendered as a string."
  }
}

run "log_group_is_managed_with_retention" {
  command = plan

  assert {
    condition     = aws_cloudwatch_log_group.api.name == "/aws/lambda/tf-course-items-api"
    error_message = "The log group name must match /aws/lambda/<function-name> exactly."
  }

  assert {
    condition     = aws_cloudwatch_log_group.api.retention_in_days == 7
    error_message = "Retention must be set, otherwise logs are kept forever."
  }
}

run "table_is_on_demand_with_ttl" {
  command = plan

  assert {
    condition     = aws_dynamodb_table.items.billing_mode == "PAY_PER_REQUEST"
    error_message = "The table must be on-demand so an idle lab costs nothing."
  }

  assert {
    condition     = aws_dynamodb_table.items.hash_key == "id"
    error_message = "The partition key should be id."
  }

  assert {
    condition     = one(aws_dynamodb_table.items.ttl).attribute_name == "expires_at"
    error_message = "TTL should expire items using the expires_at attribute."
  }

  assert {
    condition     = one(aws_dynamodb_table.items.ttl).enabled
    error_message = "TTL should be enabled so the lab table cleans up after itself."
  }
}

run "api_routes_are_declared" {
  command = plan

  assert {
    condition     = aws_apigatewayv2_api.items.protocol_type == "HTTP"
    error_message = "This lab uses an HTTP API, not a WebSocket or REST API."
  }

  assert {
    condition     = aws_apigatewayv2_integration.lambda.payload_format_version == "2.0"
    error_message = "The handler is written for payload format 2.0."
  }

  assert {
    condition     = aws_apigatewayv2_integration.lambda.integration_type == "AWS_PROXY"
    error_message = "A Lambda-backed HTTP API uses the AWS_PROXY integration type."
  }

  assert {
    condition     = aws_apigatewayv2_route.put_item.route_key == "PUT /items/{id}"
    error_message = "The write route should be PUT /items/{id}."
  }

  assert {
    condition     = aws_apigatewayv2_route.get_item.route_key == "GET /items/{id}"
    error_message = "The read route should be GET /items/{id}."
  }

  assert {
    condition     = aws_apigatewayv2_stage.default.name == "$default"
    error_message = "The lab uses the $default stage so the URL has no stage prefix."
  }

  assert {
    condition     = aws_apigatewayv2_stage.default.auto_deploy
    error_message = "auto_deploy avoids managing deployments by hand."
  }
}

run "invoke_permission_is_scoped" {
  command = plan

  # execution_arn is only known after apply, so source_arn would be unknown
  # during plan. Pin it so the assertion below can be evaluated.
  override_resource {
    target          = aws_apigatewayv2_api.items
    override_during = plan

    values = {
      execution_arn = "arn:aws:execute-api:eu-west-1:111122223333:a1b2c3d4e5"
    }
  }

  assert {
    condition     = aws_lambda_permission.api_gateway.principal == "apigateway.amazonaws.com"
    error_message = "API Gateway must be the principal allowed to invoke the function."
  }

  assert {
    condition     = aws_lambda_permission.api_gateway.action == "lambda:InvokeFunction"
    error_message = "An HTTP API integration invokes with lambda:InvokeFunction."
  }

  assert {
    condition     = aws_lambda_permission.api_gateway.source_arn == "arn:aws:execute-api:eu-west-1:111122223333:a1b2c3d4e5/*/*"
    error_message = "source_arn must be scoped to this API's execution_arn rather than left empty."
  }
}

run "iam_policy_is_least_privilege" {
  command = plan

  # The rendered policy JSON comes from the provider, so it is mocked here.
  # Assert on the action list the configuration feeds into it instead.
  assert {
    condition     = tolist(output.lambda_dynamodb_actions) == tolist(["dynamodb:GetItem", "dynamodb:PutItem"])
    error_message = "The role should grant only the two actions src/handler.py calls."
  }

  assert {
    condition     = !contains(output.lambda_dynamodb_actions, "dynamodb:*")
    error_message = "The table policy must not grant wildcard DynamoDB actions."
  }

  assert {
    condition     = !contains(output.lambda_dynamodb_actions, "dynamodb:Scan")
    error_message = "The handler never scans the table, so the role must not be able to."
  }
}

run "rejects_a_non_python_runtime" {
  command = plan

  variables {
    lambda_runtime = "nodejs22.x"
  }

  expect_failures = [var.lambda_runtime]
}

run "rejects_an_unknown_architecture" {
  command = plan

  variables {
    lambda_architecture = "graviton"
  }

  expect_failures = [var.lambda_architecture]
}

run "rejects_an_invalid_log_retention" {
  command = plan

  variables {
    log_retention_days = 10
  }

  expect_failures = [var.log_retention_days]
}
