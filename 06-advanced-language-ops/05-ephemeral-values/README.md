# Lesson 5: Ephemeral Values & Write-only Arguments

**Duration:** 60 minutes | **Level:** Advanced

## Table of Contents

- [The Problem: Secrets in State](#the-problem-secrets-in-state)
- [What Makes a Value Ephemeral?](#what-makes-a-value-ephemeral)
- [Ephemeral Input Variables and Outputs](#ephemeral-input-variables-and-outputs)
- [Ephemeral Resources](#ephemeral-resources)
- [Where Ephemeral Values Can Be Used](#where-ephemeral-values-can-be-used)
- [Write-only Arguments](#write-only-arguments)
- [Rotating Write-only Values](#rotating-write-only-values)
- [The ephemeralasnull Function](#the-ephemeralasnull-function)
- [Choosing an Approach](#choosing-an-approach)
- [Hands-On: Ephemeral Values Without AWS](#hands-on-ephemeral-values-without-aws)
- [Hands-On: Write-only Secrets on AWS](#hands-on-write-only-secrets-on-aws)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## The Problem: Secrets in State

In [Secrets Management](../../05-advanced/04-secrets-management/README.md) you learned to keep secrets out of `.tf` files and out of Git. That solves only half the problem. Before Terraform 1.10, **every value Terraform touched ended up in state or in a saved plan**:

| Where the secret came from | Where it still ended up |
|----------------------------|-------------------------|
| `variable "db_password" { sensitive = true }` | Resource attributes in state (for example `aws_db_instance.password`) |
| `resource "random_password"` | `result` attribute in state |
| `data "aws_secretsmanager_secret_version"` | `secret_string` attribute in state |
| Saved plan file (`terraform plan -out`) | Plan file contents |

`sensitive = true` only hides values in CLI output. It does **not** encrypt or remove them from state. Anyone who can read the state bucket can read the password.

Terraform now has two features that close this gap:

- **Ephemeral values** (Terraform 1.10+) - values that exist only while a plan or apply runs and are never written to state or plan files
- **Write-only arguments** (Terraform 1.11+) - resource arguments that accept a value, send it to the provider, and never store it

The course requires Terraform 1.11 or newer (see [Supported Versions](../../resources/versions.md)), so you can use both everywhere.

## What Makes a Value Ephemeral?

An ephemeral value is like a phone call: it is used during the conversation and not recorded. Terraform tracks ephemerality the same way it tracks sensitivity: any expression derived from an ephemeral value is also ephemeral.

Sources of ephemeral values:

| Source | Syntax | Minimum Terraform |
|--------|--------|-------------------|
| Ephemeral input variable | `variable "x" { ephemeral = true }` | 1.10 |
| Ephemeral output of a child module | `output "x" { ephemeral = true }` | 1.10 |
| Ephemeral resource | `ephemeral "type" "name" { ... }` | 1.10 |
| Locals derived from any of the above | `local.x` | 1.10 |
| `terraform.applying` | `terraform.applying` (true only during apply) | 1.10 |

## Ephemeral Input Variables and Outputs

### Ephemeral variables

Mark a variable `ephemeral = true` when its value must never be saved, such as a short-lived token passed in by CI:

```hcl
variable "api_token" {
  description = "Token for an external API, supplied at plan and apply time"
  type        = string
  sensitive   = true
  ephemeral   = true
}
```

Because the value is not saved in the plan file, **you must supply it again when you apply a saved plan**:

```bash
TF_VAR_api_token="$TOKEN" terraform plan -out=tfplan
TF_VAR_api_token="$TOKEN" terraform apply tfplan
```

If you forget, Terraform stops with an error like:

```text
Error: No value for required variable

The ephemeral input variable "api_token" was set during the plan phase, and
so must also be set during the apply phase.
```

Keep `sensitive = true` as well. `ephemeral` controls *storage*; `sensitive` controls *display*.

### Ephemeral outputs

Child modules can return ephemeral values to their caller with an ephemeral output:

```hcl
# modules/db_creds/main.tf
variable "password" {
  type      = string
  sensitive = true
  ephemeral = true
}

output "connection" {
  value = {
    host     = "db.internal"
    password = var.password
  }
  ephemeral = true
}
```

Two rules to remember:

- An output whose value is derived from an ephemeral value **must** set `ephemeral = true`, otherwise Terraform returns `Ephemeral value not allowed`.
- **Root module** outputs cannot be ephemeral (`Ephemeral output not allowed`). Root outputs are stored in state, so there is nowhere for an ephemeral value to go.

## Ephemeral Resources

An **ephemeral resource** is a new block type, alongside `resource` and `data`. It is opened at the start of each plan and apply, used, and then closed. Nothing about it is stored in state.

```hcl
# Generate a password. A new value is produced on every run.
ephemeral "random_password" "db" {
  length           = 20
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# Read an existing secret without copying it into state
ephemeral "aws_secretsmanager_secret_version" "admin" {
  secret_id = "app/db/admin"
}
```

Reference them with the `ephemeral.` prefix, for example `ephemeral.random_password.db.result` or `ephemeral.aws_secretsmanager_secret_version.admin.secret_string`.

During a run you see `Opening...` and `Closing...` messages instead of `Creating...` or `Reading...`:

```text
ephemeral.random_password.db: Opening...
ephemeral.random_password.db: Opening complete after 0s
ephemeral.random_password.db: Closing...
ephemeral.random_password.db: Closing complete after 0s
```

### Ephemeral vs managed vs data

| | `resource` | `data` | `ephemeral` |
|--|-----------|--------|-------------|
| **Stored in state** | Yes | Yes | No |
| **Stored in plan file** | Yes | Yes | No |
| **Lifecycle** | Create / update / delete | Read every run | Open, (renew), close every run |
| **Stable value between runs** | Yes | Depends on the source | No - re-evaluated every run |
| **Reference prefix** | `aws_x.name` | `data.aws_x.name` | `ephemeral.aws_x.name` |

The last row matters: `ephemeral "random_password"` produces a **different value on every run**. That is safe only when the value is consumed by something that ignores it after the first write, which is exactly how write-only arguments behave.

### Useful ephemeral resource types

The AWS provider 6.x and the `random` provider include:

| Ephemeral resource | Use |
|--------------------|-----|
| `random_password` | Generate a password that never touches state |
| `aws_secretsmanager_secret_version` | Read an existing secret value |
| `aws_secretsmanager_random_password` | Generate a password with the Secrets Manager API |
| `aws_ssm_parameter` | Read a SecureString parameter |
| `aws_kms_secrets` | Decrypt KMS-encrypted ciphertext |
| `aws_eks_cluster_auth` | Get a short-lived EKS authentication token |
| `aws_ecr_authorization_token` | Get a short-lived ECR registry token |

Run `terraform providers schema -json` after `terraform init` to list the ephemeral resources your provider version supports (`ephemeral_resource_schemas`).

## Where Ephemeral Values Can Be Used

Terraform enforces where ephemeral values may flow. If a value could end up in state, Terraform refuses it at `validate` time.

| Allowed | Not allowed |
|---------|-------------|
| Other ephemeral variables, locals and ephemeral resources | Normal arguments of managed resources (`resource` blocks) |
| Ephemeral outputs of **child** modules | Root module outputs |
| `provider` configuration blocks | Data source arguments |
| `provisioner` and `connection` blocks | Non-ephemeral outputs |
| **Write-only arguments** of managed resources | `count` and `for_each` |

### Provider configuration

Provider blocks are evaluated on every run and never stored, so they are a natural home for short-lived credentials:

```hcl
data "aws_eks_cluster" "this" {
  name = "demo"
}

# A short-lived token, fetched on every run, never written to state
ephemeral "aws_eks_cluster_auth" "this" {
  name = data.aws_eks_cluster.this.name
}

provider "kubernetes" {
  host                   = data.aws_eks_cluster.this.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
  token                  = ephemeral.aws_eks_cluster_auth.this.token
}
```

### What the errors look like

Passing an ephemeral value to a normal argument fails during `terraform validate`:

```text
Error: Invalid use of ephemeral value

  with aws_db_instance.reporting,
  on main.tf line 21, in resource "aws_db_instance" "reporting":
  21:   username            = local.admin.username

Ephemeral values are not valid for "username", because it is not a
write-only attribute and must be persisted to state.
```

Using one in `count` fails too:

```text
Error: Invalid count argument

The given "count" is derived from an ephemeral value, which means that
Terraform cannot persist it between plan/apply rounds.
```

## Write-only Arguments

A **write-only argument** accepts a value (ephemeral or not), passes it to the provider during apply, and stores `null` in state. Write-only arguments were added in Terraform 1.11 and by convention end in `_wo`.

Each one comes with a **version** argument. Terraform cannot compare a write-only value with the previous one (it never kept it), so the version number is how you tell the provider "send the value again".

| Resource | Write-only argument | Version argument |
|----------|---------------------|------------------|
| `aws_db_instance` | `password_wo` | `password_wo_version` |
| `aws_rds_cluster` | `master_password_wo` | `master_password_wo_version` |
| `aws_secretsmanager_secret_version` | `secret_string_wo` | `secret_string_wo_version` |
| `aws_ssm_parameter` | `value_wo` | `value_wo_version` |

The provider enforces the pairing. Setting `password_wo` without `password_wo_version` fails with `all of 'password_wo,password_wo_version' must be specified`.

### Example: one password, two consumers

This pattern generates a password, gives it to RDS, and stores a copy in Secrets Manager so applications can read it. Nothing secret is written to state. It extends the [m05-secrets lab](../../labs/m05-secrets/README.md) with an RDS instance:

```hcl
variable "db_password_version" {
  description = "Increment to rotate the database password"
  type        = number
  default     = 1
}

# 1. Generate the password at apply time. Never stored in state or plan.
ephemeral "random_password" "db" {
  length           = 20
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# 2. Store it in Secrets Manager so applications (and humans) can read it.
resource "aws_secretsmanager_secret" "db" {
  name                    = "app/db/password"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id                = aws_secretsmanager_secret.db.id
  secret_string_wo         = ephemeral.random_password.db.result
  secret_string_wo_version = var.db_password_version
}

# 3. Give the same value to RDS through a write-only argument.
resource "aws_db_instance" "app" {
  identifier          = "app-db"
  engine              = "postgres"
  instance_class      = "db.t4g.micro"
  allocated_storage   = 20
  username            = "app_admin"
  password_wo         = ephemeral.random_password.db.result
  password_wo_version = var.db_password_version
  skip_final_snapshot = true
}
```

Both write-only arguments receive the **same** generated value because they are evaluated in the same apply. Both use the same version variable, so they always rotate together. If you gave the password only to RDS, it would be lost forever after the apply: it is not in state, and the next run generates a different value.

### Reading an existing secret into a write-only argument

When someone else owns the secret, read it ephemerally and feed only the write-only argument:

```hcl
ephemeral "aws_secretsmanager_secret_version" "existing" {
  secret_id = "app/db/admin"
}

locals {
  admin = jsondecode(ephemeral.aws_secretsmanager_secret_version.existing.secret_string)
}

resource "aws_db_instance" "reporting" {
  identifier          = "reporting-db"
  engine              = "postgres"
  instance_class      = "db.t4g.micro"
  allocated_storage   = 20
  username            = "reporting_admin"
  password_wo         = local.admin.password
  password_wo_version = 1
  skip_final_snapshot = true
}
```

`local.admin` is ephemeral because it is derived from an ephemeral resource. That is why `username` is a literal here: `local.admin.username` would be rejected, because `username` is a normal argument that is stored in state.

## Rotating Write-only Values

Because Terraform cannot see a write-only value, changing the value alone does nothing. **Rotation is triggered by changing the version argument:**

1. Change `db_password_version` from `1` to `2` (in `terraform.tfvars` or with `-var`).
2. Run `terraform plan`. Terraform shows an in-place update to `password_wo_version` and `secret_string_wo_version`.
3. Run `terraform apply`. The ephemeral resource generates a new password and the provider sends it to both RDS and Secrets Manager.

```bash
terraform plan -var="db_password_version=2"
terraform apply -var="db_password_version=2"
```

Practical tips:

- Store the version in a variable or a `locals` block so related resources rotate together.
- Use a monotonically increasing number. Some teams use a date such as `20261203`.
- Write-only values are not checked for drift. If someone changes the password in the console, Terraform does not notice.

## The ephemeralasnull Function

`ephemeralasnull(value)` returns the same value with every ephemeral part replaced by `null`. Use it when you need the *shape* of an ephemeral object in a place that does not accept ephemeral values, such as a root output:

```hcl
module "creds" {
  source   = "./modules/db_creds"
  password = var.api_token
}

# Root outputs cannot be ephemeral, so strip the ephemeral parts
output "creds_shape" {
  value = ephemeralasnull(module.creds.connection)
}
```

Because the whole `connection` output is marked ephemeral, `creds_shape` is `null`. When only some attributes of an object are ephemeral, the non-ephemeral attributes are preserved. For example, `ephemeralasnull({ host = "db.internal", password = var.api_token })` returns `{ host = "db.internal", password = null }`. If the input was also sensitive, the result keeps the sensitive mark, so a root output still needs `sensitive = true`. Treat this function as an escape hatch for debugging and module interfaces, not as a way to "unlock" a secret: it never reveals the ephemeral value.

## Choosing an Approach

| Approach | Value in state? | Who generates the secret? | Rotation | Best for |
|----------|-----------------|---------------------------|----------|----------|
| `data "aws_secretsmanager_secret_version"` | **Yes** | Someone else | Outside Terraform | Legacy configs; avoid for new code |
| `ephemeral "aws_secretsmanager_secret_version"` | No | Someone else | Outside Terraform | Reading a secret to configure a provider or a write-only argument |
| `ephemeral "random_password"` + write-only argument | No | Terraform (each run) | Bump the `_wo_version` | Secrets Terraform must create and hand to a service |
| RDS `manage_master_user_password = true` | No | AWS (stored in Secrets Manager) | Automatic, managed by RDS | RDS and Aurora master passwords - the simplest option |

For RDS master passwords, prefer `manage_master_user_password = true`: AWS generates, stores and rotates the password and Terraform never sees it. It conflicts with `password_wo`; the provider rejects a configuration that sets both. Use write-only arguments for resources without a managed option, or when you need control over the value.

## Hands-On: Ephemeral Values Without AWS

This exercise uses only the `random` provider, so it needs no AWS credentials and costs nothing.

### Step 1: Create a working directory

```bash
mkdir -p ~/terraform-ephemeral-demo
cd ~/terraform-ephemeral-demo
```

### Step 2: Create main.tf

```hcl
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}

variable "api_token" {
  description = "Pretend API token; supplied at plan and apply time"
  type        = string
  sensitive   = true
  ephemeral   = true
}

# Managed resource: the result IS stored in state
resource "random_password" "stored" {
  length = 16
}

# Ephemeral resource: the result is NOT stored anywhere
ephemeral "random_password" "temporary" {
  length = 16
}

locals {
  # A local derived from an ephemeral value is ephemeral too
  token_length = length(var.api_token)
}
```

### Step 3: Apply and inspect state

```bash
terraform init
TF_VAR_api_token=abc123 terraform apply -auto-approve

# The managed password is in state
grep '"result"' terraform.tfstate

# The ephemeral password and the token are not
grep -c 'temporary' terraform.tfstate
grep -c 'abc123' terraform.tfstate
```

The first `grep` prints the stored password. The other two print `0`. Notice in the apply output that `ephemeral.random_password.temporary` was opened and closed even though nothing was created for it.

### Step 4: Saved plans need ephemeral variables again

```bash
TF_VAR_api_token=abc123 terraform plan -out=tfplan

# Fails: ephemeral variables are not saved in the plan
terraform apply tfplan

# Works
TF_VAR_api_token=abc123 terraform apply tfplan
```

### Step 5: Break it

Add this block and run `terraform validate`:

```hcl
resource "terraform_data" "leak" {
  input = var.api_token
}
```

Terraform rejects it with `Invalid use of ephemeral value`, because `input` is stored in state. Remove the block. Then try an `output` that returns `var.api_token`, with and without `ephemeral = true`, and read both error messages.

### Step 6: Clean up

```bash
terraform destroy -auto-approve
cd ~
rm -rf ~/terraform-ephemeral-demo
```

## Hands-On: Write-only Secrets on AWS

The [m05-secrets lab](../../labs/m05-secrets/README.md) already implements the AWS side of this lesson: an `ephemeral "random_password"` feeding `secret_string_wo` on `aws_secretsmanager_secret_version` and `value_wo` on `aws_ssm_parameter`. Work through it now with this lesson in mind:

1. Run the lab as written and confirm the password is not in state.
2. Complete the **Rotate the password** section, which bumps `secret_string_wo_version` and `value_wo_version`.
3. Run `terraform plan` twice without changing anything. The ephemeral password is regenerated each time, yet the plan shows no changes. Explain why (hint: the version arguments did not change).
4. Do the **Break it** exercises 1 and 2, which show what goes wrong with `secret_string` and with a managed `random_password`.
5. Destroy the lab resources.

**Cost:** Secrets Manager charges about $0.40 per secret per month, prorated. SSM standard parameters are free. Destroy the lab when you finish.

## Best Practices

- **Prefer managed options first** - use `manage_master_user_password` for RDS and IAM roles instead of static keys wherever possible
- **Use ephemeral resources to read secrets** - replace `data "aws_secretsmanager_secret_version"` with its ephemeral equivalent when the value only feeds a provider or write-only argument
- **Pair every write-only argument with a version** - and drive related versions from one variable so they rotate together
- **Never generate a write-only value you do not store somewhere** - an ephemeral password given only to RDS is lost after the apply
- **Keep `sensitive = true` on ephemeral variables** - ephemeral stops storage, sensitive stops display
- **Do not output secrets** - root outputs live in state; return ephemeral outputs only from child modules
- **Still protect state** - ephemeral values reduce what is in state, but state still contains infrastructure details; keep the backend encrypted and access-controlled
- **Pin Terraform 1.11+** - older CLIs do not understand `ephemeral` blocks or write-only arguments

## Summary

- `sensitive` hides values in output; it does not keep them out of state
- **Ephemeral values** (1.10+) exist only during a run: ephemeral variables, child module outputs, ephemeral resources, and anything derived from them
- Ephemeral values may flow into providers, provisioners, connections, other ephemeral contexts and **write-only arguments**, and nowhere else
- **Write-only arguments** (1.11+) such as `password_wo` and `secret_string_wo` send a value to the provider and store `null`
- Bump the matching `_wo_version` argument to rotate a write-only value
- `ephemeralasnull()` strips ephemeral parts from a value when you need its shape
- For RDS master passwords, `manage_master_user_password = true` remains the simplest secure choice

## Next Steps

Learn how to build reusable, versioned modules in [Module Design for Reuse](../06-module-design/README.md).
