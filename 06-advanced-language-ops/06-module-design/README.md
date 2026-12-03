# Lesson 6: Module Design for Reuse

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [From Working Module to Reusable Module](#from-working-module-to-reusable-module)
- [Designing the Input Interface](#designing-the-input-interface)
- [Outputs Are a Contract](#outputs-are-a-contract)
- [Providers in Reusable Modules](#providers-in-reusable-modules)
- [Versioning Modules](#versioning-modules)
- [Distributing Modules](#distributing-modules)
- [Module Repository Layout](#module-repository-layout)
- [Documenting with terraform-docs](#documenting-with-terraform-docs)
- [Composition Over Deep Nesting](#composition-over-deep-nesting)
- [Handling Breaking Changes with moved Blocks](#handling-breaking-changes-with-moved-blocks)
- [Hands-On: Build and Version a Module](#hands-on-build-and-version-a-module)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## From Working Module to Reusable Module

In [Modules](../../03-intermediate/01-modules/README.md) you learned how to create a module and call it. A module that works for *you* is not automatically a module that works for *ten teams*. A reusable module is a product:

| Concern | Personal module | Reusable module |
|---------|-----------------|-----------------|
| **Inputs** | Whatever you needed today | Small, typed, validated, with secure defaults |
| **Outputs** | Whatever you referenced | A stable, documented contract |
| **Providers** | Often configured inside | Never configured inside; passed in by the caller |
| **Versioning** | Local path | Semantic version tags |
| **Changes** | Edit and apply | Released, tested, with an upgrade path |
| **Docs** | Maybe a comment | README, examples, and tests |

The rest of this lesson covers each row.

## Designing the Input Interface

### Keep required inputs few

Every required variable is a question the caller must answer. Ask only what you cannot decide for them. A good bucket module needs one required input: the name.

```hcl
module "logs" {
  source = "./modules/bucket"
  name   = "my-team-logs-dev"
}
```

### Make defaults secure

Defaults are what most callers get, because most callers never override them. Choose the safe option and make callers opt *out* explicitly:

| Setting | Insecure default | Secure default |
|---------|------------------|----------------|
| Bucket public access | Allowed | Blocked (and not configurable) |
| Versioning | Off | On |
| `force_destroy` | `true` | `false` |
| Encryption | None | SSE-S3 (`AES256`), KMS when a key is passed |
| Security group ingress | `0.0.0.0/0` | Empty list |

### Typed objects with optional() attributes

Instead of ten scalar variables, group related settings into one typed object. Since Terraform 1.3, `optional(type, default)` lets callers set only the attributes they care about:

```hcl
variable "settings" {
  description = "Optional bucket settings. Every attribute has a secure default."
  type = object({
    versioning      = optional(bool, true)
    force_destroy   = optional(bool, false)
    expiration_days = optional(number)
  })
  default = {}
}
```

Callers then write:

```hcl
module "logs" {
  source = "./modules/bucket"
  name   = "my-team-logs-dev"

  settings = {
    expiration_days = 30 # versioning and force_destroy keep their defaults
  }
}
```

| Style | Pros | Cons |
|-------|------|------|
| Many scalar variables | Simple, each documented separately | Long call sites, related values drift apart |
| One object with `optional()` | Grouped, self-documenting, easy to extend | Error messages point at the whole object |
| `map(any)` / `any` | Flexible | No type checking, no defaults, hard to document - avoid |

`optional(number)` without a default yields `null`, which is a useful "feature off" signal. Add `nullable = false` to a variable when `null` should never be accepted.

### Validate at the boundary

Catch mistakes at `plan` time with a clear message rather than at `apply` time with an AWS error:

```hcl
variable "name" {
  description = "Globally unique bucket name."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.name))
    error_message = "Bucket name must be 3-63 characters of lowercase letters, numbers, dots and hyphens."
  }
}
```

Since Terraform 1.9, a validation condition can also refer to other variables, which helps with rules such as "`kms_key_arn` is required when `encryption = "kms"`".

## Outputs Are a Contract

Callers build on your outputs. Renaming or removing one breaks every caller that uses it.

- **Output identifiers callers need** - `id`, `arn`, endpoints, security group IDs
- **Give every output a `description`** - it becomes your documentation
- **Prefer specific outputs over whole resources** - `output "bucket" { value = aws_s3_bucket.this }` ties callers to the provider's schema, so a provider upgrade can break them
- **Add outputs freely, remove them carefully** - adding is a minor release, removing or renaming is a major release
- **Never output secrets** - see [Ephemeral Values & Write-only Arguments](../05-ephemeral-values/README.md)

## Providers in Reusable Modules

### No provider blocks in reusable modules

A module with its own `provider "aws"` block hard-codes a region and credentials, cannot be used with `count` or `for_each`, and cannot be removed cleanly from a configuration. Declare *requirements* only and let the root module configure providers.

### Passing aliased providers with configuration_aliases

When a module needs more than one configuration of the same provider (for example, a primary and a replica region), declare the aliases it expects:

```hcl
# modules/replicated-bucket/main.tf
terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = ">= 6.0"
      configuration_aliases = [aws.replica]
    }
  }
}

variable "name" {
  type = string
}

# Uses the default (unaliased) aws provider passed by the caller
resource "aws_s3_bucket" "primary" {
  bucket = var.name
}

# Uses the aliased provider passed by the caller
resource "aws_s3_bucket" "replica" {
  provider = aws.replica
  bucket   = "${var.name}-replica"
}
```

The root module owns the provider configurations and maps them with `providers`:

```hcl
provider "aws" {
  region = "us-east-1"
}

provider "aws" {
  alias  = "west"
  region = "us-west-2"
}

module "assets" {
  source = "./modules/replicated-bucket"
  name   = "my-team-assets"

  providers = {
    aws         = aws
    aws.replica = aws.west
  }
}
```

For single-region resources, AWS provider 6.x also offers a per-resource `region` argument, which can remove the need for a second provider configuration.

### Minimum versions in modules, pins in roots

| Where | Constraint style | Example | Why |
|-------|------------------|---------|-----|
| Reusable module | Minimum only | `version = ">= 6.0"` | Lets callers choose any compatible newer version |
| Root module | Pessimistic pin | `version = "~> 6.0"` | Controls exactly which major version is used |
| Root module | Lock file | `.terraform.lock.hcl` committed | Reproducible builds |

If modules pin tightly (for example `= 6.12.0`), two modules with different pins cannot be used together. Commit lock files for root modules only, as described in [Supported Versions](../../resources/versions.md).

## Versioning Modules

Use [semantic versioning](https://semver.org/) (`MAJOR.MINOR.PATCH`) and tag every release in Git:

| Change | Bump | Example |
|--------|------|---------|
| Bug fix, no interface change | PATCH | `v1.2.0` → `v1.2.1` |
| New optional input or new output | MINOR | `v1.2.1` → `v1.3.0` |
| Removed or renamed input or output, new required input | MAJOR | `v1.3.0` → `v2.0.0` |
| Changed default that alters existing infrastructure | MAJOR | Versioning default from `true` to `false` |
| Change that forces resource replacement | MAJOR | Renaming a bucket |
| Raised minimum provider **major** version | MAJOR | `>= 5.0` → `>= 6.0` |

```bash
git tag -a v1.2.0 -m "feat: add optional KMS encryption"
git push origin v1.2.0
```

Callers pin a tag with `?ref=`:

```hcl
module "logs" {
  source = "git::https://github.com/my-org/terraform-aws-bucket.git?ref=v1.2.0"
  name   = "my-team-logs-dev"
}
```

Never point production at a branch (`?ref=main`). A branch moves; a tag should not.

## Distributing Modules

| Option | Source example | Version selection | Good for |
|--------|----------------|-------------------|----------|
| **Local path** | `./modules/bucket` | None (same commit) | Modules used by one root module |
| **Git** | `git::https://github.com/my-org/terraform-aws-bucket.git?ref=v1.2.0` | `?ref=` tag | Small teams, no extra service |
| **HCP Terraform private registry** | `app.terraform.io/my-org/bucket/aws` | `version = "~> 1.2"` | Organisations on HCP Terraform; discovery and docs UI |
| **S3 bucket** | `s3::https://s3-us-east-1.amazonaws.com/my-modules/bucket/v1.2.0.zip` | Version in the object key | AWS-only shops without Git access from CI |
| **Public registry** | `terraform-aws-modules/vpc/aws` | `version = "~> 6.0"` | Community modules |

Only registry sources support the `version` argument with constraints such as `~> 1.2`. Git and S3 sources pin an exact tag or object.

Registry publishing expects repositories named `terraform-<PROVIDER>-<NAME>`, for example `terraform-aws-bucket`. Use that naming even for Git-only modules so you can move to a registry later.

## Module Repository Layout

```text
terraform-aws-bucket/
├── README.md              # Usage, inputs, outputs (generated section)
├── CHANGELOG.md           # What changed in each version
├── versions.tf            # required_version and required_providers (minimums)
├── variables.tf
├── main.tf
├── outputs.tf
├── examples/
│   ├── basic/             # Smallest working call
│   │   └── main.tf
│   └── complete/          # Every optional feature
│       └── main.tf
└── tests/
    └── defaults.tftest.hcl
```

- **examples/** - runnable root modules that call the module with `source = "../.."`. They double as documentation and as targets for `terraform validate` in CI.
- **tests/** - `terraform test` files. With `mock_provider "aws" {}` they run without credentials or cost, as you saw in the [m05-terraform-test lab](../../labs/m05-terraform-test/README.md).

## Documenting with terraform-docs

[terraform-docs](https://terraform-docs.io/) generates the inputs and outputs tables from your variable and output descriptions, so documentation cannot drift from code.

Add markers to `README.md` where the generated section should go:

```markdown
# terraform-aws-bucket

Secure S3 bucket with versioning, public access block and optional expiry.

<!-- BEGIN_TF_DOCS -->
<!-- END_TF_DOCS -->
```

Add a `.terraform-docs.yml` at the module root:

```yaml
formatter: "markdown table"

output:
  file: README.md
  mode: inject

sort:
  enabled: true
  by: required
```

Then generate:

```bash
terraform-docs .
```

Run it in a pre-commit hook (the `terraform_docs` hook from `pre-commit-terraform`) or in CI with a check that fails when the README is out of date.

## Composition Over Deep Nesting

Prefer **composition**: the root module calls several focused modules side by side and wires outputs to inputs.

```text
Composition (preferred)            Deep nesting (avoid)

root                               root
├── module.network                 └── module.platform
├── module.database                    └── module.app_stack
│     vpc_id = module.network...           └── module.service
└── module.app                                 └── module.bucket
      subnet_ids = module.network...
```

| | Composition | Deep nesting |
|--|-------------|--------------|
| **Read the plan** | Addresses like `module.app.aws_lb.this` | Addresses like `module.platform.module.app_stack.module.service...` |
| **Change one part** | Edit one call | Thread new variables through every layer |
| **Reuse** | Each module stands alone | Inner modules only usable via outer ones |

Keep nesting to **two levels at most** (root → module → optional small helper module).

### The thin wrapper anti-pattern

A "thin wrapper" wraps one resource and exposes each of its arguments as a variable:

```hcl
# Anti-pattern: adds a layer without adding a decision
resource "aws_s3_bucket" "this" {
  bucket        = var.bucket
  force_destroy = var.force_destroy
  tags          = var.tags
}
```

It adds indirection, a version to maintain and an upgrade path, yet decides nothing. A module earns its place when it **encodes decisions**: secure defaults, related resources that belong together (bucket + public access block + versioning + encryption), naming and tagging standards. If a module would only rename arguments, use the resource directly.

## Handling Breaking Changes with moved Blocks

Refactoring inside a module changes resource addresses. Without help, every caller would see a destroy-and-create on upgrade. A `moved` block inside the module records the rename, and Terraform applies it in every caller's state when they upgrade:

```hcl
# Inside the module, v1.4.0: renamed aws_s3_bucket.this to aws_s3_bucket.primary
moved {
  from = aws_s3_bucket.this
  to   = aws_s3_bucket.primary
}
```

With a `moved` block, an internal rename becomes a **non-breaking** (minor) release. Guidelines:

- Keep `moved` blocks for at least one major version, because callers may skip releases
- Use `removed` blocks (Terraform 1.7+) when a resource leaves the module but must not be destroyed
- Document every move in `CHANGELOG.md`
- Test the upgrade by running `terraform plan` in an example pinned to the old version, then switching to the new one: the plan should show moves, not replacements

When a change is genuinely breaking (removed input, new required input), bump the major version and write an upgrade guide.

## Hands-On: Build and Version a Module

You will build a bucket module with `optional()` attributes, test it with a mocked provider, tag two releases in a local Git repository, and consume a tagged version. Everything runs offline after provider download: there are **no AWS resources and no cost**. You do not need AWS credentials.

### Step 1: Create the module repository

```bash
mkdir -p ~/terraform-module-design/terraform-aws-bucket/{tests,examples/basic}
cd ~/terraform-module-design/terraform-aws-bucket
```

### Step 2: Create versions.tf

```hcl
terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
  }
}
```

Note the minimum-only constraints and the absence of a `provider` block.

### Step 3: Create variables.tf

```hcl
variable "name" {
  description = "Globally unique bucket name."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.name))
    error_message = "Bucket name must be 3-63 characters of lowercase letters, numbers, dots and hyphens."
  }
}

variable "settings" {
  description = "Optional bucket settings. Every attribute has a secure default."
  type = object({
    versioning      = optional(bool, true)
    force_destroy   = optional(bool, false)
    expiration_days = optional(number)
  })
  default = {}

  validation {
    condition     = var.settings.expiration_days == null || try(var.settings.expiration_days >= 1, false)
    error_message = "settings.expiration_days must be null or at least 1."
  }
}

variable "tags" {
  description = "Tags added to every resource."
  type        = map(string)
  default     = {}
}
```

### Step 4: Create main.tf

```hcl
resource "aws_s3_bucket" "this" {
  bucket        = var.name
  force_destroy = var.settings.force_destroy
  tags          = var.tags
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = var.settings.versioning ? "Enabled" : "Suspended"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  count  = var.settings.expiration_days == null ? 0 : 1
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "expire-objects"
    status = "Enabled"

    filter {}

    expiration {
      days = var.settings.expiration_days
    }
  }
}
```

Public access blocking is not a variable at all. That is a deliberate design decision.

### Step 5: Create outputs.tf

```hcl
output "id" {
  description = "Name of the bucket."
  value       = aws_s3_bucket.this.id
}

output "arn" {
  description = "ARN of the bucket."
  value       = aws_s3_bucket.this.arn
}

output "versioning_enabled" {
  description = "Whether versioning is enabled."
  value       = var.settings.versioning
}
```

### Step 6: Create tests/defaults.tftest.hcl

```hcl
mock_provider "aws" {}

variables {
  name = "tf-course-module-demo"
}

run "secure_defaults" {
  command = plan

  assert {
    condition     = aws_s3_bucket_versioning.this.versioning_configuration[0].status == "Enabled"
    error_message = "Versioning should be enabled by default."
  }

  assert {
    condition     = aws_s3_bucket.this.force_destroy == false
    error_message = "force_destroy should default to false."
  }

  assert {
    condition     = length(aws_s3_bucket_lifecycle_configuration.this) == 0
    error_message = "No lifecycle rule should be created unless expiration_days is set."
  }
}

run "optional_overrides" {
  command = plan

  variables {
    settings = {
      expiration_days = 30
    }
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.this[0].rule[0].expiration[0].days == 30
    error_message = "expiration_days should create a lifecycle rule."
  }

  assert {
    condition     = output.versioning_enabled == true
    error_message = "Unset optional attributes should keep their defaults."
  }
}

run "rejects_bad_name" {
  command = plan

  variables {
    name = "Invalid_Bucket_Name"
  }

  expect_failures = [var.name]
}
```

The `optional_overrides` run sets only `expiration_days`. The assertion on `versioning_enabled` proves the other attributes kept their defaults.

### Step 7: Create examples/basic/main.tf

```hcl
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

module "logs" {
  source = "../.."

  name = "my-team-logs-example"

  settings = {
    expiration_days = 90
  }

  tags = {
    Environment = "dev"
  }
}

output "bucket_arn" {
  value = module.logs.arn
}
```

The example is a root module, so it pins `~> 6.0` and configures the provider.

### Step 8: Format, validate and test

```bash
terraform fmt -recursive
terraform init -backend=false
terraform validate
terraform test
```

Expected output:

```text
tests/defaults.tftest.hcl... in progress
  run "secure_defaults"... pass
  run "optional_overrides"... pass
  run "rejects_bad_name"... pass
tests/defaults.tftest.hcl... tearing down
tests/defaults.tftest.hcl... pass

Success! 3 passed, 0 failed.
```

Validate the example too:

```bash
cd examples/basic
terraform init -backend=false
terraform validate
cd ../..
```

### Step 9: Release v1.0.0

```bash
cat > .gitignore <<'EOF'
.terraform/
.terraform.lock.hcl
*.tfstate
*.tfstate.*
EOF

git init -b main
git add .
git commit -m "feat: initial bucket module"
git tag v1.0.0
git tag
```

The lock file is ignored because this is a reusable module, not a root module.

### Step 10: Consume the tagged version

Create a separate root module that calls the module by Git tag. The unquoted heredoc lets the shell expand `$HOME` into an absolute path:

```bash
mkdir -p ~/terraform-module-design/live
cd ~/terraform-module-design/live

cat > main.tf <<EOF
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

module "logs" {
  source = "git::file://$HOME/terraform-module-design/terraform-aws-bucket?ref=v1.0.0"

  name = "my-team-logs-dev"
}
EOF

terraform init -backend=false
terraform validate
```

`terraform init` prints `Downloading git::file://...?ref=v1.0.0 for logs...` and copies that tagged commit into `.terraform/modules/logs`. In real projects the source would be a `git::https://` or `git::ssh://` URL.

### Step 11: Release v1.1.0 with a new optional attribute

Back in the module, add optional KMS encryption. This is a **minor** release: existing callers are unaffected.

```bash
cd ~/terraform-module-design/terraform-aws-bucket
```

In `variables.tf`, add one attribute to the `settings` object type:

```hcl
    kms_key_arn     = optional(string)
```

Append to `main.tf`:

```hcl
resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = var.settings.kms_key_arn == null ? "AES256" : "aws:kms"
      kms_master_key_id = var.settings.kms_key_arn
    }
  }
}
```

Append a test to `tests/defaults.tftest.hcl`. The `rule` block is a set, so `one()` extracts its single element:

```hcl
run "kms_encryption" {
  command = plan

  variables {
    settings = {
      kms_key_arn = "arn:aws:kms:us-east-1:111122223333:key/example"
    }
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.this.rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    error_message = "Setting kms_key_arn should switch encryption to aws:kms."
  }
}
```

Test and release:

```bash
terraform fmt -recursive
terraform test          # 4 passed, 0 failed
git add .
git commit -m "feat: optional KMS encryption"
git tag v1.1.0
```

### Step 12: Upgrade the consumer

```bash
cd ~/terraform-module-design/live
sed -i 's/ref=v1.0.0/ref=v1.1.0/' main.tf   # macOS: sed -i '' 's/.../.../' main.tf
terraform validate
```

`validate` fails with `Module source has changed`, because the downloaded copy no longer matches the source string. Run `terraform init -backend=false` to download v1.1.0, then `terraform validate` succeeds. In a real pipeline, this is the pull request where the upgrade gets reviewed.

### Step 13: Clean up

```bash
cd ~
rm -rf ~/terraform-module-design
```

## Best Practices

- **Ask for little, default safely** - few required inputs, secure defaults, opt-out rather than opt-in for security
- **Use typed objects with `optional()`** - avoid `any` and `map(any)` in module interfaces
- **Validate inputs** - fail at plan time with a message the caller can act on
- **Treat outputs as an API** - describe them, add freely, remove only in a major release
- **No provider blocks in reusable modules** - use `configuration_aliases` for multiple configurations
- **Minimum versions in modules, pins in roots** - commit lock files only for root modules
- **Tag every release with semantic versions** - and never consume a branch in production
- **Ship examples and tests** - `examples/` for humans and CI, `tests/` with `mock_provider` for fast feedback
- **Generate docs** - terraform-docs keeps inputs and outputs tables honest
- **Compose, do not nest** - two levels at most, and no thin wrappers
- **Use `moved` blocks for internal refactors** - and keep them long enough for every caller to upgrade

## Summary

- A reusable module is a product with an interface, a contract, versions and documentation
- `optional(type, default)` attributes keep call sites short while staying type-safe
- Outputs are a contract; removing or renaming them is a breaking change
- Reusable modules declare provider requirements but never configure providers; aliases are passed with `providers` and `configuration_aliases`
- Semantic version tags (`?ref=v1.2.0`) or registry versions let callers upgrade deliberately
- Git, HCP Terraform private registry and S3 are all valid distribution options
- `examples/`, `tests/` and terraform-docs make a module trustworthy
- `moved` blocks turn internal refactors into non-breaking releases

## Next Steps

Learn how to keep large configurations fast and manageable in [Performance & Large Codebases](../07-performance-and-scale/README.md).
