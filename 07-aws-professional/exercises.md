# Module 7 Exercises

**Goal:** Practise the AWS patterns a professional Terraform codebase needs: account isolation, IAM review, serverless packaging, container design, private edge delivery, observability, and network cost control.

Exercises 1, 2, 4, and 7 can be completed at **$0**. Exercises 3, 5, and 6 create AWS resources: use the Free Tier where possible, set a budget alarm, and destroy everything when you finish.

## Exercise 1: Account Guard Rails

Build and break a cross-account role without creating a second AWS account.

**Requirements:**

- Work through the [m07-multi-account lab](../labs/m07-multi-account/README.md)
- Create a deploy role whose trust policy requires an `ExternalId`
- Compose its permissions from two `aws_iam_policy_document` data sources with `source_policy_documents`
- Attach a permission boundary that denies at least one action the attached policy allows
- Consume the role from a second provider configuration using `assume_role`
- Point `expected_account_id` at the wrong account and confirm the precondition aborts the plan with nothing created
- Run `terraform test` with `mock_provider` and no AWS credentials

**Then answer in a short note:** which control stopped the wrong-account apply — the provider, the trust policy, the boundary, or the precondition — and what each one would have done on its own?

## Exercise 2: IAM Policy Review

Review a policy the way a security engineer would.

**Requirements:**

- Take the trust policy and deploy policy from Exercise 1, plus any `AdministratorAccess` attachment in an early lab
- For each action in the deploy policy, record whether it is allowed by the identity policy, capped by the boundary, and still allowed after an SCP that denies a service such as `organizations:*`
- Add a condition key that restricts access to your organisation or account, and one that restricts by resource tag
- Demonstrate the `ForAllValues` empty-request behaviour with a policy that uses `ForAllValues:StringEquals` on a missing condition key
- Use `aws iam simulate-principal-policy` or Access Analyzer to confirm at least two decisions
- Write a one-page summary of which layer wins in each case

**Hint:** The [Lesson 2 evaluation model](./02-iam-deep-dive/README.md#how-a-request-is-decided) is the reference. An explicit deny always wins, and an SCP never grants.

## Exercise 3: Harden the Serverless API

Turn the runnable serverless lab into something you would leave running.

**Requirements:**

- Apply the [m07-serverless-api lab](../labs/m07-serverless-api/README.md)
- Restrict the Lambda role to the exact DynamoDB actions and table ARN it needs
- Set the log group retention to 14 days and add an alarm on Lambda `Errors` and `Throttles`
- Add a DynamoDB point-in-time recovery setting and confirm the plan explains any replacement
- Break `source_code_hash` on purpose, change the handler, and observe whether Terraform deploys the new code; then fix it
- Add an environment variable for the table name instead of hard-coding it in the handler
- Destroy the stack and confirm the log group is gone too

**Cost:** Designed to stay inside the Free Tier for a learning workload, but destroy it when you finish.

## Exercise 4: Container Design Review

Design an ECS service without paying for one.

**Requirements:**

- Follow the [Lesson 4 hands-on design exercise](./04-containers/README.md#hands-on-containerise-a-service)
- Reuse the VPC and ALB from [m04-vpc](../labs/m04-vpc/README.md) and [m04-alb-asg](../labs/m04-alb-asg/README.md)
- Write an ECR repository with immutable tags, scan on push, and a lifecycle policy
- Build the task definition with `jsonencode`, separate execution and task roles, and the `awslogs` driver
- Add a service with a Fargate and Fargate Spot capacity provider strategy, `target_type = "ip"`, and a deployment circuit breaker
- Add application autoscaling and `ignore_changes = [desired_count]`
- Produce a `terraform plan` and review it without applying; if you do apply, destroy as soon as the ALB returns a 200

**Then answer:** which parts of this configuration would fail first if the execution role and task role were swapped?

## Exercise 5: Private Static Site

Prove the origin cannot be reached directly.

**Requirements:**

- Apply the [m07-static-site-cdn lab](../labs/m07-static-site-cdn/README.md)
- Request the object directly from the S3 regional domain and record the status code (expect `403`)
- Request it through the CloudFront domain and record the status code (expect `200`)
- Read the bucket policy and explain how `AWS:SourceArn` ties it to this distribution
- Add a response headers policy with a strict transport security header and a content security policy
- Add a cache policy that forwards no unnecessary headers or cookies for a static site
- Destroy the stack and confirm the distribution and bucket are gone

**Cost:** Effectively $0 for a small object and low requests, but CloudFront and S3 still bill usage; destroy it.

## Exercise 6: Alarm Review

Make the Module 4 stack observable on purpose.

**Requirements:**

- Apply the [m04-alb-asg lab](../labs/m04-alb-asg/README.md), or plan it with `mock_provider` if you do not want to pay
- Create the log group yourself with explicit retention
- Add alarms for ALB 5xx rate and unhealthy targets, wired to an SNS topic
- Confirm the SNS email subscription by hand and record what `pending_confirmation` looked like before you clicked
- Add a composite alarm that collapses the two child alarms into one page
- Build a dashboard with `jsonencode` that shows the alarms, target health, and request count
- Review every alarm for `treat_missing_data` and add a runbook URL to each description
- Destroy the stack

**Cost:** The ALB costs roughly $0.05 per hour; destroy it the same session. Mocked plans cost $0.

## Exercise 7: Follow the NAT Bill

Find the most expensive avoidable network path in an account you can inspect.

**Requirements:**

- Apply the [m04-vpc lab](../labs/m04-vpc/README.md) without NAT, then add the S3 gateway endpoint to every private route table
- Show how the route table changes and confirm the endpoint is free
- Open Cost Explorer, filter to `NatGateway` usage types, and split the hourly line from the per-GB processing line
- Use VPC flow logs or the lab's own traffic to identify one service that should use an interface endpoint
- Write the interface-endpoint `for_each` for that service and assert with `mock_provider` that `private_dns_enabled` is true and the security group allows 443 only from the VPC CIDR
- Write a short recommendation: keep NAT, add a gateway endpoint, add an interface endpoint, or remove NAT entirely — with the trade-off stated

**Cost:** $0 if you do not create a NAT Gateway. Gateway endpoints are free.

## Module Challenge: Production Readiness Review

Pick the [Capstone](../capstone/README.md) or your own Terraform project and review it against this module.

**Requirements:**

- Every root module has an account-ID precondition and an explicit expected account
- CI uses OIDC roles scoped to repository, ref, and environment; no long-lived AWS keys exist
- IAM policies have no wildcard actions or resources that are not justified in writing
- Lambda and ECS services have separate execution and task roles, immutable image or package versions, and Terraform-managed log groups with retention
- CloudFront origins are private, or the reason they cannot be is documented
- Every alarm has an owner, a runbook URL, and a reviewed `treat_missing_data` setting
- Private subnets use gateway endpoints for S3 and DynamoDB, and any remaining NAT traffic is explained
- You can state the fixed monthly cost of the stack and the three largest variable costs

Write a one-page summary of the risks you found and the changes you made.

## Tips

- Set a budget alarm before creating any paid resource, and destroy labs in the same session
- Run `terraform plan` and read the cost-bearing resources before applying
- Prefer `terraform test` with `mock_provider` for policy and configuration checks that do not need real AWS
- Record the account ID from `aws sts get-caller-identity` before running a multi-account exercise
- When an IAM action is denied, check the SCP, boundary, identity policy, and resource policy in that order before changing anything
