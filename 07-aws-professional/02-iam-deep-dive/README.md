# Lesson 2: IAM Deep Dive

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [Identity Policies vs Resource Policies](#identity-policies-vs-resource-policies)
- [How a Request Is Decided](#how-a-request-is-decided)
- [Writing Policies in Terraform](#writing-policies-in-terraform)
- [Composing Documents](#composing-documents)
- [Least Privilege in Practice](#least-privilege-in-practice)
- [Trust Policies and the Confused Deputy](#trust-policies-and-the-confused-deputy)
- [Permission Boundaries](#permission-boundaries)
- [Service Roles vs Instance Profiles](#service-roles-vs-instance-profiles)
- [IAM Access Analyzer](#iam-access-analyzer)
- [Condition Keys Worth Knowing](#condition-keys-worth-knowing)
- [The ForAllValues and Null Gotcha](#the-forallvalues-and-null-gotcha)
- [Testing Policies Before You Trust Them](#testing-policies-before-you-trust-them)
- [Common IAM Mistakes and Fixes](#common-iam-mistakes-and-fixes)
- [Hands-On: IAM in the Multi-Account Lab](#hands-on-iam-in-the-multi-account-lab)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Identity Policies vs Resource Policies

AWS has two places to write permissions, and the difference decides where you put a rule.

| | Identity-based policy | Resource-based policy |
|---|----------------------|-----------------------|
| Attached to | A user, group or role | A resource: S3 bucket, KMS key, SQS queue, Secrets Manager secret, Lambda function |
| Answers | "What may this principal do?" | "Who may use this resource?" |
| Has a `Principal` element | No | **Yes, and it is required** |
| Cross-account | Needs the other side to agree | Can grant across accounts by itself |
| Terraform | `aws_iam_policy` + attachment, or `aws_iam_role_policy` | `aws_s3_bucket_policy`, `aws_kms_key.policy`, `aws_sqs_queue_policy`, ... |
| Typical use | "The payments role may read these two buckets" | "This bucket may be read by the analytics account" |

A trust policy is a resource-based policy that happens to live on an IAM role (`assume_role_policy`). That is why it has a `Principal` and an ordinary permissions policy does not — the mistake of putting a `Principal` in a permissions policy, or omitting it from a trust policy, accounts for a large share of IAM errors.

Only some services support resource-based policies. S3, KMS, SQS, SNS, Secrets Manager, Lambda, ECR, EFS, API Gateway, CloudWatch Logs and IAM roles do. EC2, RDS and DynamoDB tables do not — for those, cross-account access always means assuming a role.

## How a Request Is Decided

This is the part people get wrong, usually by remembering it as a simple priority list. It is better understood as: **one veto, then several gates that must all open.**

For every API call, AWS gathers all the policies that apply and evaluates them together:

1. **Start from an implicit deny.** Nothing is allowed by default.
2. **Any explicit `Deny`, in any policy type, ends the evaluation immediately.** An SCP, an RCP, an identity policy, a resource policy, a permission boundary or a session policy — a single `Effect: Deny` whose `Action`, `Resource` and `Condition` all match wins over every `Allow` anywhere. There is no "more specific policy", no ordering between policy types, and no way to override it except by removing the `Deny`.
3. **If there is no explicit deny, the request must be allowed by every applicable gate:**

| Gate | Applies when | Behaviour |
|------|--------------|-----------|
| Service control policy (SCP) | The principal is in an Organizations member account | Must allow. SCPs never grant |
| Resource control policy (RCP) | The resource is in an Organizations member account | Must allow. RCPs never grant |
| Identity-based and resource-based policies | Always | At least one must allow (see the rule below) |
| Permission boundary | A boundary is attached to the principal | Must allow |
| Session policy | Passed at `AssumeRole` time via `policy` / `policy_arns` | Must allow |

If no gate produced an `Allow`, the result is the implicit deny you started from.

The identity-vs-resource rule is the subtle one:

- **Same account.** An `Allow` in *either* the identity policy or the resource policy is enough. This is why an S3 bucket policy can grant a role access to a bucket even though the role's own policy says nothing about it.
- **Different accounts.** **Both** sides must allow. The caller's account must permit the action, and the resource's account must permit the caller. Either side can veto, and this is the most common cause of "but I gave it `s3:*`" confusion.

### Two exceptions worth memorising

- A **resource-based policy that names an IAM user's ARN directly** (not the account root) grants access in the same account even when a permission boundary would otherwise block it. Boundaries constrain what identity policies can grant; they do not constrain what another resource's owner chooses to hand out. If you are relying on a boundary as a hard ceiling, resource-based policies are the hole you need to close with an RCP or an SCP.
- A **trust policy is evaluated on its own** for `sts:AssumeRole`. The target role's permissions policy is irrelevant to whether the assumption succeeds; it only matters afterwards.

A worked example, same account:

```text
Request:  payments-role  →  s3:GetObject  on  acme-reports/2026/q1.csv

SCP on the OU                 : allows s3:*                        → gate open
Identity policy on the role   : allows s3:GetObject on acme-logs/* → no match
Bucket policy on acme-reports : allows s3:GetObject for payments-role → ALLOW
Permission boundary on role   : allows s3:*                        → gate open
Explicit denies               : none

Result: allowed (the bucket policy alone was enough, same account)
```

Change one line — the SCP denies `s3:*` outside `us-east-1`, and the bucket is in `eu-west-1` — and the result is denied, no matter what the other four policies say.

## Writing Policies in Terraform

There are three ways to produce the JSON, and they are not equally good.

```hcl
# 1. Heredoc JSON — avoid
resource "aws_iam_policy" "bad" {
  name = "reports-read"

  policy = <<-EOT
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Action": "s3:GetObject",
          "Resource": "arn:aws:s3:::${aws_s3_bucket.reports.id}/*"
        }
      ]
    }
  EOT
}
```

```hcl
# 2. jsonencode() — acceptable for tiny, static documents
resource "aws_iam_policy" "ok" {
  name = "reports-read"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.reports.arn}/*"
      }
    ]
  })
}
```

```hcl
# 3. aws_iam_policy_document — the default choice
data "aws_iam_policy_document" "reports_read" {
  statement {
    sid       = "ReadReports"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.reports.arn}/*"]
  }
}

resource "aws_iam_policy" "good" {
  name   = "reports-read"
  policy = data.aws_iam_policy_document.reports_read.json
}
```

| | Heredoc JSON | `jsonencode()` | `aws_iam_policy_document` |
|---|---|---|---|
| Syntax errors caught | Only by AWS, at apply time | By Terraform, at plan time | By Terraform **and** the provider's policy parser |
| Typo in `Effect` or `Action` keys | Silently wrong policy | Silently wrong policy | Rejected: the schema has real attribute names |
| Interpolation safety | A value with a quote breaks the JSON | Safe | Safe |
| Readability of conditions | Deeply nested braces | Nested maps | Flat `condition` blocks |
| Composition | Copy and paste | `concat()` on lists | `source_policy_documents` / `override_policy_documents` |
| Diffs in `terraform plan` | Whitespace noise | Clean | Clean, and normalised by the provider |
| Reuse across providers/accounts | None | None | A document is just a string; pass it anywhere |

The data source is preferred because it is the only option that is **validated**, **composable**, and **readable in a diff**. One caveat: it is computed by the provider, so in `terraform test` with `mock_provider` you must supply a `mock_data "aws_iam_policy_document"` block with a valid `json` default, or downstream resources reject the random mock value.

### The condition block

```hcl
statement {
  sid       = "ReadReportsFromOffice"
  effect    = "Allow"
  actions   = ["s3:GetObject"]
  resources = ["${aws_s3_bucket.reports.arn}/*"]

  condition {
    test     = "IpAddress"           # the operator
    variable = "aws:SourceIp"        # the condition key
    values   = ["203.0.113.0/24"]    # always a list
  }
}
```

Multiple `condition` blocks in one statement are **ANDed**. Multiple `values` in one block are **ORed**. That asymmetry is behind a lot of policies that are wider than their author intended.

### Principals

```hcl
statement {
  effect  = "Allow"
  actions = ["sts:AssumeRole"]

  principals {
    type        = "Service"          # or "AWS", "Federated", "*"
    identifiers = ["lambda.amazonaws.com"]
  }
}
```

## Composing Documents

Two arguments let one document build on another.

```hcl
# Published by the platform team, consumed everywhere.
data "aws_iam_policy_document" "baseline" {
  statement {
    sid       = "ReadOnlyDiscovery"
    effect    = "Allow"
    actions   = ["ec2:Describe*", "s3:List*"]
    resources = ["*"]
  }

  statement {
    sid       = "DenyOutsideAllowedRegions"
    effect    = "Deny"
    resources = ["*"]

    not_actions = ["iam:*", "sts:*", "organizations:*", "cloudfront:*", "route53:*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = ["us-east-1"]
    }
  }
}

data "aws_iam_policy_document" "service" {
  source_policy_documents = [data.aws_iam_policy_document.baseline.json]

  statement {
    sid       = "WriteOwnBucket"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.app.arn}/*"]
  }
}
```

| Argument | Effect |
|----------|--------|
| `source_policy_documents` | Merges the listed documents **underneath** this one. A statement here with the same `Sid` as a sourced statement **replaces** it |
| `override_policy_documents` | Merges the listed documents **on top** of this one. A statement in the override with a matching `Sid` wins |
| `source_json` / `override_json` | The older single-document forms. Prefer the plural list versions |

The `Sid` is the join key. Statements with no `Sid` are always appended, never merged, so if you intend to override something, give both statements the same `Sid` on purpose. The practical pattern:

- Platform team publishes `baseline` with `Sid`s like `DenyOutsideAllowedRegions`.
- Service teams source it and add their own statements.
- An exception for one team is an `override_policy_documents` entry with the matching `Sid`, which is visible in code review as "this team is opting out of the region deny".

## Least Privilege in Practice

"Least privilege" written from scratch produces either a policy that does not work or a policy full of `*`. The workable method is to **start from evidence**.

### Generate from CloudTrail

IAM Access Analyzer can read CloudTrail history for a role and produce a policy containing only the actions it actually used:

```bash
aws accessanalyzer start-policy-generation \
  --policy-generation-details '{"principalArn":"arn:aws:iam::111122223333:role/payments"}' \
  --cloud-trail-details file://cloudtrail-details.json

aws accessanalyzer get-generated-policy --job-id "$JOB_ID"
```

Treat the output as a **draft**:

- It only sees what happened in the window you gave it. A monthly batch job will be missing.
- It does not know which resource ARNs should be wildcards and which should be pinned.
- It produces no `Condition` elements.

### The tightening loop

1. Start from a deliberately generous policy in a **sandbox account**, never production.
2. Run the real workload, including the rare paths: failover, rotation, the quarterly report.
3. Generate a policy from CloudTrail, or read Access Analyzer's unused-access findings.
4. Replace `*` in `Resource` with real ARNs, keeping a wildcard only for the object-key part.
5. Add conditions: region, tag, organization.
6. Deploy to staging and watch CloudTrail for `AccessDenied` for a full business cycle.
7. Only then promote.

### Avoiding `*`

| Instead of | Write |
|------------|-------|
| `"Action": "*"` | The service prefixes you need, then the actions |
| `"Action": "s3:*"` | `s3:GetObject`, `s3:PutObject`, `s3:ListBucket` |
| `"Resource": "*"` for S3 | The bucket ARN **and** `"${bucket.arn}/*"` — they are two different resource types |
| `"Action": "iam:PassRole"` with `"Resource": "*"` | Specific role ARNs, plus `iam:PassedToService` |
| `kms:*` on all keys | `kms:Decrypt`, `kms:GenerateDataKey` on the one key ARN |

`iam:PassRole` with `Resource: "*"` deserves its own warning. Combined with permission to create or update almost any compute resource — `ec2:RunInstances`, `lambda:CreateFunction`, `lambda:UpdateFunctionConfiguration`, `ecs:RegisterTaskDefinition`, CloudFormation, Glue, SageMaker — it is a complete privilege escalation to any role in the account, including administrators. Scope `Resource` to specific role ARNs or an IAM path, and narrow further with `iam:PassedToService`.

A handful of actions are escalation primitives in their own right, because they let a principal rewrite its own permissions: `iam:PutUserPolicy`, `iam:PutRolePolicy`, `iam:PutGroupPolicy`, `iam:AttachUserPolicy`, `iam:AttachRolePolicy`, `iam:AttachGroupPolicy`, `iam:CreatePolicy` and `iam:CreatePolicyVersion`. If a role needs any of them, it needs a permission boundary.

Some actions genuinely require `Resource: "*"` because they are account-level: `ec2:DescribeInstances`, `s3:ListAllMyBuckets`, `iam:ListRoles`. Constrain those with conditions instead, and leave a comment saying why the wildcard is there.

## Trust Policies and the Confused Deputy

A confused deputy is a privileged intermediary tricked into using its privileges for someone else. In AWS it has two classic shapes.

### Shape one: a service acting on your behalf

When you let `glue.amazonaws.com` or `cloudtrail.amazonaws.com` assume a role, the service principal is shared by every AWS customer. Without a condition, another customer could configure *their* resource to use *your* role ARN, and the service would happily assume it.

```hcl
data "aws_iam_policy_document" "glue_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["glue.amazonaws.com"]
    }

    # "Only when the calling resource belongs to my account"
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    # "...and specifically this crawler"
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:glue:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:crawler/${var.crawler_name}"]
    }
  }
}
```

Include **both**. `aws:SourceAccount` is the safety net when you do not know the exact ARN; `aws:SourceArn` is the precise control. Most major services populate these keys — Glue, CloudTrail, Firehose, Lambda, S3 replication, SNS, SQS, DataSync, VPC Flow Logs — but not all do, so check the service's documentation before relying on it. Use a wildcard inside the ARN only for parts you genuinely cannot know at plan time.

### Shape two: a third party assuming your role

When a SaaS vendor assumes a role in your account, they do it from one account shared across all their customers. `sts:ExternalId` is the agreed per-customer handshake that stops the vendor from being tricked into using your role for another customer:

```hcl
condition {
  test     = "StringEquals"
  variable = "sts:ExternalId"
  values   = [var.external_id]
}
```

The vendor generates the value and both sides store it. It is not a secret in the credential sense; its job is to make the role un-assumable by anyone who was not told it, including the vendor's own other tenants.

### Trust policy mistakes

| Mistake | Consequence |
|---------|-------------|
| `Principal: {"AWS": "*"}` with no condition | Anyone in AWS can assume the role |
| Service principal with no `aws:SourceAccount` | Cross-tenant confused deputy |
| Trusting `:root` of a partner account | Any principal there, present or future, may assume it |
| Resource-scoped permissions written into the trust policy | They do nothing; trust policies only control `sts:AssumeRole` |
| `max_session_duration = 43200` on a chained role | Ignored. Chained sessions cap at one hour |

## Permission Boundaries

A permission boundary is a managed policy attached to a role or user that sets the **maximum** permissions that identity can ever have. It is the per-identity equivalent of an SCP.

**Effective permissions = (identity policies) ∩ (permission boundary)**, minus any explicit deny anywhere.

| A boundary does | A boundary does not |
|-----------------|---------------------|
| Cap what identity policies can grant | Grant anything by itself |
| Apply to roles and users | Apply to groups, or to the account root user |
| Survive any policy later attached to the role | Constrain resource-based policies that name the principal directly |
| Make delegated role creation safe | Replace SCPs; it is per-identity, not per-account |
| Show up as a separate gate in policy evaluation | Affect service-linked roles, which AWS manages |

### Why platform teams love them

The real problem a boundary solves is **delegation**. You want developers to create their own Lambda execution roles without opening a ticket, and without being able to create an administrator role. Grant `iam:CreateRole`, but only when the new role carries your boundary:

```hcl
data "aws_iam_policy_document" "delegate_role_creation" {
  statement {
    sid       = "CreateRolesOnlyWithTheBoundary"
    effect    = "Allow"
    actions   = ["iam:CreateRole", "iam:PutRolePolicy", "iam:AttachRolePolicy"]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/delegated/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.developer_boundary.arn]
    }
  }

  statement {
    sid    = "NeverLetThemRemoveOrChangeIt"
    effect = "Deny"

    actions = [
      "iam:DeleteRolePermissionsBoundary",
      "iam:PutRolePermissionsBoundary",
      "iam:DeletePolicy",
      "iam:CreatePolicyVersion",
      "iam:SetDefaultPolicyVersion",
    ]

    resources = [aws_iam_policy.developer_boundary.arn]
  }
}
```

Three things make this work, and all three are required:

1. The `iam:PermissionsBoundary` condition, so a created role must carry the boundary.
2. An IAM **path** (`role/delegated/*`), so developers cannot modify existing platform roles.
3. An explicit `Deny` on removing or rewriting the boundary policy itself.

Attaching one in Terraform is a single argument:

```hcl
resource "aws_iam_role" "lambda" {
  name                 = "delegated/orders-api"
  assume_role_policy   = data.aws_iam_policy_document.lambda_trust.json
  permissions_boundary = aws_iam_policy.developer_boundary.arn
}
```

A boundary with no `Allow` statements denies everything, which is a surprisingly common way to break a working role. A boundary is a ceiling, and a ceiling at floor level is a floor.

## Service Roles vs Instance Profiles

| | Service role | Instance profile |
|---|--------------|------------------|
| What it is | A role whose trust policy names an AWS service principal | A container that lets an **EC2 instance** receive a role |
| Terraform | `aws_iam_role` with the right trust policy | `aws_iam_instance_profile` wrapping an `aws_iam_role` |
| Consumed by | Lambda (`role`), ECS task (`task_role_arn`), Glue, CodeBuild | `aws_instance.iam_instance_profile`, or the `iam_instance_profile` block in `aws_launch_template` |
| Credentials delivered via | The service's own mechanism | IMDS, at `http://169.254.169.254/latest/meta-data/iam/security-credentials/` |

EC2 is the odd one out. Every other service takes a role ARN directly; EC2 needs the role wrapped in an instance profile, which is a historical artefact you simply have to remember.

```hcl
resource "aws_iam_role" "app" {
  name               = "app-instance"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

data "aws_iam_policy_document" "ec2_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_instance_profile" "app" {
  name = "app-instance"
  role = aws_iam_role.app.name
}

resource "aws_launch_template" "app" {
  name_prefix = "app-"

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only
  }
}
```

The capstone's compute module deliberately has **no** instance profile (`capstone/modules/compute/main.tf`): its instances only serve a static page, so giving them an identity would be permissions they do not need. That is the correct default. The moment those instances need to read a parameter from SSM, pull from S3 or write logs to CloudWatch, add the profile — and add only the actions that one workload performs.

Two rules that go with instance profiles:

- **Always require IMDSv2** (`http_tokens = "required"`). IMDSv1 is readable through a server-side request forgery bug in the application, which is how instance credentials get stolen.
- **Never bake credentials into `user_data`.** Provider 6.x stores `user_data` in plaintext in state and in the API, so anything you put there is visible to anyone who can read either.

## IAM Access Analyzer

Access Analyzer answers three different questions, and they correspond to three analyzer types.

| Question | Analyzer | What it reports |
|----------|----------|-----------------|
| What can be reached from **outside** my account or organization? | External access | Buckets, keys, roles, queues and secrets whose policies grant access to an external principal |
| What permissions has this principal **never used**? | Unused access | Unused roles, unused access keys, unused permissions within a role |
| What can be reached from **inside**, across account boundaries in my org? | Internal access | Cross-account paths within the organization |

Plus two features that are not analyzers at all:

- **Policy generation** from CloudTrail, described above.
- **Policy validation and custom policy checks**, which run the same engine `aws accessanalyzer validate-policy` uses and can be wired into CI to fail a pull request that widens access.

In Terraform:

```hcl
resource "aws_accessanalyzer_analyzer" "external" {
  analyzer_name = "external-access"
  type          = "ACCOUNT" # or ORGANIZATION from the delegated admin account
}

resource "aws_accessanalyzer_analyzer" "unused" {
  analyzer_name = "unused-access"
  type          = "ACCOUNT_UNUSED_ACCESS"

  configuration {
    unused_access {
      unused_access_age = 90

      analysis_rule {
        exclusion {
          account_ids = [data.aws_caller_identity.current.account_id]
        }
      }
    }
  }
}
```

An external-access analyzer is free. The unused-access and internal-access analyzers are charged per resource analysed per month, so check current pricing before enabling one organization-wide.

Validate policies in CI before they reach an account:

```bash
aws accessanalyzer validate-policy \
  --policy-type IDENTITY_POLICY \
  --policy-document file://policy.json \
  --query 'findings[?findingType!=`SUGGESTION`]'
```

Fail the build on any `ERROR` or `SECURITY_WARNING` finding. `SECURITY_WARNING` catches exactly the mistakes this lesson is about: a trust policy open to the world, `iam:PassRole` with `*`, a wildcard principal with no condition.

## Condition Keys Worth Knowing

| Key | Typical operator | Use it for |
|-----|------------------|------------|
| `aws:PrincipalOrgID` | `StringEquals` | "Anyone in my organization, nobody outside" — the best way to write a cross-account resource policy without listing accounts |
| `aws:PrincipalOrgPaths` | `ForAnyValue:StringLike` | The same, narrowed to one OU |
| `aws:PrincipalAccount` | `StringEquals` | Pin to specific accounts when you are not in an organization |
| `aws:SourceAccount` / `aws:SourceArn` | `StringEquals` / `ArnLike` | Confused deputy protection in service trust policies |
| `aws:RequestedRegion` | `StringNotEquals` in a `Deny` | Keep a role inside approved regions |
| `aws:SourceIp` | `IpAddress` / `NotIpAddress` | Office or VPN ranges. **Does not work for requests through a VPC endpoint** — use `aws:SourceVpce` or `aws:SourceVpc` |
| `aws:ResourceTag/<key>` | `StringEquals` | Attribute-based access control on existing resources |
| `aws:RequestTag/<key>` | `StringEquals` | Require a tag on creation |
| `aws:TagKeys` | `ForAllValues:StringEquals` | Restrict *which* tag keys may be set |
| `aws:PrincipalTag/<key>` | `StringEquals` | Match the caller's tag to the resource's tag |
| `aws:SecureTransport` | `Bool` | Deny plaintext HTTP on a bucket |
| `aws:MultiFactorAuthPresent` | `Bool` | Require MFA. Beware: it is **absent**, not false, for non-MFA sessions |
| `aws:ViaAWSService` | `Bool` | Allow a service to act on the principal's behalf without the IP restriction applying |
| `sts:ExternalId` | `StringEquals` | Third-party role assumption |
| `iam:PermissionsBoundary` | `StringEquals` | Delegated role creation |
| `iam:PassedToService` | `StringEquals` | Narrow `iam:PassRole` to one service |

A regional note: `aws:RequestedRegion` is **not present** for global services such as IAM, STS, Organizations, CloudFront, Route 53 and Support. A `Deny` written as `StringNotEquals aws:RequestedRegion` therefore matches those requests, because `StringNotEquals` is true when the key is missing. Always exclude global services with `NotAction`:

```hcl
statement {
  sid       = "DenyOutsideAllowedRegions"
  effect    = "Deny"
  resources = ["*"]

  not_actions = ["iam:*", "sts:*", "organizations:*", "cloudfront:*", "route53:*", "support:*"]

  condition {
    test     = "StringNotEquals"
    variable = "aws:RequestedRegion"
    values   = var.allowed_regions
  }
}
```

Omitting that `not_actions` list is the classic way to lock yourself out of your own account with a policy that looked harmless.

Tag keys have an inconsistency worth remembering: the values in `aws:TagKeys` are **case-sensitive**, but the `<key>` part of `aws:ResourceTag/<key>`, `aws:RequestTag/<key>` and `aws:PrincipalTag/<key>` is **not**.

## The ForAllValues and Null Gotcha

`ForAnyValue` and `ForAllValues` are set operators for condition keys that can hold multiple values, such as `aws:TagKeys`.

| Operator | True when |
|----------|-----------|
| `ForAnyValue:StringEquals` | **At least one** value in the request matches the list |
| `ForAllValues:StringEquals` | **Every** value in the request is in the list |

The trap: **`ForAllValues` is vacuously true when the key is missing or empty.** "Every element of an empty set matches" is logically true, so a statement meant to say "you may only set these tag keys" silently allows a request that sets no tags at all — and in a `Deny`, it matches every request that omits the key, which is far worse.

The fix is a `Null` condition on the **same key**, in the same statement:

```hcl
statement {
  sid       = "AllowRunInstancesWithApprovedTagKeysOnly"
  effect    = "Allow"
  actions   = ["ec2:RunInstances"]
  resources = ["*"]

  condition {
    test     = "ForAllValues:StringEquals"
    variable = "aws:TagKeys"
    values   = ["Alpha", "Beta"]
  }

  # Require the key to be present and non-null, so the ForAllValues above
  # cannot pass vacuously.
  condition {
    test     = "Null"
    variable = "aws:TagKeys"
    values   = ["false"]
  }
}
```

`Null` takes the string `"false"` ("the key must be present") or `"true"` ("the key must be absent"). Note the quotes: it is a string, not a boolean.

The mirror-image trap lives in `ForAnyValue`: it is **false** when the key is missing, so a `Deny` built on `ForAnyValue` lets a request through if it simply omits the key.

One more, specific to tag protection: a `Deny` that protects a tag key with `ForAnyValue:StringEquals` on `aws:TagKeys` is bypassed by re-casing the key, because `aws:TagKeys` values are case-sensitive and `PROTECTED-TAG` is not in a list containing `protected-tag`. Use `ForAnyValue:StringEqualsIgnoreCase` for deny lists on tag keys.

The same "missing key" logic explains `aws:MultiFactorAuthPresent`. For a session that was not created with MFA, the key is **absent**, not `false`, so `Bool: {"aws:MultiFactorAuthPresent": "false"}` in a `Deny` does not match. Write `"Null": {"aws:MultiFactorAuthPresent": "true"}` to catch "no MFA information at all".

## Testing Policies Before You Trust Them

The IAM policy simulator evaluates a request against all the policies that would apply, without making the call. It is the fastest way to answer "would this work" and "why is this denied".

```bash
# Will the payments role be allowed to read this object?
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::111122223333:role/payments \
  --action-names s3:GetObject \
  --resource-arns "arn:aws:s3:::acme-reports/2026/q1.csv" \
  --query 'EvaluationResults[].{Action:EvalActionName,Decision:EvalDecision,MatchedStatements:MatchedStatements[].SourcePolicyId}'
```

```text
[
  {
    "Action": "s3:GetObject",
    "Decision": "implicitDeny",
    "MatchedStatements": []
  }
]
```

`implicitDeny` means nothing allowed it; `explicitDeny` means something actively blocked it, and `MatchedStatements` names the policy to go and read.

Add context keys to test conditions:

```bash
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::111122223333:role/payments \
  --action-names s3:GetObject \
  --resource-arns "arn:aws:s3:::acme-reports/2026/q1.csv" \
  --context-entries 'ContextKeyName=aws:RequestedRegion,ContextKeyType=string,ContextKeyValues=eu-west-1'
```

Test a policy before it exists, straight from a Terraform output:

```bash
terraform output -raw deploy_policy_json > /tmp/policy.json

aws iam simulate-custom-policy \
  --policy-input-list "file:///tmp/policy.json" \
  --action-names s3:PutObject iam:CreateUser \
  --resource-arns "arn:aws:s3:::acme-tfstate/prod/terraform.tfstate"
```

Three important limits:

- The simulator **does not evaluate SCPs or resource control policies**. A call it says is allowed can still be denied by an organization policy.
- It does not fully model every resource-based policy; verify cross-account paths with a real call in a sandbox.
- It is a reasoning tool, not a gate. Pair it with `accessanalyzer validate-policy` in CI, which *does* catch structural problems.

## Common IAM Mistakes and Fixes

| Mistake | What goes wrong | Fix |
|---------|-----------------|-----|
| `"Resource": "*"` with `"Action": "s3:*"` | One compromised role reaches every bucket in the account | Name the bucket ARN and `"${arn}/*"`, and list the actions |
| Forgetting the bucket ARN itself | `ListBucket` fails while `GetObject` works | S3 needs two resources: the bucket for bucket-level actions, `bucket/*` for objects |
| `Principal` in a permissions policy | Silently ignored, policy is wider than it reads | `Principal` belongs only in resource-based and trust policies |
| Resource-scoped actions in a trust policy | They do nothing | Trust policies control `sts:AssumeRole` only; permissions go in a separate policy |
| Service trust policy with no `aws:SourceAccount` | Cross-tenant confused deputy | Add `aws:SourceAccount` and `aws:SourceArn` |
| `iam:PassRole` on `"*"` | Privilege escalation to any role in the account | Pin `Resource` to specific role ARNs plus `iam:PassedToService` |
| Region `Deny` without `NotAction` for global services | IAM and STS calls denied; you lock yourself out | Exclude `iam`, `sts`, `organizations`, `cloudfront`, `route53`, `support` |
| `ForAllValues` with no `Null` check | Passes vacuously when the key is absent | Add `Null` on the same key with `"false"` |
| `Bool aws:MultiFactorAuthPresent = false` in a `Deny` | Non-MFA sessions are not matched; the key is absent | Use `Null` with `"true"` |
| Expecting an `Allow` to beat a `Deny` | Access stays blocked, people add more `Allow`s | Find and remove the explicit `Deny`; nothing overrides one |
| Cross-account access with only the identity policy | `AccessDenied` from the resource's side | Both accounts must allow it; add the resource-based policy too |
| Permission boundary with only `Deny` statements | The role can do nothing at all | A boundary must `Allow` the ceiling it sets |
| `max_session_duration` above one hour on a chained role | Long applies die mid-run | Role chaining caps sessions at 3600 seconds |
| Inline policies everywhere (`aws_iam_role_policy`) | No reuse, no version history, hard to audit | Managed policies (`aws_iam_policy`) plus attachments; remember the 5-version limit per managed policy |
| Managing attachments with `aws_iam_policy_attachment` | It takes **exclusive** ownership and detaches everything else | Use `aws_iam_role_policy_attachment` (or the user/group equivalents) |
| `aws:SourceIp` on a role used from inside a VPC endpoint | Requests are denied; the key holds a private address | Use `aws:SourceVpce` or `aws:SourceVpc` |
| Heredoc JSON policies | Typos reach AWS; quotes in interpolated values break the document | `aws_iam_policy_document` |
| Long-lived IAM users for CI | Keys leak and never expire | OIDC federation and short-lived roles |

## Hands-On: IAM in the Multi-Account Lab

The [m07-multi-account lab](../../labs/m07-multi-account/README.md) is the hands-on for both lessons in this pair, and it costs **$0** because it creates IAM resources only. The parts that belong to this lesson:

- The **trust policy** is built with `aws_iam_policy_document`, including an `sts:ExternalId` condition and an optional `aws:PrincipalOrgID` condition added with a `dynamic "condition"` block.
- The **deploy policy** is composed from a base document with `source_policy_documents`, and the lab has you run `terraform output -raw deploy_policy_json | jq '.Statement[].Sid'` to see that a matching `Sid` overrode rather than duplicated.
- The **permission boundary** is a real managed policy. The "Break it" section has you create a second role with `AdministratorAccess` attached *and* the boundary, then watch `iam:CreateUser` fail.
- The region `Deny` uses `not_actions` for global services. Removing `iam` from that list and re-applying shows exactly how the missing-key behaviour of `StringNotEquals` locks a role out of IAM.

After the lab, point the simulator at the role you created:

```bash
aws iam simulate-principal-policy \
  --policy-source-arn "$(terraform output -raw deploy_role_arn)" \
  --action-names iam:CreateUser s3:GetObject \
  --resource-arns "arn:aws:s3:::example-terraform-state/prod/terraform.tfstate"
```

## Best Practices

- **Use `aws_iam_policy_document`** for every policy. Never heredoc JSON.
- **Compose, do not copy.** A published baseline plus `source_policy_documents` beats fifteen near-identical policies.
- **Generate from evidence.** CloudTrail and Access Analyzer first, hand-tightening second.
- **Two resources for S3**: the bucket ARN and `"${arn}/*"`.
- **Always add `aws:SourceAccount` and `aws:SourceArn`** to service trust policies.
- **Always add `sts:ExternalId`** when a third party assumes your role.
- **Attach a permission boundary to every role that can create roles or policies.**
- **Delegate role creation with `iam:PermissionsBoundary` + an IAM path + a `Deny` on removing the boundary.** All three.
- **Scope `iam:PassRole`** to named role ARNs.
- **Exclude global services from region denies** with `not_actions`.
- **Pair `ForAllValues` with `Null`** on the same key, every time.
- **Prefer `aws_iam_role_policy_attachment`** over the exclusive `aws_iam_policy_attachment`.
- **Require IMDSv2** on every instance that carries an instance profile, and give instances no profile when they need no identity.
- **Run `accessanalyzer validate-policy` in CI** and fail on `ERROR` and `SECURITY_WARNING`.
- **Enable an external-access analyzer in every account**; it is free.

## Summary

- Identity policies answer "what may this principal do", resource policies answer "who may use this resource", and a trust policy is a resource policy on a role
- An explicit `Deny` anywhere ends evaluation; after that, SCPs, RCPs, boundaries and session policies are gates that must all open
- Same account: an `Allow` in the identity **or** the resource policy is enough. Cross-account: **both** must allow
- A resource-based policy naming an IAM user ARN directly bypasses that user's permission boundary in the same account
- `aws_iam_policy_document` is validated, composable and readable; `source_policy_documents` merges underneath and `override_policy_documents` merges on top, joined by `Sid`
- Least privilege starts from CloudTrail and Access Analyzer evidence, then tightens resources and adds conditions
- `iam:PassRole` with `Resource: "*"` plus any compute-creation permission is full privilege escalation
- `aws:SourceAccount` and `aws:SourceArn` stop the service confused deputy; `sts:ExternalId` stops the third-party one
- A permission boundary caps, never grants, and makes delegated role creation safe when combined with an IAM path and a `Deny` on removing it
- EC2 needs an `aws_iam_instance_profile`; every other service takes a role ARN directly, and a workload with no AWS calls should have no role at all
- Access Analyzer covers external access, unused access, internal access, policy generation and policy validation
- `ForAllValues` is vacuously true when the key is absent — always pair it with `Null`
- The policy simulator explains decisions but does not evaluate SCPs

## Next Steps

Continue to [Lesson 3: Serverless on AWS](../03-serverless/README.md).
