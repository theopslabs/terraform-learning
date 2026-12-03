output "api_base_url" {
  description = "Base URL of the HTTP API $default stage."
  value       = aws_apigatewayv2_stage.default.invoke_url
}

output "function_name" {
  description = "Name of the Lambda function."
  value       = aws_lambda_function.api.function_name
}

output "table_name" {
  description = "Name of the DynamoDB table."
  value       = aws_dynamodb_table.items.name
}

output "log_group_name" {
  description = "CloudWatch log group that Terraform manages for the function."
  value       = aws_cloudwatch_log_group.api.name
}

output "lambda_dynamodb_actions" {
  description = "DynamoDB actions granted to the function's execution role."
  value       = local.dynamodb_actions
}

output "source_code_hash" {
  description = "Base64 SHA256 of the deployment package produced by archive_file."
  value       = data.archive_file.handler.output_base64sha256
}

output "curl_put_item" {
  description = "Ready-to-run command that stores an item."
  value       = "curl -s -X PUT -H 'content-type: application/json' -d '{\"name\":\"widget\",\"qty\":3}' ${aws_apigatewayv2_stage.default.invoke_url}/items/abc123"
}

output "curl_get_item" {
  description = "Ready-to-run command that reads the item back."
  value       = "curl -s ${aws_apigatewayv2_stage.default.invoke_url}/items/abc123"
}
