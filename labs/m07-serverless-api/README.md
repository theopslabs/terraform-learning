# Lab: Serverless Item Store

**Module:** 7 | **Lesson:** 3 | **Time:** 45–60 minutes | **Cost:** ~$0 inside the AWS Free Tier, but not free forever - destroy it

## Goal

Build the classic serverless triangle end to end: an **API Gateway HTTP API** in front of a **Lambda function** that stores and reads items in a **DynamoDB table**. The Python handler lives in this repository and is zipped by the `archive_file` data source at plan time, so there is no build step and no artifact to upload by hand.

When it is running you will `curl` a real HTTPS endpoint, store a JSON item, read it back, break `source_code_hash` on purpose to see why code changes sometimes refuse to deploy, and confirm that the CloudWatch log group is managed by Terraform rather than conjured by Lambda with infinite retention.

Lesson: [Serverless with Terraform](../../07-aws-professional/03-serverless/README.md)

## Cost

Everything here is designed to sit inside the free tier for a learning workload:

| Resource | Why it is effectively $0 |
|----------|--------------------------|
| DynamoDB table | `PAY_PER_REQUEST`, so you pay per request, not for provisioned capacity. A few dozen requests and a handful of kilobytes are far below the free allowance, and an idle table costs nothing |
| Lambda function | 256 MB, arm64, invoked a few times. The Lambda free tier covers 1M requests and 400,000 GB-seconds per month |
| API Gateway HTTP API | The HTTP API free tier covers 1M requests per month for the first 12 months; beyond that it is about $1.00 per million |
| CloudWatch Logs | 7-day retention on a handful of log lines. The first 5 GB of ingestion per month is free |

