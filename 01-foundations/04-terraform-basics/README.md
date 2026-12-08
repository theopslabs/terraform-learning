# Lesson 4: Terraform Basics

**Duration:** 120 minutes | **Level:** Beginner

## Table of Contents

- [Introduction to HCL](#introduction-to-hcl)
- [HCL Syntax Essentials](#hcl-syntax-essentials)
- [Values and References](#values-and-references)
- [Terraform Configuration Files](#terraform-configuration-files)
- [Providers](#providers)
- [Provider Version Constraints](#provider-version-constraints)
- [Resources](#resources)
- [Resource Arguments and Attributes](#resource-arguments-and-attributes)
- [Data Sources](#data-sources)
- [Comments in Terraform](#comments-in-terraform)
- [Your First Terraform Configuration](#your-first-terraform-configuration)
- [Understanding the Code](#understanding-the-code)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Introduction to HCL

**HashiCorp Configuration Language (HCL)** is a domain-specific language designed to be both human-readable and machine-friendly. It's used by Terraform to describe infrastructure.

HCL characteristics:

- **Simple syntax** - Looks like JSON but more readable
- **Declarative** - Focus on what you want, not how
- **Extensible** - Supports variables, functions, loops, conditionals
- **Type-safe** - Has string, number, bool, list, map types

## HCL Syntax Essentials

Every Terraform configuration is built from three things: **blocks**, **arguments**, and **expressions**.

```hcl
<BLOCK TYPE> "<LABEL>" "<LABEL>" {
  <ARGUMENT> = <EXPRESSION>
}
```

```hcl
resource "aws_s3_bucket" "logs" {
  bucket = "acme-logs-2026"

  tags = {
    Environment = "dev"
    Team        = "platform"
  }
}
```

- **Block type** - `resource` tells Terraform what kind of block this is.
- **Labels** - `"aws_s3_bucket"` is the resource type and `"logs"` is the local name.
- **Arguments** - `bucket = "..."` sets a configuration value.
- **Expressions** - the value on the right of `=` can be a literal, a reference, a function call, or an operator expression.
- **Nested blocks** - some blocks contain other blocks, such as the `filter` blocks inside an `aws_ami` data source.

HCL ignores extra spaces and indentation, but it is not free-form: newlines separate arguments inside a block, braces must balance, argument names must be valid identifiers, and strings use double quotes. Run `terraform fmt` after editing to apply the canonical layout.

Terraform also accepts JSON syntax in files ending in `.tf.json`, which is useful for generated configuration. Hand-written Terraform is almost always HCL because it is easier to read and review.

## Values and References

The basic HCL value types you will use in this module are:

| Type | Example | Used for |
|------|---------|----------|
| String | `"us-east-1"` | Names, regions, CIDR blocks |
| Number | `3` | Counts, ports, sizes |
| Boolean | `true` | Feature toggles |
| List | `["us-east-1a", "us-east-1b"]` | Ordered values |
| Map or object | `{ Team = "platform" }` | Tags and grouped settings |
| Null | `null` | "Not set"; lets a default apply |

A **reference** reads a value from somewhere else. References are what connect blocks into a dependency graph:

```hcl
data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]
}

resource "aws_instance" "web" {
  ami           = data.aws_ami.amazon_linux.id
  instance_type = "t3.micro"
}
```

`data.aws_ami.amazon_linux.id` creates an implicit dependency: Terraform reads the AMI before it creates the instance. You do not need to wrap a whole reference in `${}`; `ami = data.aws_ami.amazon_linux.id` is correct.

Use **string templates** when you need to embed a value inside a larger string:

```hcl
tags = {
  Name = "web-${data.aws_ami.amazon_linux.id}"
}
```

For multi-line strings, such as user data scripts, use a heredoc. The `<<-` form strips leading indentation:

```hcl
user_data = <<-EOT
  #!/bin/bash
  echo "hello from Terraform"
EOT
```

Variables, functions, conditionals, and loops are expressions too. They are covered in [Module 2: Variables and Outputs](../../02-core-concepts/02-variables-and-outputs/README.md) and [Module 3: Functions and Expressions](../../03-intermediate/03-functions-and-expressions/README.md).

## Terraform Configuration Files

Terraform reads all files ending in `.tf` or `.tf.json` in the current directory. Common file names:

| File | Purpose | Notes |
|------|---------|-------|
| `main.tf` | Primary configuration | Most resources go here |
| `variables.tf` | Input variables | Good practice for organization |
| `outputs.tf` | Output values | Good practice for organization |
| `terraform.tf` | Terraform settings, provider versions | Recommended for version pinning |
| `versions.tf` | Provider and Terraform version constraints | Alternative naming |
| `providers.tf` | Provider configurations | Good practice for organization |

You can split files however you want - Terraform merges them all.

The loading rules in detail:

- Terraform reads every file ending in `.tf` and `.tf.json` in the working directory.
- It does **not** read subdirectories as part of the root module; a subdirectory becomes a module only when you call it with a `module` block.
- Files whose names begin with `.` or `#` are ignored.
- File names do not control execution order. Terraform builds a dependency graph from the references between blocks, so `main.tf` and `network.tf` behave the same.
- Override files (`override.tf`, `override.tf.json`, and names ending in `_override.tf`) are merged last and are intended for temporary local changes. Do not use them for normal configuration.
- `.tfvars` files do not contain resources. They supply values for input variables, which you will learn in Module 2.

## Providers

A **provider** is a plugin that allows Terraform to interact with cloud platforms, SaaS providers, and other APIs. Each provider adds a set of resource and data source types.

### Provider Configuration Syntax

```hcl
terraform {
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
```

**Breaking it down:**

- `terraform {}` block - Configures Terraform itself and required providers
- `required_providers` - Declares which providers and versions to use
- `source` - The provider's address, normally `registry.terraform.io/hashicorp/aws`; the registry hostname is optional
- `version` - A version constraint, not necessarily one exact version
- `provider "aws" {}` - Configures an instance of the AWS provider, such as its region

The `required_providers` block declares the dependency. The `provider` block configures it. They are different jobs, which is why a reusable module usually has the first and the root module has the second.

## Provider Version Constraints

Version constraints use the pessimistic operator and the usual comparison operators:

| Constraint | Meaning | Example result |
|------------|---------|----------------|
| `= 6.12.0` | Exactly this version | Only 6.12.0 |
| `>= 6.0` | This version or newer | 6.12.0, 7.0.0, and so on |
| `~> 6.0` | Allow the right-most component to increase | 6.12.0, but not 7.0.0 |
| `~> 6.12.0` | Allow the last component to increase | 6.12.9, but not 6.13.0 |
| `>= 6.0, < 7.0` | A range | Any 6.x release |
| `!= 6.4.0` | Exclude one version | Any allowed version except 6.4.0 |

For most projects, pin to a major version and commit the lock file:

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
```

`required_version` constrains the Terraform CLI itself. The provider constraint chooses which provider versions are *allowed*; `terraform init` then records the exact version and checksums in `.terraform.lock.hcl`. Commit that lock file so every teammate and CI run installs the same provider build. Run `terraform init -upgrade` when you deliberately want a newer allowed version. See [Supported Versions](../../resources/versions.md).

## Resources

A **resource** is the most important building block in Terraform. It describes one or more infrastructure objects, such as a virtual network, compute instance, or DNS record.

### Resource Syntax

```hcl
resource "<PROVIDER>_<TYPE>" "<NAME>" {
  <ARGUMENT> = <VALUE>
  ...
}
```

- **PROVIDER** - The provider name (e.g., `aws`)
- **TYPE** - The resource type (e.g., `s3_bucket`, `instance`, `vpc`)
- **NAME** - A local name for this resource in your Terraform code (must be unique per module)
- **ARGUMENTS** - Configuration parameters for the resource

### Example

```hcl
resource "aws_s3_bucket" "my_bucket" {
  bucket = "my-unique-bucket-name-12345"
}
```

You can reference this resource elsewhere as `aws_s3_bucket.my_bucket`.

### Resource Addresses

The address `aws_s3_bucket.my_bucket` has three parts:

- `aws_s3_bucket` is the provider resource type.
- `my_bucket` is the local name you chose. It only has to be unique in this module.
- Terraform stores this address in state and uses it in plans, so renaming the local name without a `moved` block makes Terraform plan a replacement.

The cloud name is set by an argument such as `bucket = "my-unique-bucket-name-12345"`. The local name and the cloud name are independent.

## Resource Arguments and Attributes

**Arguments** are the values you set in the block. **Attributes** are values Terraform reads back after the object exists:

```hcl
resource "aws_s3_bucket" "my_bucket" {
  bucket = "my-unique-bucket-name-12345"
}

output "bucket_arn" {
  value = aws_s3_bucket.my_bucket.arn
}
```

Here `bucket` is an argument, and `arn` is an attribute. Attributes are read-only. Some are known immediately from configuration, while others are only known after apply, such as an ID or a generated endpoint. A plan shows those as `(known after apply)`. The `output` block only exposes a value for inspection after apply; outputs are covered in Module 2.

When one resource references another resource's attribute, Terraform creates an implicit dependency and orders the operations correctly. You rarely need to write an explicit `depends_on`; it is covered in [Module 2: Meta-Arguments](../../02-core-concepts/05-meta-arguments/README.md).

## Data Sources

A **data source** allows Terraform to read information defined outside of Terraform, or defined by another separate Terraform configuration.

### Data Source Syntax

```hcl
data "<PROVIDER>_<TYPE>" "<NAME>" {
  <ARGUMENT> = <VALUE>
  ...
}
```

### Example

```hcl
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-noble-24.04-amd64-server-*"]
  }
}
```

This finds the latest Ubuntu AMI without hardcoding the AMI ID.

### How Data Sources Behave

- Data sources are **read-only**. Terraform reads them; it never creates, updates, or deletes the underlying object.
- Terraform reads a data source during `plan` and `apply` and records the result in state so later references can use it.
- The result can change between runs. If a newer AMI matches `most_recent`, the next plan sees a different ID and may replace an instance that uses it.
- A data source must match at least one object. If the filter is wrong, the plan fails before any change is made.
- Data sources are useful for looking up account IDs, availability zones, existing VPCs, and published AMIs. Use a resource when Terraform should *manage* the object; use a data source when it should only *read* it.
- Data sources depend on provider configuration too, so the provider must be configured before Terraform can read them.

## Comments in Terraform

```hcl
# This is a single-line comment

// This is also a single-line comment (less common in Terraform)

/*
  This is a block comment.
  Use it for a longer explanation, not for commented-out code.
*/
```

Use `#` by default. Keep comments focused on *why* a choice was made, not on restating the code. Never put passwords, tokens, or account secrets in a comment; `.tf` files are committed to Git and read by everyone with repository access.

## Your First Terraform Configuration

Let's create a simple S3 bucket. **Note:** S3 bucket names must be globally unique across all AWS accounts!

### Step 1: Create a working directory

```bash
mkdir -p ~/terraform-learning/first-project
cd ~/terraform-learning/first-project
```

### Step 2: Create main.tf

Create a file called `main.tf` with the following content:

```hcl
terraform {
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

resource "aws_s3_bucket" "example" {
  bucket = "my-terraform-first-bucket-12345678" # Change this to be unique!
  
  tags = {
    Name        = "My First Bucket"
    Environment = "Learning"
  }
}
```

> **Important:** Change `my-terraform-first-bucket-12345678` to something unique (add random numbers/letters). S3 bucket names must be globally unique.

### Step 3: Initialize Terraform

```bash
terraform init
```

This downloads the AWS provider plugin. You'll see output showing the provider was installed.

### Step 4: Plan the deployment

```bash
terraform plan
```

This shows what Terraform will do without actually creating anything. Look for `+ create` indicating new resources.

### Step 5: Apply the configuration

```bash
terraform apply
```

Type `yes` when prompted. Terraform will create the S3 bucket.

### Step 6: Verify in AWS Console

Go to S3 in AWS Console and you should see your bucket!

### Step 7: Destroy (cleanup)

```bash
terraform destroy
```

Type `yes` when prompted. This removes the bucket to avoid costs.

> **⚠️ Cost Warning:** S3 buckets in Free Tier have limits, but creating/destroying is usually fine. Always destroy after learning!

## Understanding the Code

Let's break down what we just did:

1. **terraform block** - Declares the AWS provider from HashiCorp's registry, version 6.x, and the Terraform CLI version
2. **provider block** - Tells Terraform to use AWS in the `us-east-1` region
3. **resource block** - Creates an S3 bucket with a unique name and tags
4. **tags** - Key-value pairs for organizing and identifying resources (AWS best practice)

`terraform init` also creates `.terraform/` (downloaded providers and modules) and `.terraform.lock.hcl` (the exact provider version and checksums). Commit the lock file, but ignore `.terraform/` in Git.

## Summary

- **HCL** is Terraform's human-readable configuration language, built from blocks, arguments, and expressions
- **Values and references** connect blocks: a resource reference creates an implicit dependency
- **Configuration files** use `.tf` or `.tf.json`, are merged by Terraform, and can be split across multiple files
- **Providers** connect Terraform to APIs (like AWS), and version constraints control which provider builds are allowed
- **Resources** define infrastructure objects you want to create; arguments configure them and attributes are read back
- **Data sources** read existing infrastructure information without managing it
- We created our first resource (S3 bucket) using init, plan, apply, destroy

## Next Steps

Now let's dive deeper into [The Core Terraform Workflow](../05-core-workflow/README.md) - understanding each command in detail and the full lifecycle.
