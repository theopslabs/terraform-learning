# Lesson 1: Multi-Account AWS

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [Why More Than One Account?](#why-more-than-one-account)
- [One Account With Tags vs Many Accounts](#one-account-with-tags-vs-many-accounts)
- [AWS Organizations in One Page](#aws-organizations-in-one-page)
- [The Role-Chaining Model](#the-role-chaining-model)
- [Provider Aliases and assume_role](#provider-aliases-and-assume_role)
- [Passing Providers Into Modules](#passing-providers-into-modules)
- [Where State Lives](#where-state-lives)
- [Per-Account OIDC Roles for CI](#per-account-oidc-roles-for-ci)
- [Repository and Stack Layout](#repository-and-stack-layout)
- [Identity Data Sources](#identity-data-sources)
- [The Account Guard Rail](#the-account-guard-rail)
- [Hands-On: Multi-Account Guard Rails](#hands-on-multi-account-guard-rails)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why More Than One Account?

Everything you have built so far has lived in one AWS account. That is the right place to learn, and the wrong place to run a company. An AWS account is the strongest isolation boundary AWS offers, and almost every reason to use more than one comes back to that.

| Reason | What a single account costs you |
|--------|---------------------------------|
| **Blast radius** | One wildcard IAM policy, one bad `terraform destroy`, one compromised CI token reaches production *and* dev at once |
| **Service quotas** | Quotas such as VPCs per region, Lambda concurrency and EIPs are **per account per region**. A load test in staging can starve production |
| **Billing** | Cost allocation by tag depends on everybody tagging correctly forever. Cost allocation by account is automatic and cannot be forgotten |
| **Security boundary** | Policies, CloudTrail trails, GuardDuty findings and incident response are naturally scoped per account |
| **Compliance scope** | An auditor can be given exactly one account, instead of being told "ignore the resources tagged `env=dev`" |
| **Clean deletion** | Closing an account disposes of everything in it. There is no equivalent "delete everything tagged X" that is actually reliable |

The most common real-world shape is one account per environment per workload: `acme-payments-prod`, `acme-payments-staging`, `acme-payments-dev`, plus shared accounts for logging, security tooling and the deployment pipeline itself.

## One Account With Tags vs Many Accounts

Separation by tag is not wrong; it is just much weaker. It is worth knowing exactly where it breaks down.

| Concern | Tags in one account | Separate accounts |
|---------|---------------------|-------------------|
| Enforcement | Needs IAM conditions on `aws:ResourceTag` for every service, and many services tag inconsistently | Free. The boundary is the API endpoint itself |
| Quotas | Shared | Independent |
| Mistakes | A typo in a resource filter touches everything | A typo stops at the account edge |
| Cost reporting | Needs activated cost allocation tags and discipline | Automatic, per account |
| IAM complexity | Many long, condition-heavy policies | Short policies plus one trust relationship per account |
| Day-one effort | Low | Higher: Organizations, SSO, a bootstrap stack per account |
| Terraform complexity | One provider | One provider configuration per account, passed explicitly |

Use tags **inside** an account for ownership and cost attribution. Use accounts **between** environments for isolation. They solve different problems, and teams that use tags for isolation usually discover the difference during an incident.

## AWS Organizations in One Page

This is a read-only overview. You do not need to write Organizations policies to use multi-account Terraform, but you need to recognise them when they block you.

- **Organization** - a container with one **management account** (which should run no workloads) and many **member accounts**.
- **Organizational Unit (OU)** - a folder of accounts. A typical layout is `Security`, `Infrastructure`, `Workloads/Prod`, `Workloads/NonProd`, `Sandbox`, `Suspended`.
- **Service Control Policy (SCP)** - a policy attached to the root, an OU or an account that sets the **maximum** permissions for principals in those accounts. An SCP never grants anything; it only filters. Even the account's administrator cannot exceed it.
- **Resource Control Policy (RCP)** - the same idea applied to resources rather than principals.
- **Delegated administrator** - a member account allowed to administer one service (GuardDuty, Access Analyzer, IAM Identity Center) on the organization's behalf, so the management account stays empty.

SCPs you will meet in practice deny leaving the organization, deny disabling CloudTrail or GuardDuty, deny creating IAM users, and restrict `aws:RequestedRegion`. When Terraform suddenly gets `AccessDenied` for an action your role clearly allows, an SCP is the usual culprit, and no amount of editing the role will fix it.

Writing and attaching SCPs with Terraform (`aws_organizations_policy`, `aws_organizations_policy_attachment`) is a landing-zone topic in its own right. Most teams use AWS Control Tower or an established landing-zone module rather than hand-rolling it.

## The Role-Chaining Model

Cross-account Terraform never uses the target account's long-lived credentials. It starts with one identity and *assumes* a role in each account it needs to touch.

```text
GitHub Actions OIDC token
        │
        ▼  sts:AssumeRoleWithWebIdentity
arn:aws:iam::<pipeline-acct>:role/github-terraform
        │
        ▼  sts:AssumeRole  (+ ExternalId, + PrincipalOrgID)
arn:aws:iam::<prod-acct>:role/terraform-deploy
        │
        ▼
    AWS API calls in the prod account
```

Two policies must agree before that second arrow works:

1. The **trust policy** on `terraform-deploy` in the prod account must allow the pipeline role as a principal for `sts:AssumeRole`.
2. The **identity policy** on `github-terraform` in the pipeline account must allow `sts:AssumeRole` on that role's ARN.

Miss either one and you get `AccessDenied`, with an error that does not tell you which side failed.

### Trust policy conditions worth having

```hcl
data "aws_iam_policy_document" "deploy_trust" {
  statement {
    sid     = "AllowPipelineRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.pipeline_account_id}:role/github-terraform"]
    }

    # Agreed handshake value. Defends against the confused deputy problem
    # when a third party assumes the role on your behalf.
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [var.external_id]
    }

    # Even if someone recreates a role with the same ARN in a different
    # organization, they are not in yours.
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalOrgID"
      values   = [var.organization_id]
    }
  }
}
```

A few facts that save hours:

- **`ExternalId` is not a secret.** It is a value both sides agree on so that a shared deputy (a SaaS vendor, a shared automation account) cannot be tricked into using *your* role on someone else's behalf. Treat it as non-guessable, but do not build security on its confidentiality.
- **`aws:PrincipalOrgID`** is populated for principals inside an AWS organization. It is the cleanest way to say "anyone in my org, nobody outside", and it survives new accounts being added.
- **Role chaining caps the session at one hour.** When a role assumes another role, `max_session_duration` above 3600 seconds is silently ignored. Long applies that run past the hour fail mid-way, which is a nasty way to learn this.
- Trusting `arn:aws:iam::<account>:root` means "any principal in that account that is *also* allowed `sts:AssumeRole` by its own identity policy". It is broader than naming a role ARN, and it delegates the decision to the other account's administrators.

## Provider Aliases and assume_role

A provider configuration is "one set of credentials and one region". To touch two accounts you need two configurations.

```hcl
# Default: the account your credentials already resolve to.
provider "aws" {
  region = var.region
}

provider "aws" {
  alias  = "prod"
  region = var.region

  assume_role {
    role_arn     = "arn:aws:iam::${var.prod_account_id}:role/terraform-deploy"
    session_name = "terraform-${var.stack_name}"
    external_id  = var.external_id
  }
}

provider "aws" {
  alias  = "logging"
  region = var.region

  assume_role {
    role_arn = "arn:aws:iam::${var.logging_account_id}:role/terraform-deploy"
  }
}
```

Then point individual resources at a configuration:

```hcl
resource "aws_s3_bucket" "app" {
  provider = aws.prod
  bucket   = "acme-payments-prod-assets"
}
```

The `assume_role` block accepts `role_arn`, `session_name`, `external_id`, `duration`, `policy`, `policy_arns`, `source_identity`, `tags` and `transitive_tag_keys`. The two you will reach for beyond `role_arn` are `external_id` and `session_name` — a good session name shows up in CloudTrail and tells an investigator which pipeline made a change.

### The rule that catches everyone

**A provider configuration may not depend on a resource attribute.** Terraform must be able to configure providers before it plans, so this fails:

```hcl
provider "aws" {
  alias = "prod"

  assume_role {
    # Will not work: the role does not exist yet at configuration time.
    role_arn = aws_iam_role.deploy.arn
  }
}
```

Build the ARN from variables and locals instead, and create the role in a separate **bootstrap** stack that runs once per account:

```hcl
locals {
  deploy_role_arn = "arn:aws:iam::${var.prod_account_id}:role/terraform-deploy"
}
```

This is why multi-account setups almost always have a small bootstrap stack (roles, state bucket, OIDC provider) and then everything else.

### Where credentials come from

Terraform does not have its own credential system; it uses the AWS SDK chain. In order: explicit provider arguments, environment variables, the shared config and credentials files (including `profile` and `source_profile`), container credentials, then the instance metadata service. Three practical consequences:

- `AWS_PROFILE` in your shell is enough to switch the default provider between accounts.
- A `profile` in `~/.aws/config` can do the role assumption itself (`role_arn` + `source_profile`), which is often nicer for humans than `assume_role` in the provider.
- In CI there is no profile. The pipeline gets a role via OIDC and Terraform assumes onwards from there.

## Passing Providers Into Modules

A reusable module must never contain a `provider` block. It declares which configurations it expects, and the caller supplies them. This is covered in depth in [Module Design for Reuse](../../06-advanced-language-ops/06-module-design/README.md); here is the multi-account shape of it.

Inside the module:

```hcl
# modules/cross-account-bucket/versions.tf
terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = ">= 6.0"
      configuration_aliases = [aws.workload, aws.logging]
    }
  }
}
```

```hcl
# modules/cross-account-bucket/main.tf
resource "aws_s3_bucket" "data" {
  provider = aws.workload
  bucket   = var.bucket_name
}

resource "aws_s3_bucket" "access_logs" {
  provider = aws.logging
  bucket   = "${var.bucket_name}-logs"
}
```

At the call site:

```hcl
module "payments_data" {
  source = "./modules/cross-account-bucket"

  providers = {
    aws.workload = aws.prod
    aws.logging  = aws.logging
  }

  bucket_name = "acme-payments-prod-data"
}
```

| Rule | Why |
|------|-----|
| Keys on the left of `=` are the module's **internal** names | They come from `configuration_aliases` |
| Values on the right are the **caller's** configurations | The caller decides which account each alias means |
| If you pass `providers`, the module inherits nothing else | Pass the default too: `aws = aws` |
| A module with `configuration_aliases` can never be used without `providers` | Which is good: the account choice stays visible at the call site |
| `for_each` on a module cannot vary its providers | One module call per account, or one stack per account |

That last row matters. You cannot write `for_each = var.accounts` and have each instance land in a different account, because provider configurations are static. Teams solve this with one root module per account, driven by a workflow matrix.

## Where State Lives

State is the one thing that must *not* be per-workload-account, because it is how you recover when an account is in a bad state.

The standard arrangement:

- A dedicated **shared-services** (or management, or operations) account owns one S3 bucket per region for all Terraform state.
- Every stack writes to a distinct key: `s3://acme-tfstate/<account-alias>/<env>/<stack>/terraform.tfstate`.
- Locking uses S3 natively. Since Terraform 1.10 the backend writes a `<key>.tflock` object with a conditional write, so no DynamoDB table is needed. See [Remote State & Backends](../../03-intermediate/05-remote-state-and-backends/README.md).
- The bucket is encrypted with a **customer-managed KMS key**, versioned, and blocks public access.

```hcl
terraform {
  backend "s3" {
    bucket       = "acme-tfstate"
    key          = "payments/prod/network/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    kms_key_id   = "arn:aws:kms:us-east-1:444455556666:key/abcd1234-..."
    use_lockfile = true
  }
}
```

### Cross-account access to the bucket

Backend credentials are resolved **before** any provider block, from the ambient AWS credential chain (or the backend's own `assume_role` block). The pipeline identity therefore needs access to the bucket directly.

```hcl
data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid    = "AllowOrgDeployRolesToReadWriteTheirOwnPrefix"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalOrgID"
      values   = [var.organization_id]
    }
  }

  statement {
    sid    = "AllowListingForLocking"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]

    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalOrgID"
      values   = [var.organization_id]
    }
  }
}
```

Using `Principal: "*"` with an `aws:PrincipalOrgID` condition is a deliberate, common pattern: it means "every principal in my organization and nobody else", without listing account IDs that change every month. It is only safe because the condition is on the *principal*, not on a header the caller controls.

The KMS key needs matching treatment. Encryption and decryption of state objects happen under the caller's identity, so the key policy must allow the same principals:

```hcl
data "aws_iam_policy_document" "state_key" {
  statement {
    sid    = "AllowOrgPrincipalsToUseTheKey"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
    ]

    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalOrgID"
      values   = [var.organization_id]
    }
  }
}
```

A KMS key policy always needs a statement giving the key's own account root full `kms:*`, or the key becomes unmanageable. Do not remove it.

| Symptom | Almost always means |
|---------|---------------------|
| `AccessDenied` on `GetObject` for the state file | The *backend* identity, not the assumed deploy role, lacks bucket access |
| `AccessDenied` mentioning KMS on `terraform init` | Key policy missing the caller, or the deploy role missing `kms:Decrypt` |
| Lock acquired by a run that finished hours ago | A crashed run left a `.tflock` object; delete it only after confirming nothing is applying |

## Per-Account OIDC Roles for CI

Long-lived access keys in CI are the single most common source of leaked AWS credentials. GitHub Actions can exchange its own identity token for AWS credentials with no stored secret at all. The mechanics are covered in [CI/CD with Terraform](../../05-advanced/03-cicd-with-terraform/README.md) and practised in the [m05-ci lab](../../labs/m05-ci/README.md). What changes in a multi-account world is *how many roles you need* and *how tightly each is scoped*.

```hcl
data "aws_iam_policy_document" "github_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # The subject claim is what scopes the role. Without it, ANY repository
    # on GitHub can assume this role.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:acme/payments-infra:ref:refs/heads/main"]
    }
  }
}
```

Design rules that hold up:

| Rule | Reason |
|------|--------|
| One OIDC role **per account per environment** | A dev pipeline failure cannot reach prod |
| Always pin `:sub` to a repository **and** a ref or environment | `repo:acme/*` lets any repo in the org deploy anything |
| Give the plan job a read-only role, the apply job a write role | Pull requests from forks never need write access |
| Require a GitHub **environment** with reviewers for the prod `:sub` | Turns "merge to main" into "merge plus an approval" |
| Keep the OIDC provider itself in a bootstrap stack | It is account-wide infrastructure, not per-workload |

Two roles per account is the usual shape: `github-terraform-plan` (read-only plus state read) and `github-terraform-apply` (write, with a permission boundary).

## Repository and Stack Layout

The layout that scales is **one stack per account per environment**, where a stack is a root module with its own state file.

```text
infrastructure/
├── bootstrap/                  # run once per account, with that account's admin
│   ├── main.tf                 # deploy role, OIDC provider, boundary policy
│   └── accounts/
│       ├── prod.tfvars
│       └── staging.tfvars
├── modules/                    # reusable, no provider blocks
│   ├── network/
│   └── service/
└── stacks/
    ├── network/
    │   ├── main.tf
    │   ├── backend-prod.hcl    # bucket + key for prod state
    │   └── prod.tfvars
    └── payments/
        ├── main.tf
        ├── backend-prod.hcl
        └── prod.tfvars
```

```bash
cd stacks/network
terraform init -backend-config=backend-prod.hcl
terraform apply -var-file=prod.tfvars
```

| Decision | Recommendation |
|----------|----------------|
| Workspaces for environments | Avoid across accounts. One state file holding prod and dev defeats the isolation you bought |
| Directory per environment | Verbose but obvious, and diffs between environments are reviewable |
| Partial backend config (`-backend-config`) | The cleanest way to keep one `main.tf` with per-environment state keys |
| Splitting stacks | Along change-rate and ownership lines: network, data, apps |
| A stack that spans accounts | Fine for genuinely cross-account resources (a VPC peering, a central log bucket). Keep it small and name it clearly |

## Identity Data Sources

Three data sources answer "where am I" and cost nothing.

```hcl
data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

output "who_am_i" {
  value = {
    account_id = data.aws_caller_identity.current.account_id
    arn        = data.aws_caller_identity.current.arn
    user_id    = data.aws_caller_identity.current.user_id
    partition  = data.aws_partition.current.partition
    region     = data.aws_region.current.region
  }
}
```

`data.aws_caller_identity.current.arn` is the assumed-role session ARN, which is how you confirm *which* role a run used, not just which account.

With an alias, the same data source answers for the other account:

```hcl
data "aws_caller_identity" "prod" {
  provider = aws.prod
}
```

And if the caller has Organizations read permission:

```hcl
data "aws_organizations_organization" "current" {}

locals {
  # Map of account name => id, handy for building ARNs
  accounts_by_name = {
    for account in data.aws_organizations_organization.current.accounts :
    account.name => account.id
  }
}
```

`aws_organizations_organization` exposes `id`, `arn`, `master_account_id`, `master_account_email`, `feature_set`, `accounts`, `non_master_accounts` and `roots`. It only works from the management account or a delegated administrator, so do not make ordinary workload stacks depend on it.

## The Account Guard Rail

If you take one thing from this lesson, take this one.

The failure mode that actually hurts is not a missing permission. It is a run that succeeds **in the wrong account**: someone had `AWS_PROFILE=prod` exported, ran the staging stack, and Terraform happily created staging-shaped infrastructure in production — or worse, saw production resources it did not recognise and planned to destroy them.

Nothing in AWS stops this. Your credentials are valid. The guard rail has to live in the configuration.

```hcl
variable "expected_account_id" {
  description = "The only AWS account this stack may run against."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.expected_account_id))
    error_message = "expected_account_id must be exactly 12 digits."
  }
}

data "aws_caller_identity" "current" {}

# terraform_data needs no provider, so this works in offline tests too.
resource "terraform_data" "account_guard" {
  input = data.aws_caller_identity.current.account_id

  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.expected_account_id
      error_message = "Wrong AWS account. Credentials resolve to ${data.aws_caller_identity.current.account_id} but expected_account_id is ${var.expected_account_id}. Switch your AWS profile; do not change this variable."
    }
  }
}
```

Set `expected_account_id` in the environment's `.tfvars` file, where it is reviewed like any other code:

```hcl
# stacks/payments/prod.tfvars
expected_account_id = "444455556666"
environment         = "prod"
```

Run it with the wrong profile and you get this, **before Terraform plans a single resource**:

```text
Error: Resource precondition failed

  on main.tf line 17, in resource "terraform_data" "account_guard":
  17:       condition     = data.aws_caller_identity.current.account_id == var.expected_account_id

Wrong AWS account. Credentials resolve to 111122223333 but expected_account_id
is 444455556666. Switch your AWS profile; do not change this variable.
```

A failed precondition aborts the whole plan. No resource is evaluated, no refresh writes to state, nothing is created.

### Why a precondition and not a check

| Mechanism | Behaviour | Right job |
|-----------|-----------|-----------|
| `validation` on a variable | Fails before anything is read | Shape of the input: 12 digits |
| `precondition` | Fails the plan | Stop conditions: wrong account, wrong region |
| `check` | Warns, run continues | Observations: drift, a certificate expiring, a post-apply sanity check |

Use `precondition` for the account. A `check` here would print a warning and then cheerfully destroy production.

### Guarding the assumed account too

When you also assume into a target account, verify where you landed:

```hcl
data "aws_caller_identity" "target" {
  provider = aws.prod
}

check "assumed_role_lands_in_target_account" {
  assert {
    condition     = data.aws_caller_identity.target.account_id == var.prod_account_id
    error_message = "Assuming the deploy role landed in ${data.aws_caller_identity.target.account_id}, not ${var.prod_account_id}."
  }
}
```

A `check` is right here: by the time the session exists, the role ARN already encoded the account, so a mismatch means something structural is wrong and is worth a loud warning rather than a hard stop.

### Region deserves the same treatment

```hcl
precondition {
  condition     = contains(var.allowed_regions, data.aws_region.current.region)
  error_message = "Region ${data.aws_region.current.region} is not in allowed_regions."
}
```

### Belt and braces outside Terraform

Add the same check to the pipeline so it fails in ten seconds instead of after `init`:

```bash
ACTUAL="$(aws sts get-caller-identity --query Account --output text)"
EXPECTED="$(grep -oP 'expected_account_id\s*=\s*"\K[0-9]+' prod.tfvars)"

if [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "Refusing to run: credentials are for ${ACTUAL}, stack expects ${EXPECTED}" >&2
  exit 1
fi
```

The Terraform precondition is the one that cannot be skipped. The shell check is the one that gives a fast, readable failure. Have both.

## Hands-On: Multi-Account Guard Rails

Work through the [m07-multi-account lab](../../labs/m07-multi-account/README.md). It costs **$0**: it creates IAM roles and policies only, with no compute, no NAT gateway and no database.

The lab is built so it runs in a **single AWS account**, which is what most learners have, while using exactly the code a two-account setup uses. You will:

1. Create a deploy role whose trust policy requires an `ExternalId`, with an optional `aws:PrincipalOrgID` condition.
2. Build its permissions by composing two `aws_iam_policy_document` data sources with `source_policy_documents`, and watch a matching `Sid` override rather than duplicate.
3. Attach a permission boundary and see it refuse an action that an attached `AdministratorAccess` allows.
4. Consume the role from `provider "aws" { alias = "target" assume_role { ... } }`.
5. Put a `precondition` on the resolved account ID, point it at the wrong account, and confirm the plan aborts with nothing created.
6. Run `terraform test` with `mock_provider`, offline, with no AWS credentials at all.

The README's "One account vs two" table lists line by line what changes for a real two-account setup.

## Best Practices

- **One AWS account per environment per workload**, with shared accounts for state, logging and security tooling.
- **Never store the target account's long-lived keys.** Start from one identity and assume roles onwards.
- **Put an account precondition in every root module** and set `expected_account_id` in the environment's tfvars.
- **Keep provider configurations free of resource references.** Build role ARNs from variables; bootstrap roles in a separate stack.
- **One state bucket in a shared account**, one key per stack per environment, `use_lockfile = true`, customer-managed KMS key.
- **Scope bucket and key policies with `aws:PrincipalOrgID`** instead of lists of account IDs.
- **One OIDC role per account per environment**, with `:sub` pinned to a repository and a ref or GitHub environment.
- **Separate plan and apply roles**, read-only for plan.
- **No `provider` blocks in modules.** Declare `configuration_aliases` and pass a `providers` map at the call site.
- **Remember the one-hour cap on chained role sessions** when sizing long applies.
- **Never use workspaces to separate accounts.** Use separate root modules and separate state.

## Summary

- An AWS account is the strongest isolation boundary AWS has: blast radius, quotas, billing and security scope all follow it
- Tags separate things *inside* an account; accounts separate things *between* environments
- Organizations gives you OUs and SCPs; SCPs set a ceiling and never grant, and they are a common hidden cause of `AccessDenied`
- Cross-account Terraform works by role chaining: a trust policy in the target account plus an `sts:AssumeRole` permission in the source
- `ExternalId` defends against the confused deputy; `aws:PrincipalOrgID` keeps access inside your organization; chained sessions are capped at one hour
- `provider "aws" { alias = ... assume_role { ... } }` is one configuration per account, and it may never reference a resource attribute
- Modules declare `configuration_aliases` and callers pass a `providers` map; `for_each` cannot vary providers, so use one stack per account
- State lives in a shared-services account with a cross-account bucket policy, KMS key access, and `use_lockfile = true`
- CI uses per-account OIDC roles with `:sub` pinned to repository and ref, and separate plan and apply roles
- `aws_caller_identity`, `aws_partition`, `aws_region` and `aws_organizations_organization` answer "where am I"
- **A `precondition` comparing the resolved account ID against `expected_account_id` is the single highest-value safety control in a multi-account setup**

## Next Steps

Guard rails are only as good as the policies behind them. Continue to [Lesson 2: IAM Deep Dive](../02-iam-deep-dive/README.md).