**This is "effectively free", not "free forever".** Free-tier allowances differ between old and new accounts (see [resources/versions.md](../../resources/versions.md) for the 2025 Free Tier change), they are per month, and they end. A table and a function you forget about will eventually appear on a bill, and the log group will keep collecting data. Run [Cleanup](#cleanup) when you finish, and set an AWS Budget before you start.

## What you will learn

- How `archive_file` packages a Lambda function at plan time, with no build step
- Why `source_code_hash` is the difference between "deployed" and "Terraform says no changes"
- How to wire an HTTP API to Lambda: `_api`, `_integration`, `_route`, `_stage`, and `aws_lambda_permission`
- Why the CloudWatch log group must be a Terraform resource, not something Lambda creates
- How to write a DynamoDB access policy from the handler's actual API calls
- How `mock_provider`, `mock_data`, and `override_resource` let `terraform test` prove all of this offline

## Before you start

- Terraform 1.11+ (`terraform version`)
- AWS credentials configured (`aws sts get-caller-identity`)
- `curl` and, optionally, `jq` for readable output
- An AWS Budget alarm, as for every lab that touches a real account

The offline test suite needs none of the above except Terraform.

## Files

| Path | Purpose |
|------|---------|
| `versions.tf` | Terraform and provider constraints (`aws`, `archive`) and the provider block |
| `variables.tf` | Region, naming, Lambda shape, log retention, item TTL - each with validation |
| `main.tf` | `archive_file`, DynamoDB table, IAM role and policies, log group, Lambda, HTTP API |
| `outputs.tf` | API base URL, resource names, the package digest, and ready-to-run `curl` commands |
| `src/handler.py` | The function: standard library plus `boto3`, which ships with the Python runtime |
| `tests/api.tftest.hcl` | Eleven offline tests using `mock_provider`, three of them `expect_failures` |
| `terraform.tfvars.example` | Sample inputs; copy to `terraform.tfvars` if you want to change defaults |

`build/handler.zip` is produced by `archive_file` and is git-ignored.

## The API

| Method and path | Behaviour |
|-----------------|-----------|
| `PUT /items/{id}` | Stores the JSON body as an item under that id, adding `updated_at` and `expires_at` |
| `GET /items/{id}` | Returns the item, or `404` with a JSON error |
| `GET /health` | Returns `{"status":"ok","table":"..."}` |

Items carry a TTL of `item_ttl_seconds` (one day by default), so DynamoDB expires anything you leave behind at no charge.

## Run it

```bash
cd labs/m07-serverless-api
terraform init
terraform apply
```

## Expected output

```text
Apply complete! Resources: 12 added, 0 changed, 0 destroyed.

Outputs:

api_base_url = "https://a1b2c3d4e5.execute-api.eu-west-1.amazonaws.com"
curl_get_item = "curl -s https://a1b2c3d4e5.execute-api.eu-west-1.amazonaws.com/items/abc123"
curl_put_item = "curl -s -X PUT -H 'content-type: application/json' -d '{\"name\":\"widget\",\"qty\":3}' https://a1b2c3d4e5.execute-api.eu-west-1.amazonaws.com/items/abc123"
function_name = "tf-course-items-api"
lambda_dynamodb_actions = tolist([
  "dynamodb:GetItem",
  "dynamodb:PutItem",
])
log_group_name = "/aws/lambda/tf-course-items-api"
source_code_hash = "x1Kd7m0Q4r2Bv8YwL5sNc3Tj9hFgE6pA0uZq1iO2eRk="
table_name = "tf-course-items-table"
```

Note the `$default` stage: there is no `/prod` or `/v1` in the URL.

## Exercise the API

Capture the base URL once:

```bash
API=$(terraform output -raw api_base_url)
echo "$API"
```

Check it is alive:

```bash
curl -s "$API/health"
```

```json
{"status": "ok", "table": "tf-course-items-table"}
```

Store an item:

```bash
curl -s -X PUT \
  -H 'content-type: application/json' \
  -d '{"name":"widget","qty":3,"owner":"alice"}' \
  "$API/items/abc123"
```

```json
{"stored": {"name": "widget", "qty": 3, "owner": "alice", "id": "abc123", "updated_at": 1764000000, "expires_at": 1764086400}}
```

Read it back:

```bash
curl -s "$API/items/abc123" | jq .
```

```json
{
  "item": {
    "expires_at": "1764086400",
    "id": "abc123",
    "name": "widget",
    "owner": "alice",
    "qty": "3",
    "updated_at": "1764000000"
  }
}
```

Numbers come back as strings because the handler serialises DynamoDB's `Decimal` type with `default=str`. That is a deliberate simplification; a production handler would convert them properly.

Ask for something that does not exist:

```bash
curl -s -o /dev/null -w '%{http_code}\n' "$API/items/nope"
```

```text
404
```

Hit a route that is not declared on the API at all:

```bash
curl -s "$API/items"
```

```json
{"message":"Not Found"}
```

That message comes from API Gateway, not your handler - no route matched, so Lambda was never invoked. Compare it with the handler's own JSON errors above: knowing which layer answered is half of debugging an HTTP API.

Read the logs:

```bash
aws logs tail "$(terraform output -raw log_group_name)" --since 10m
```

## Break it

### 1. Remove source_code_hash

Edit a string in `src/handler.py` - change `"status": "ok"` to `"status": "alive"` - then run:

```bash
terraform apply
curl -s "$API/health"
```

You get `{"status": "alive", ...}`. The zip content changed, `output_base64sha256` changed, and Terraform uploaded the new package.

Now comment out the `source_code_hash` line in `main.tf`, change the string again, and run `terraform plan`:

```text
No changes. Your infrastructure matches the configuration.
```

Terraform compares `filename`, which is still `./build/handler.zip`. The path did not change, so as far as Terraform is concerned nothing did - even though the bytes behind that path are different. This is the single most common serverless Terraform bug. Restore the line, apply, and confirm the new string is live.

### 2. Delete the aws_lambda_permission

```bash
terraform destroy -target=aws_lambda_permission.api_gateway -auto-approve
curl -s "$API/health"
```

```json
{"message":"Internal Server Error"}
```

API Gateway is allowed to *try*, but Lambda's resource-based policy no longer names it, so the invoke is denied. Nothing appears in the function's log group, because the function never ran. `terraform apply` puts it back.

### 3. Narrow the IAM policy

In `main.tf`, remove `"dynamodb:PutItem"` from `local.dynamodb_actions`, apply, then:

```bash
curl -s -X PUT -H 'content-type: application/json' -d '{"name":"x"}' "$API/items/zzz"
```

```json
{"error": "storage failure", "code": "AccessDeniedException"}
```

This time the function *did* run - the log group has a full stack trace - and the handler turned a `ClientError` into a 500. `GET` still works, which is exactly what least privilege looks like when you get it slightly wrong. Put the action back and apply.

### 4. Try to break the table

Change `hash_key` from `"id"` to `"item_id"` (and the matching `attribute` block) and run `terraform plan` **without applying**:

```text
  # aws_dynamodb_table.items must be replaced
-/+ resource "aws_dynamodb_table" "items" {
      ~ hash_key = "id" -> "item_id" # forces replacement
```

`forces replacement` on a DynamoDB table means "delete the table and all its data, then create a new one". Revert the change. In production, a `lifecycle { prevent_destroy = true }` block turns this plan into an error instead of a prompt.

### 5. Confirm the log group is yours

```bash
aws logs describe-log-groups \
  --log-group-name-prefix "/aws/lambda/$(terraform output -raw function_name)" \
  --query 'logGroups[].[logGroupName,retentionInDays]' --output table
```

```text
-----------------------------------------------
|            DescribeLogGroups                |
+-------------------------------+-------------+
|  /aws/lambda/tf-course-items-api |  7        |
+-------------------------------+-------------+
```

`7`, not `None`. Had Lambda created the group itself, retention would be null - never expire - and `terraform destroy` would leave it behind. Try it: delete the `aws_cloudwatch_log_group` resource and the `depends_on` entry, apply, invoke the API, and watch Lambda create an unmanaged group that your state knows nothing about. Then `terraform destroy` and see it survive. Restore the resource and `import` the group if you want to adopt it.

## Run the tests

```bash
terraform test
```

```text
tests/api.tftest.hcl... in progress
  run "function_is_configured"... pass
  run "source_code_hash_tracks_the_zip"... pass
  run "environment_carries_config_not_secrets"... pass
  run "log_group_is_managed_with_retention"... pass
  run "table_is_on_demand_with_ttl"... pass
  run "api_routes_are_declared"... pass
  run "invoke_permission_is_scoped"... pass
  run "iam_policy_is_least_privilege"... pass
  run "rejects_a_non_python_runtime"... pass
  run "rejects_an_unknown_architecture"... pass
  run "rejects_an_invalid_log_retention"... pass
tests/api.tftest.hcl... tearing down
tests/api.tftest.hcl... pass

Success! 11 passed, 0 failed.
```

The whole suite runs **offline with no AWS credentials**. Three details are worth reading in `tests/api.tftest.hcl`:

- `mock_provider "aws" {}` replaces every AWS API call with generated values, so `command = plan` never contacts AWS. The `archive` provider is deliberately *not* mocked, which is why `data.archive_file.handler.output_size > 0` is a real assertion about a real zip.
- `mock_data "aws_iam_policy_document"` supplies valid JSON. Without it, the mock returns a random string and `aws_iam_role` rejects it with `"assume_role_policy" contains an invalid JSON policy`. Mocking a provider means mocking the parts of it that only render data, too.
- `override_resource` with `override_during = plan` pins the API's `execution_arn`, which is otherwise unknown until apply, so the `source_arn` scoping assertion can be evaluated during plan.

Try breaking one: change the expected runtime in `function_is_configured` to `python3.12` and re-run. You get a failed assertion with both values printed. Change it back.

## Cleanup

Destroy everything as soon as you are finished. Nothing here is expensive, but nothing here is free in perpetuity either.

```bash
terraform destroy
```

```text
Destroy complete! Resources: 12 destroyed.
```

Verify that the state is empty and that the log group really is gone:

```bash
terraform state list                 # should print nothing

aws logs describe-log-groups \
  --log-group-name-prefix /aws/lambda/tf-course-items-api \
  --query 'logGroups[].logGroupName' --output text    # should print nothing

aws dynamodb list-tables \
  --query "TableNames[?contains(@, 'tf-course-items')]" --output text
```

Then remove local artifacts:

```bash
rm -rf .terraform build terraform.tfstate terraform.tfstate.backup terraform.tfvars
```

Keep `.terraform.lock.hcl`: it is committed so every learner gets the same provider build.

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `{"message":"Internal Server Error"}` on every request | `aws_lambda_permission` is missing or its `source_arn` does not match this API. Check `terraform state list \| grep permission` |
| `{"message":"Not Found"}` from API Gateway | No route matches. Route keys are exact: `GET /items/{id}`, not `GET /items/{itemId}` |
| `{"error":"storage failure","code":"AccessDeniedException"}` | The execution role lacks the DynamoDB action the handler called. Check `local.dynamodb_actions` and the table ARN |
| Apply fails with `ResourceAlreadyExistsException` on the log group | Lambda created the group first. Add an `import` block for `/aws/lambda/<function-name>`, or delete the group in the console and re-apply |
| `terraform apply` says no changes after editing `src/handler.py` | `source_code_hash` is missing or not wired to `data.archive_file.handler.output_base64sha256` |
| `InvalidParameterValueException: Unzipped size must be smaller than ...` | Something large ended up in `src/`. Check `excludes` on the `archive_file` data source |
| `terraform test` fails with `invalid JSON policy` | `mock_data "aws_iam_policy_document"` was removed from the test file |
| `Error: creating Lambda Function: ... runtime` | The runtime identifier was deprecated. Set `lambda_runtime` to a currently supported `python3.x` value |
| Table name already exists | Another lab or learner used the default. Set `project_name` in `terraform.tfvars` |
| `curl` returns nothing and hangs | You are using the API id without the full `execute-api` hostname. Use `terraform output -raw api_base_url` |

## Next

Continue to [Lesson 4: Containers on AWS](../../07-aws-professional/04-containers/README.md) to see what changes when the workload outgrows Lambda.
