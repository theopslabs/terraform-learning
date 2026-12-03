# Lesson 3: Serverless with Terraform

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [When Serverless Fits](#when-serverless-fits)
- [Packaging Code with archive_file](#packaging-code-with-archive_file)
- [Why source_code_hash Matters](#why-source_code_hash-matters)
- [The Lambda Function Resource](#the-lambda-function-resource)
- [Environment Variables and the Secrets Caveat](#environment-variables-and-the-secrets-caveat)
- [The Execution Role](#the-execution-role)
- [The CloudWatch Log Group Trap](#the-cloudwatch-log-group-trap)
- [Fronting Lambda with an HTTP API](#fronting-lambda-with-an-http-api)
- [Function URLs, HTTP API, and REST API](#function-urls-http-api-and-rest-api)
- [DynamoDB with Terraform](#dynamodb-with-terraform)
- [Least Privilege Between Lambda and DynamoDB](#least-privilege-between-lambda-and-dynamodb)
- [Packaging Alternatives for Larger Code](#packaging-alternatives-for-larger-code)
- [Concurrency and Cold Starts](#concurrency-and-cold-starts)
- [Hands-On: Serverless Item Store](#hands-on-serverless-item-store)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## When Serverless Fits

"Serverless" is not a virtue. It is a trade: you give up control over the host and accept a per-invocation billing model, and in return you stop operating servers. The question is never "is Lambda good?" but "does this workload's shape match Lambda's shape?"

| Workload shape | Lambda | Containers (ECS/EKS) | EC2 |
|----------------|--------|----------------------|-----|
| Bursty or spiky traffic, long idle periods | **Best.** You pay nothing while idle | Pays for idle tasks unless you scale to zero | Pays for idle instances |
| Steady high-throughput traffic (sustained RPS) | Gets expensive per request | **Best.** Cheaper per request at scale | Cheapest per request if you can keep it busy |
| Requests longer than 15 minutes | Impossible (hard limit) | Fine | Fine |
| Needs more than 10 GB memory or 6 vCPU | Impossible | Fine | Fine |
| Event-driven glue (S3 events, SQS, EventBridge, cron) | **Best.** The event sources are first-class | Needs a poller you write and operate | Needs a poller you write and operate |
| Latency-sensitive p99 with no tolerance for cold starts | Needs provisioned concurrency (costs money while idle) | **Best.** Warm processes | **Best** |
| Needs a specific kernel, GPU, or sidecar daemon | No | Possible (EKS, or EC2 launch type) | **Best** |
| Team has no container or Kubernetes experience | **Best.** Least operational surface | Steep learning curve | Moderate |

Two practical rules:

- **Start with Lambda** for anything event-driven, scheduled, or low-traffic. The cost of being wrong is small, and moving a well-factored handler into a container later is a day of work.
- **Move off Lambda** when the bill is dominated by sustained invocations, when you need an execution longer than 15 minutes, or when cold starts show up in your p99 and provisioned concurrency costs more than a Fargate task would.

The rest of this lesson builds the classic serverless triangle: **API Gateway → Lambda → DynamoDB**, all in Terraform.

## Packaging Code with archive_file

Terraform does not build software. It uploads an artifact. For a small function, the simplest way to produce that artifact is the `archive_file` data source from the `hashicorp/archive` provider, which zips a directory **at plan time**, before anything is sent to AWS.

```hcl
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }
}

data "archive_file" "handler" {
  type        = "zip"
  source_dir  = "${path.module}/src"
  output_path = "${path.module}/build/handler.zip"
}
```

Useful arguments:

| Argument | Purpose |
|----------|---------|
| `source_dir` | Zip a whole directory. Everything under it becomes the package root |
| `source_file` | Zip exactly one file |
| `source_content` / `source_content_filename` | Build a zip from a string, with no file on disk |
| `excludes` | Paths to leave out (`["__pycache__", "tests"]`) |
| `output_path` | Where the zip is written. Put this directory in `.gitignore` |
| `output_base64sha256` | The digest you feed to `source_code_hash` |

Because it is a **data source**, it runs during `terraform plan` and even during `terraform validate`-adjacent workflows that read data. That is what makes it convenient, and also what limits it: there is no build step, no dependency installation, no compilation. Pure-standard-library Python, a handful of JavaScript files, or a Go binary you built beforehand are its sweet spot.

> **Note:** The Python, Node.js, and Ruby managed runtimes ship with a version of the AWS SDK (`boto3` for Python), which is why the lab's handler can `import boto3` with an empty dependency list. AWS recommends vendoring the SDK into your package for production code so a runtime update never changes the SDK version under you.

## Why source_code_hash Matters

Here is the bug every team hits exactly once.

You deploy a function from `build/handler.zip`. You change `src/handler.py`, re-zip, and run `terraform apply`. Terraform says **No changes**. The old code is still running in production.

Why? Because `aws_lambda_function.filename` is just a path string. The path did not change, so from Terraform's point of view nothing changed. Terraform does not hash your zip on your behalf.

`source_code_hash` closes the loop:

```hcl
resource "aws_lambda_function" "api" {
  function_name = "items-api"
  filename      = data.archive_file.handler.output_path

  # Without this, editing the source does not produce a plan diff.
  source_code_hash = data.archive_file.handler.output_base64sha256

  role    = aws_iam_role.lambda.arn
  handler = "handler.handler"
  runtime = "python3.13"
}
```

`output_base64sha256` changes whenever the zipped content changes, so the attribute changes, so Terraform plans an update and uploads the new package. Treat `filename` + `source_code_hash` as a pair that always appear together; the same pairing applies to `s3_key` + `source_code_hash` when the artifact lives in S3.

A second subtlety: zip files are not byte-reproducible by default, because they record file modification times. `archive_file` normalises timestamps, so re-running it over unchanged sources produces the same digest and your plans stay quiet. A zip produced by a shell `zip` command in CI usually does **not**, and you get a spurious "code changed" diff on every run.

## The Lambda Function Resource

```hcl
resource "aws_lambda_function" "api" {
  function_name = "items-api"
  description   = "Item store backed by DynamoDB"

  filename         = data.archive_file.handler.output_path
  source_code_hash = data.archive_file.handler.output_base64sha256

  role    = aws_iam_role.lambda.arn
  handler = "handler.handler"
  runtime = "python3.13"

  memory_size   = 256
  timeout       = 10
  architectures = ["arm64"]

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
      LOG_LEVEL  = "INFO"
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.api.name
  }

  depends_on = [aws_cloudwatch_log_group.api]
}
```

The arguments that matter most:

| Argument | Notes |
|----------|-------|
| `handler` | `<module>.<function>` for Python and Node, e.g. `handler.handler` means `def handler(event, context)` in `handler.py`. Ignored for container images |
| `runtime` | A managed runtime identifier such as `python3.13` or `nodejs22.x`. Runtimes are deprecated on a published schedule; pin it in a variable so bumping it is one edit |
| `memory_size` | **Also sets CPU.** Lambda allocates vCPU proportionally to memory; around 1,769 MB you get a full vCPU. A CPU-bound function is often *cheaper* at 1,024 MB than at 128 MB because it finishes sooner |
| `timeout` | Seconds, max 900 (15 minutes). Default is 3, which is too low for anything that calls another AWS service. Set it deliberately, and keep it below the caller's timeout |
| `architectures` | `["arm64"]` (Graviton) or `["x86_64"]`. **arm64 is roughly 20% cheaper per GB-second** and usually as fast or faster for interpreted runtimes. Use it unless a binary dependency forces x86 |
| `reserved_concurrent_executions` | Caps how many concurrent executions this function may take from the account pool. `0` disables the function entirely |
| `publish` | Publishes an immutable version on each change, which you need for aliases and provisioned concurrency |

### A note on arm64

Switching `architectures` to `["arm64"]` **replaces nothing** - it is an in-place update - but your deployment package must contain arm64-compatible native code. Pure Python, pure JavaScript, and anything compiled for `linux/arm64` are fine; a wheel built for `manylinux_x86_64` is not. For the lab's standard-library handler, arm64 is a free discount.

## Environment Variables and the Secrets Caveat

`environment.variables` is the normal way to pass configuration such as a table name, a log level, or a feature flag. It is **not** a way to pass secrets.

Everything you put there is:

- Written to the Terraform state file in plaintext
- Shown in full in the Lambda console to anyone with `lambda:GetFunction`
- Returned by the `GetFunctionConfiguration` API
- Likely printed into CI logs by a verbose plan

```hcl
environment {
  variables = {
    TABLE_NAME = aws_dynamodb_table.items.name  # fine: not a secret
    LOG_LEVEL  = "INFO"                         # fine
    # DB_PASSWORD = var.db_password              # NO. Plaintext in state and console.
  }
}
```

The right patterns, in rough order of preference:

1. **Fetch at runtime.** Put the secret in Secrets Manager or SSM Parameter Store, give the execution role read access to that one ARN, and have the handler fetch and cache it on cold start. Terraform never sees the value.
2. **Pass the ARN, not the value.** `SECRET_ARN = aws_secretsmanager_secret.db.arn` is safe to put in an environment variable.
3. **Use an ephemeral value** if Terraform genuinely must handle the secret during apply, so it never lands in state. See [Ephemeral Values & Write-only Arguments](../../06-advanced-language-ops/05-ephemeral-values/README.md).

Setting `kms_key_arn` on the function encrypts environment variables with a customer-managed key at rest in AWS - it does **not** help with the Terraform state copy, and it does not hide the value from anyone who can call `GetFunction`.

## The Execution Role

Every Lambda function assumes an IAM role. Two parts: a trust policy that lets the Lambda service assume it, and permissions for what the code may do.

```hcl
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
  name               = "items-api-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}
```

`AWSLambdaBasicExecutionRole` is an AWS managed policy that grants exactly three actions: `logs:CreateLogGroup`, `logs:CreateLogStream`, and `logs:PutLogEvents`. Without it (or an equivalent inline policy) your function runs but produces **no logs at all**, which makes every subsequent problem invisible. Attach it first, always.

Related managed policies you will meet:

| Policy | Use it when |
|--------|-------------|
| `AWSLambdaBasicExecutionRole` | Always. CloudWatch Logs only |
| `AWSLambdaVPCAccessExecutionRole` | The function has a `vpc_config` and needs to manage ENIs |
| `AWSLambdaSQSQueueExecutionRole` | An SQS queue is an event source |
| `AWSLambdaDynamoDBExecutionRole` | A DynamoDB **stream** is an event source (not for table reads and writes) |

Everything else - reading a table, writing to S3, publishing to SNS - should be a narrow customer-managed policy you write yourself. See the DynamoDB section below.

## The CloudWatch Log Group Trap

This one quietly costs money for years.

If `/aws/lambda/<function-name>` does not exist when your function first runs, **Lambda creates it for you**, with `retention_in_days` unset, which means **Never expire**. Terraform did not create it, so Terraform does not know about it. It is not in state, it is not in the plan, and `terraform destroy` leaves it behind along with every log line it ever collected.

Create it yourself, explicitly:

```hcl
resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${var.function_name}"
  retention_in_days = 14

  tags = {
    Function = var.function_name
  }
}

resource "aws_lambda_function" "api" {
  function_name = var.function_name
  # ...

  # Create the log group before the function can race to create it.
  depends_on = [aws_cloudwatch_log_group.api]
}
```

Three details that make this work:

- **The name must match exactly.** `/aws/lambda/` plus the function name. Any other name and Lambda still creates the default group alongside yours, and you pay for both.
- **`depends_on` is doing real work.** Without it, Terraform may create the function and something may invoke it before the log group resource is created. Lambda wins the race, creates an unmanaged group, and your apply then fails with `ResourceAlreadyExistsException`. Alternatively, reference the group through `logging_config.log_group`, which creates the same dependency implicitly.
- **If you already lost the race**, import the existing group rather than deleting it:

```hcl
import {
  to = aws_cloudwatch_log_group.api
  id = "/aws/lambda/items-api"
}
```

The same trap applies to any AWS service that lazily creates its own log group. Make "the log group is a Terraform resource with a retention" a rule in your module template.

## Fronting Lambda with an HTTP API

API Gateway has two generations. **HTTP API** (`aws_apigatewayv2_*`) is the newer one: cheaper, lower latency, far fewer resources to wire up. **REST API** (`aws_api_gateway_*`) is the original: more features, more resources, more cost.

For a Lambda-backed JSON API, start with HTTP API. Four resources:

```hcl
resource "aws_apigatewayv2_api" "items" {
  name          = "items-api"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins = ["https://example.com"]
    allow_methods = ["GET", "PUT", "OPTIONS"]
    allow_headers = ["content-type"]
  }
}

resource "aws_apigatewayv2_integration" "lambda" {
  api_id = aws_apigatewayv2_api.items.id

  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "get_item" {
  api_id    = aws_apigatewayv2_api.items.id
  route_key = "GET /items/{id}"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.items.id
  name        = "$default"
  auto_deploy = true
}
```

Points worth memorising:

- **`integration_uri` is `invoke_arn`, not `arn`.** `invoke_arn` is the `arn:aws:apigateway:...` form the service expects. Using `arn` produces a confusing runtime 500.
- **`AWS_PROXY` + `payload_format_version = "2.0"`** is the modern pairing. Format 2.0 gives your handler `event["rawPath"]`, `event["requestContext"]["http"]["method"]`, and `event["pathParameters"]`; it also lets you return a plain object and have API Gateway wrap it. Format 1.0 is the REST-API-shaped event; pick one and write the handler for it.
- **The `$default` stage with `auto_deploy = true`** means you never manage deployments by hand. With a REST API you would also need `aws_api_gateway_deployment` and a `triggers` hash to force redeploys - a classic source of "I applied but the API did not change".
- **`route_key`** is `"<METHOD> <path>"`. `"$default"` catches everything, which is handy for a framework-style handler that does its own routing.

### Granting API Gateway permission to invoke

An IAM role on your side is not enough: Lambda needs a **resource-based policy** that names API Gateway as an allowed caller.

```hcl
resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowInvokeFromHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"

  # Scope to this API only. "/*/*" = any stage, any route.
  source_arn = "${aws_apigatewayv2_api.items.execution_arn}/*/*"
}
```

Forgetting `aws_lambda_permission` is the single most common reason a freshly applied API returns `{"message":"Internal Server Error"}`. Note `execution_arn`, not `arn`, and note that leaving `source_arn` off entirely would let *any* API Gateway in *any* account invoke your function.

## Function URLs, HTTP API, and REST API

A Lambda **function URL** is a built-in HTTPS endpoint on the function itself - one resource, no API Gateway at all.

```hcl
resource "aws_lambda_function_url" "api" {
  function_name      = aws_lambda_function.api.function_name
  authorization_type = "NONE" # or "AWS_IAM"

  cors {
    allow_origins = ["https://example.com"]
    allow_methods = ["GET", "POST"]
  }
}

output "function_url" {
  value = aws_lambda_function_url.api.function_url
}
```

With `authorization_type = "NONE"`, AWS still requires an explicit permission with `function_url_auth_type` set, so remember:

```hcl
resource "aws_lambda_permission" "function_url" {
  statement_id           = "AllowPublicFunctionUrl"
  action                 = "lambda:InvokeFunctionUrl"
  function_name          = aws_lambda_function.api.function_name
  principal              = "*"
  function_url_auth_type = "NONE"
}
```

Choosing between the three:

| Capability | Lambda Function URL | API Gateway HTTP API | API Gateway REST API |
|------------|--------------------|----------------------|----------------------|
| Terraform resources to wire up | 1 (+1 permission) | 4 (+1 permission) | 6+ (+1 permission) |
| Request cost | **Free** (you pay only Lambda) | ~$1.00 per million | ~$3.50 per million |
| Custom domain | No (front it with CloudFront) | Yes | Yes |
| Routing to multiple backends | No - one function | Yes | Yes |
| Path parameters and method routing | Your code does it | **Yes, declarative** | Yes, declarative |
| Auth options | IAM, or none | IAM, JWT/OIDC, Lambda authorizer | IAM, Cognito, Lambda authorizer, API keys |
| Usage plans, API keys, throttling per client | No | No | **Yes** |
| Request/response transformation (VTL) | No | No | **Yes** |
| WAF integration | Via CloudFront only | Via CloudFront only | **Yes, directly** |
| Private (VPC endpoint) API | No | No | **Yes** |
| Caching | No | No | **Yes** |
| mTLS | No | Yes | Yes |
| Latency overhead | Lowest | Low | Higher |

Rules of thumb:

- **Function URL** for a webhook receiver, an internal tool, or a single-purpose endpoint you will front with CloudFront anyway.
- **HTTP API** is the default for a new JSON API. It covers the needs of most services at a third of the cost.
- **REST API** when you need something only it has: API keys and usage plans, a private API, request caching, direct WAF, or VTL transformations.

## DynamoDB with Terraform

```hcl
resource "aws_dynamodb_table" "items" {
  name         = "items"
  billing_mode = "PAY_PER_REQUEST"

  hash_key  = "pk"
  range_key = "sk"

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  attribute {
    name = "owner"
    type = "S"
  }

  global_secondary_index {
    name            = "by-owner"
    hash_key        = "owner"
    range_key       = "sk"
    projection_type = "KEYS_ONLY"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  deletion_protection_enabled = false # true in production

  tags = {
    Service = "items"
  }
}
```

What each piece does:

| Element | Notes |
|---------|-------|
| `billing_mode = "PAY_PER_REQUEST"` | On-demand. No capacity planning, scales instantly, costs nothing when idle. The right default for new tables and for every learning lab. Switch to `PROVISIONED` (with `read_capacity`/`write_capacity`) only when traffic is steady and you have measured that it is cheaper |
| `hash_key` | The partition key. Chosen badly, it is the thing you cannot fix later without a migration. It must spread writes evenly |
| `range_key` | Optional sort key. Makes the primary key composite and enables range queries within a partition |
| `attribute` blocks | **Only key attributes.** DynamoDB is schemaless; you declare an attribute here only because a primary key or an index uses it. Declaring an unused attribute is an apply-time error |
| `global_secondary_index` | A different access pattern over the same data. Has its own partition/sort key and its own throughput. `projection_type` is `ALL`, `KEYS_ONLY`, or `INCLUDE` with `non_key_attributes` - project the minimum, because a GSI is a full copy of what it projects |
| `ttl` | DynamoDB deletes items whose `expires_at` (a Unix epoch **number**) is in the past, free of charge, within roughly 48 hours. Perfect for sessions, caches, and idempotency keys |
| `point_in_time_recovery` | Continuous backups with second-level restore for the last 35 days. Cheap insurance; enable it on anything you would miss |
| `deletion_protection_enabled` | Blocks `DeleteTable` even from Terraform. Set it `true` for production tables and accept that destroying them becomes a two-step operation |

> **Warning:** Changing `hash_key`, `range_key`, or an `attribute` used by a key **forces replacement of the table**, which deletes your data. Check every DynamoDB plan for `# forces replacement` before approving it, and keep `prevent_destroy` in a `lifecycle` block on production tables.

## Least Privilege Between Lambda and DynamoDB

The lazy version is `AmazonDynamoDBFullAccess` on the execution role. Do not. It grants every action on every table in the account, including `DeleteTable`.

Write the policy from the handler's actual API calls, scoped to the exact table ARN:

```hcl
data "aws_iam_policy_document" "lambda_dynamodb" {
  statement {
    sid    = "ItemCrud"
    effect = "Allow"

    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
      "dynamodb:Query",
    ]

    resources = [
      aws_dynamodb_table.items.arn,
      "${aws_dynamodb_table.items.arn}/index/*",
    ]
  }
}

resource "aws_iam_role_policy" "lambda_dynamodb" {
  name   = "items-table-access"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_dynamodb.json
}
```

Details that catch people out:

- **Indexes need their own ARN.** A `Query` against `table/items/index/by-owner` is denied by a policy that lists only `table/items`. Hence the `/index/*` entry.
- **`Scan` is absent on purpose.** If your handler does not scan, do not grant it. Adding it later is one line; removing it after someone writes a scan is a negotiation.
- **Use `aws_iam_policy_document`**, not a heredoc JSON string. It validates structure, interpolates ARNs without quoting bugs, and shows a readable diff.
- **Never use `resources = ["*"]`** with DynamoDB actions. A typo in a table name then silently works against the wrong table.

The mirror image applies at the API layer: `aws_lambda_permission` with a `source_arn` scoped to one API is the least-privilege version of "let API Gateway call me".

## Packaging Alternatives for Larger Code

`archive_file` has a hard ceiling: a direct zip upload is limited to **50 MB**, and `archive_file` stores the whole zip in Terraform state as part of the data source result. Three alternatives, in increasing order of capability:

### 1. Zip in S3

```hcl
resource "aws_s3_object" "package" {
  bucket = aws_s3_bucket.artifacts.id
  key    = "lambda/items-api-${data.archive_file.handler.output_base64sha256}.zip"
  source = data.archive_file.handler.output_path
  etag   = data.archive_file.handler.output_md5
}

resource "aws_lambda_function" "api" {
  s3_bucket        = aws_s3_object.package.bucket
  s3_key           = aws_s3_object.package.key
  source_code_hash = data.archive_file.handler.output_base64sha256
  # ...
}
```

Raises the limit to 250 MB unzipped, keeps the artifact out of Terraform state, and gives you a versioned history of deployments. Putting the digest in the S3 key makes every deployment immutable and rollback a matter of pointing at an older key.

### 2. Lambda layers

Put shared dependencies in an `aws_lambda_layer_version` and keep the function package to your own code. Good for a fat dependency shared by many functions; poor for a single function, where it just adds a moving part.

### 3. Container image

```hcl
resource "aws_lambda_function" "api" {
  function_name = "items-api"
  role          = aws_iam_role.lambda.arn
  package_type  = "Image"
  image_uri     = "${aws_ecr_repository.api.repository_url}:${var.image_tag}"

  # handler and runtime are not set for container images.
}
```

Up to **10 GB** of image, any runtime you like, and the same build toolchain as the rest of your containers. The cost is that Terraform cannot build the image - something else must build and push it to ECR before `terraform apply` runs. That chicken-and-egg problem is the subject of the next lesson.

**Who builds the artifact?** For anything beyond a toy, the honest answer is CI, not Terraform. A `null_resource` with a `local-exec` provisioner that runs `pip install` or `docker build` works on your laptop and then fails in a different way on everyone else's. Build in CI, publish a versioned artifact, and pass its identifier into Terraform as a variable.

## Concurrency and Cold Starts

### Concurrency

Lambda scales by running more copies of your function. Each concurrent request gets its own execution environment.

| Control | What it does |
|---------|--------------|
| Account concurrency limit | Default 1,000 concurrent executions per region, shared by every function. Raise it with a quota request |
| `reserved_concurrent_executions` | Carves a fixed slice out of the account pool for one function. It is both a **guarantee** (nobody else can starve it) and a **cap** (it can never exceed it). `0` turns the function off |
| Provisioned concurrency | Pre-initialised environments that are always warm. Configured via `aws_lambda_provisioned_concurrency_config` against a published version or alias. Costs money per hour, whether used or not |

The classic outage: one noisy function (a retry storm, a flood of S3 events) consumes the whole account pool and every other function in the region starts returning throttles. Reserve concurrency on the functions you cannot afford to lose, and cap the ones that can spike.

### Cold starts

A cold start is the time to download your package, start the runtime, and run module-level code before the first invocation. Typical magnitudes: tens of milliseconds for a small Python or Node package; hundreds of milliseconds to seconds for a large JVM or .NET package; add 1-2 seconds if the function has a `vpc_config` and needs a fresh ENI (much less than it used to, but not zero).

What actually helps:

- **Keep the package small.** Download time is proportional to size.
- **Do expensive work at module scope**, not per invocation: create the boto3 client, parse config, and fetch secrets once, outside the handler. Those survive between warm invocations.
- **Prefer arm64 and a modern runtime.** Both initialise faster.
- **Use SnapStart** (`snap_start` block) for Java, where it removes most of the penalty.
- **Use provisioned concurrency** only when you have measured a p99 problem and priced the alternative. It reintroduces the idle cost that made you choose Lambda in the first place.

What does not help: a scheduled "ping" event to keep the function warm. It keeps *one* environment warm and does nothing for the eleventh concurrent request.

## Hands-On: Serverless Item Store

Work through the [m07-serverless-api lab](../../labs/m07-serverless-api/README.md). It builds the full triangle - Lambda, HTTP API, DynamoDB - with an inline Python handler zipped by `archive_file`, and it stays inside the AWS free tier.

You will:

1. Read `src/handler.py` and see how an HTTP API payload format 2.0 event is routed.
2. Apply the stack and exercise `PUT /items/{id}` and `GET /items/{id}` with `curl`.
3. Edit the handler and confirm that `source_code_hash` produces a plan diff - then comment it out and watch Terraform claim there are no changes.
4. Confirm the log group is managed by Terraform, with a 7-day retention instead of "Never expire".
5. Run `terraform test` with `mock_provider` so the whole suite passes offline, with no AWS credentials.
6. Destroy everything and verify nothing is left behind.

## Best Practices

- **Always pair `filename`/`s3_key` with `source_code_hash`.** Without it, code changes do not deploy.
- **Always create the CloudWatch log group yourself**, named `/aws/lambda/<function-name>`, with an explicit `retention_in_days`.
- **Default to arm64.** Same code, ~20% cheaper, usually faster.
- **Set `timeout` and `memory_size` deliberately.** The defaults (3 s, 128 MB) are wrong for almost every real function.
- **Never put secrets in `environment.variables`.** Pass an ARN and fetch at runtime.
- **Scope `aws_lambda_permission` with `source_arn`.** An unscoped permission is a public invoke button.
- **Write IAM policies from the handler's actual API calls**, scoped to exact ARNs including `/index/*` for DynamoDB GSIs.
- **Start with `PAY_PER_REQUEST`** on DynamoDB and enable point-in-time recovery on anything you would miss.
- **Read every DynamoDB plan for `forces replacement`**, and protect production tables with `prevent_destroy`.
- **Build artifacts in CI, not in Terraform.** Pass a version, tag, or digest in as a variable.
- **Prefer HTTP API over REST API** unless you need a REST-only feature.

## Summary

- Serverless fits bursty, event-driven, short-running work; containers and EC2 win on sustained throughput, long executions, and special hardware
- **`archive_file`** zips code at plan time, and **`source_code_hash = ...output_base64sha256`** is what makes a code change visible to Terraform
- `aws_lambda_function` ties together the role, handler, runtime, memory (which also sets CPU), timeout, and architecture; **arm64 is the cheaper default**
- Environment variables are **plaintext in state and in the console** - pass ARNs, not secrets
- The execution role needs `AWSLambdaBasicExecutionRole` for logs, plus a narrow customer-managed policy for everything else
- **Create the log group explicitly**, or Lambda creates an unmanaged one with infinite retention
- HTTP API is four resources and a third of the cost of REST API; **`aws_lambda_permission` with a scoped `source_arn`** is mandatory for either
- A **function URL** is the simplest option when you need one endpoint and no routing
- DynamoDB: `PAY_PER_REQUEST`, declare **only key attributes**, project the minimum into GSIs, enable TTL and PITR
- Concurrency is an account-wide shared pool; reserve it for the functions that matter and cap the ones that can spike

## Next Steps

When the workload outgrows a 15-minute limit, a 10 GB package, or Lambda's per-request pricing, the next stop is containers. Continue to [Lesson 4: Containers on AWS](../04-containers/README.md).
