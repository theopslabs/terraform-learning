locals {
  function_name = "${var.project_name}-api"
  table_name    = "${var.project_name}-table"
  log_group     = "/aws/lambda/${var.project_name}-api"

  # Exactly the two DynamoDB calls src/handler.py makes. Kept in a local so
  # the list is easy to review and easy to assert on in tests/.
  dynamodb_actions = [
    "dynamodb:GetItem",
    "dynamodb:PutItem",
  ]
}

# ---------------------------------------------------------------------------
# Packaging: archive_file runs at PLAN time and zips src/ into build/.
# output_base64sha256 is what makes a source change visible to Terraform.
# ---------------------------------------------------------------------------

data "archive_file" "handler" {
  type        = "zip"
  source_dir  = "${path.module}/src"
  output_path = "${path.module}/build/handler.zip"
  excludes    = ["__pycache__"]
}

# ---------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------

resource "aws_dynamodb_table" "items" {
  name         = local.table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  server_side_encryption {
    enabled = true
  }

  # Point-in-time recovery is billed per GB-month. Enable it on anything you
  # would miss; it is off here only to keep the lab at $0.
  point_in_time_recovery {
    enabled = false
  }

  deletion_protection_enabled = false

  tags = {
    Name = local.table_name
  }
}

# ---------------------------------------------------------------------------
# Execution role: logs plus exactly the three DynamoDB actions the handler uses
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda" {
  name               = "${local.function_name}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "lambda_dynamodb" {
  statement {
    sid    = "ItemReadWrite"
    effect = "Allow"

    actions   = local.dynamodb_actions
    resources = [aws_dynamodb_table.items.arn]
  }
}

resource "aws_iam_role_policy" "lambda_dynamodb" {
  name   = "${local.function_name}-dynamodb"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_dynamodb.json
}

# ---------------------------------------------------------------------------
# Logs: created explicitly so retention is managed and destroy cleans up
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "api" {
  name              = local.log_group
  retention_in_days = var.log_retention_days

  tags = {
    Name = local.log_group
  }
}

# ---------------------------------------------------------------------------
# The function
# ---------------------------------------------------------------------------

resource "aws_lambda_function" "api" {
  function_name = local.function_name
  description   = "Item store for the m07-serverless-api lab"

  filename         = data.archive_file.handler.output_path
  source_code_hash = data.archive_file.handler.output_base64sha256

  role    = aws_iam_role.lambda.arn
  handler = "handler.handler"
  runtime = var.lambda_runtime

  memory_size   = var.lambda_memory_size
  timeout       = var.lambda_timeout
  architectures = [var.lambda_architecture]

  environment {
    variables = {
      # Not secrets: environment variables are plaintext in state and console.
      TABLE_NAME  = aws_dynamodb_table.items.name
      LOG_LEVEL   = var.log_level
      TTL_SECONDS = tostring(var.item_ttl_seconds)
    }
  }

  # Win the race against Lambda's own log group creation.
  depends_on = [
    aws_cloudwatch_log_group.api,
    aws_iam_role_policy_attachment.lambda_basic,
  ]

  tags = {
    Name = local.function_name
  }
}

# ---------------------------------------------------------------------------
# API Gateway HTTP API
# ---------------------------------------------------------------------------

resource "aws_apigatewayv2_api" "items" {
  name          = "${var.project_name}-http-api"
  description   = "HTTP API in front of the item store Lambda"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "lambda" {
  api_id = aws_apigatewayv2_api.items.id

  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
  timeout_milliseconds   = 29000
}

resource "aws_apigatewayv2_route" "put_item" {
  api_id    = aws_apigatewayv2_api.items.id
  route_key = "PUT /items/{id}"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

resource "aws_apigatewayv2_route" "get_item" {
  api_id    = aws_apigatewayv2_api.items.id
  route_key = "GET /items/{id}"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

resource "aws_apigatewayv2_route" "health" {
  api_id    = aws_apigatewayv2_api.items.id
  route_key = "GET /health"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.items.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = 10
    throttling_rate_limit  = 5
  }
}

resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowInvokeFromHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"

  # Scoped to this API only: any stage, any route.
  source_arn = "${aws_apigatewayv2_api.items.execution_arn}/*/*"
}
