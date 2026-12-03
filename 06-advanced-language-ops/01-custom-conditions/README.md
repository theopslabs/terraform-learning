# Lesson 1: Custom Conditions & Contracts

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [Why Custom Conditions?](#why-custom-conditions)
- [The Four Kinds of Condition](#the-four-kinds-of-condition)
- [Variable Validation](#variable-validation)
- [Preconditions and Postconditions](#preconditions-and-postconditions)
- [Check Blocks](#check-blocks)
- [When Each Condition Runs](#when-each-condition-runs)
- [Writing Good Error Messages](#writing-good-error-messages)
- [Choosing the Right Condition](#choosing-the-right-condition)
- [Testing Conditions with expect_failures](#testing-conditions-with-expect_failures)
- [Hands-On: Custom Conditions Lab](#hands-on-custom-conditions-lab)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why Custom Conditions?

A module is a contract. Its variables are the inputs it accepts, its outputs are the promises it makes, and somewhere in between it makes assumptions: that an AMI is `x86_64`, that a subnet belongs to the right VPC, that production always has more than one instance.

Without custom conditions, a broken assumption shows up late and far from the cause: an API error halfway through an apply, or a resource that is created successfully but is wrong. Custom conditions move that failure to the earliest possible moment and replace a provider error with a message you wrote.

- **Fail early** - reject bad input during plan, before anything changes
- **Fail clearly** - point at the input that is wrong and say how to fix it
- **Document assumptions** - the condition is executable documentation that cannot go stale
- **Protect consumers** - outputs can guarantee properties that callers rely on
- **Detect drift** - `check` blocks keep asserting things about real infrastructure on every run

You met simple `validation` blocks in [Module 2](../../02-core-concepts/02-variables-and-outputs/README.md) and `terraform test` in [Module 5](../../05-advanced/02-testing-validation/README.md). This lesson goes further: cross-variable rules, conditions on resources, data sources and outputs, continuous checks, and proving all of them with tests.

## The Four Kinds of Condition

| Kind | Where you write it | What it can reference | Failure is | Minimum Terraform |
|------|--------------------|-----------------------|------------|-------------------|
| `validation` | Inside a `variable` block | The variable, other variables, locals, data sources | Error | 0.13 (cross-variable: 1.9) |
| `precondition` | `lifecycle` of a resource or data source, or inside an `output` | Anything in the module, but not `self` | Error | 1.2 |
| `postcondition` | `lifecycle` of a resource or data source | Anything in the module, plus `self` | Error | 1.2 |
| `check` | Top-level `check` block | Anything in the module, plus its own scoped data source | **Warning** | 1.5 |

Every condition has the same two parts:

```hcl
condition     = <expression that returns true when everything is fine>
error_message = "<what is wrong and how to fix it>"
```

## Variable Validation

A `validation` block checks one input variable. It runs first, before Terraform plans any resource, so it is the cheapest place to reject bad input.

### Single-variable rules

```hcl
variable "environment" {
  description = "Deployment environment"
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod. Got: \"${var.environment}\"."
  }
}
```

A variable can have several `validation` blocks. Terraform evaluates all of them and reports every failure, so prefer several focused rules over one large `&&` expression: each failure then gets its own precise message.

```hcl
variable "port_range" {
  type = object({
    min = number
    max = number
  })

  validation {
    condition     = var.port_range.min >= 1024 && var.port_range.max <= 65535
    error_message = "port_range must stay within 1024-65535."
  }

  validation {
    condition     = var.port_range.min < var.port_range.max
    error_message = "port_range.min (${var.port_range.min}) must be lower than port_range.max (${var.port_range.max})."
  }
}
```

### Useful functions in conditions

| Function | Use it for | Example |
|----------|-----------|---------|
| `contains()` | Allowed values | `contains(["t3.micro", "t3.small"], var.instance_type)` |
| `can(regex())` | Format checks | `can(regex("^[a-z0-9-]+$", var.name))` |
| `can(cidrhost())` | Valid CIDR | `can(cidrhost(var.vpc_cidr, 0))` |
| `alltrue([for ...])` | Every element of a list or map | `alltrue([for s in var.subnets : can(cidrhost(s, 0))])` |
| `length()` | Size limits | `length(var.name) <= 32` |
| `try()` | Optional nested attributes | `try(var.settings.retention_days > 0, false)` |
| `startswith()` / `endswith()` | Prefixes and suffixes | `startswith(var.ami_id, "ami-")` |

`can()` returns `false` if its expression errors, so it turns "this would crash" into a clean condition. `try()` returns the first argument that does not error, which is the right tool when an attribute may be missing.

### Cross-variable validation (Terraform 1.9+)

Before Terraform 1.9, a validation could reference only its own variable. A rule like "prod needs at least two replicas" had to be written as a precondition on some resource, far away from the input it described. Since 1.9, a validation can reference other variables, locals, and data sources:

```hcl
variable "environment" {
  type = string
}

variable "replicas" {
  type    = number
  default = 1

  validation {
    condition     = var.environment != "prod" || var.replicas >= 2
    error_message = "prod needs at least 2 replicas for high availability. Got ${var.replicas}."
  }
}

variable "enable_tls" {
  type    = bool
  default = false

  validation {
    condition     = var.environment != "prod" || var.enable_tls
    error_message = "enable_tls must be true when environment is \"prod\"."
  }
}
```

The pattern `A || B` reads as "either the rule does not apply, or it is satisfied". Put the rule on the variable the user should change: if `replicas` is too low, the error should point at `replicas`, not at `environment`.

> **Course note:** The course requires Terraform 1.11+, so cross-variable validation is always available. If you maintain a public module that still supports older versions, raise its `required_version` to `>= 1.9` before you use this feature.

### What validation cannot do

- It cannot reference resource attributes, because it runs before any resource is planned.
- It cannot see values that are unknown until apply. If a referenced value is unknown, Terraform skips the rule and checks it later.
- It does not skip defaults: a default value is validated like any other value, so a broken default fails every plan that does not override it. Test your defaults.

## Preconditions and Postconditions

Preconditions and postconditions live in the `lifecycle` block of a resource or data source. They express assumptions and guarantees about **that object**.

- A **precondition** is checked **before** Terraform plans the object. Use it for assumptions the object depends on: "the AMI I am about to use is `x86_64`".
- A **postcondition** is checked **after** Terraform knows the object's attributes. Use it for guarantees about the result: "the bucket I created has versioning enabled".

### Precondition on a resource

The classic use is checking data that comes from somewhere else, such as a data source:

```hcl
data "aws_ami" "app" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-kernel-6.1-*"]
  }
}

resource "aws_instance" "app" {
  ami           = data.aws_ami.app.id
  instance_type = var.instance_type

  lifecycle {
    precondition {
      condition     = data.aws_ami.app.architecture == "x86_64"
      error_message = "AMI ${data.aws_ami.app.id} is ${data.aws_ami.app.architecture}, but ${var.instance_type} needs x86_64. Use a Graviton instance type or an x86_64 AMI."
    }
  }
}
```

The AMI filter does not mention architecture, so tomorrow it might return an `arm64` image. The precondition turns that silent risk into a clear plan-time error.

### Postcondition and `self`

Inside a postcondition, `self` refers to the object the block belongs to. You cannot write `aws_instance.app.public_ip` inside `aws_instance.app` (that would be a self-reference cycle), so `self` is the only way to read the object's own attributes:

```hcl
resource "aws_instance" "app" {
  ami           = data.aws_ami.app.id
  instance_type = var.instance_type
  subnet_id     = var.subnet_id

  lifecycle {
    postcondition {
      condition     = self.public_ip == ""
      error_message = "Instance ${self.id} received a public IP. Application servers must stay private; check map_public_ip_on_launch on subnet ${var.subnet_id}."
    }
  }
}
```

`self` is available in postconditions only. In a precondition the object does not exist yet, so there is nothing for `self` to refer to.

### Postcondition on a data source

Data source postconditions validate what a lookup returned. They stop bad data from flowing into every resource that uses it:

```hcl
data "aws_vpc" "selected" {
  id = var.vpc_id

  lifecycle {
    postcondition {
      condition     = self.enable_dns_support && self.enable_dns_hostnames
      error_message = "VPC ${self.id} must have DNS support and DNS hostnames enabled for VPC endpoints to work."
    }
  }
}
```

### Precondition on an output

Outputs accept a `precondition` (not a postcondition) directly in the `output` block. It guards the promise the module makes to its callers:

```hcl
output "api_url" {
  description = "Public URL of the API"
  value       = "https://${aws_lb.api.dns_name}"

  precondition {
    condition     = aws_lb.api.internal == false
    error_message = "api_url is only meaningful for an internet-facing load balancer."
  }
}
```

If the precondition fails, the output is not written, so a downstream `terraform_remote_state` consumer never reads a broken value.

### What a failure does

| Condition | Fails during plan | Fails during apply |
|-----------|------------------|--------------------|
| Precondition | Plan stops; nothing changes | The object is **not** created or updated |
| Postcondition | Plan stops; nothing changes | The object **is** already created or updated and stays in state; everything that depends on it is skipped |

The last cell surprises people. A postcondition does not roll back. If `aws_instance.app` is created and its postcondition fails, the instance exists and is recorded in state, and the dependents are skipped. Fix the cause, then apply again.

## Check Blocks

A `check` block is a **continuous assertion**. It is not tied to one resource, and a failure is a **warning**: the plan or apply still succeeds. Use it for things you want to know about but that should not stop a deployment, such as "the website responds" or "the certificate is not about to expire".

```hcl
check "api_health" {
  # Scoped data source: visible only inside this check block.
  data "http" "health" {
    url = "https://${aws_lb.api.dns_name}/health"
  }

  assert {
    condition     = data.http.health.status_code == 200
    error_message = "API health check returned ${data.http.health.status_code}, expected 200."
  }
}
```

### Scoped data sources

A check block can declare **one** nested data source. It differs from a normal data source in three ways:

- It can be referenced only inside its own `check` block.
- If it fails to read (the endpoint is down, the file is missing), the error becomes a **warning**. A normal data source failure would stop the whole run.
- It is read at the **end** of plan and apply, after the rest of the configuration. In plan output you will see `will be read during apply (config will be reloaded to verify a check block)`. That is expected.

A check block can also have no data source and several `assert` blocks. Each `condition` must reference at least one object from the configuration (a variable, local, resource, or data source); a constant such as `true` is rejected:

```hcl
check "cost_guardrails" {
  assert {
    condition     = !(var.environment == "dev" && var.enable_nat_gateway)
    error_message = "dev has a NAT Gateway enabled (~$32/month). Is this intentional?"
  }

  assert {
    condition     = length(var.instance_types) <= 3
    error_message = "More than 3 instance types makes Savings Plans harder to use."
  }
}
```

### Where check blocks shine

- **Health checks** after apply: an HTTP endpoint, a DNS record, a TLS certificate
- **Drift you tolerate**: someone changed a setting in the console and you want to see it, not fail on it
- **Soft policies**: cost or tagging conventions that should warn, not block
- **Scheduled runs**: HCP Terraform health assessments run check blocks on a schedule and alert when one fails

## When Each Condition Runs

| Condition | Evaluated during plan | Evaluated during apply | Uses unknown values? |
|-----------|----------------------|------------------------|----------------------|
| `validation` | Yes, first | Again, if its inputs were unknown during plan | Skipped while unknown |
| `precondition` | Yes, before the object is planned | Again before the object is changed | Deferred to apply while unknown |
| `postcondition` | Yes, after the object is planned, if the attributes it reads are known | Yes, after the object is changed | Deferred to apply while unknown |
| `check` | Yes, at the end | Yes, at the end | Reported as "unknown" until known |

The "unknown" column matters most for postconditions. On a first apply, an attribute such as `aws_instance.app.public_ip` is `(known after apply)`, so Terraform cannot evaluate the postcondition during plan and checks it after the instance is created. On later runs the value is in state, so the same postcondition fails during plan. The lab shows both cases with a `random_integer` resource.

Postconditions also run when the object has **no changes**. Changing an input that the postcondition reads (for example, adding a port to a "reserved" list) can make an existing object fail its postcondition during the next plan.

## Writing Good Error Messages

An error message is the only documentation most people will read. Terraform prints the values it used just above your message, so your job is to explain the rule and the fix.

| Weak message | Better message |
|--------------|----------------|
| `Invalid input.` | `environment must be one of: dev, staging, prod. Got: "production".` |
| `Replicas too low.` | `prod needs at least 2 replicas for high availability. Got 1.` |
| `AMI check failed.` | `AMI ami-0abc is arm64, but t3.micro needs x86_64. Use a Graviton instance type or an x86_64 AMI.` |
| `Bad CIDR` | `vpc_cidr must be a valid IPv4 CIDR such as 10.0.0.0/16. Got: "10.0.0.0/33".` |

Guidelines:

- **Name the input** the user should change, using its exact variable name
- **Show the actual value** with interpolation, so nobody has to dig through the plan
- **State the rule** in plain language ("must be", "needs at least")
- **Suggest a fix** when there is an obvious one
- **Write full sentences** that start with a capital letter or the variable name and end with a period
- **Never print secrets**: interpolating a `sensitive` value into an error message hides the whole message

## Choosing the Right Condition

| Question | Use |
|----------|-----|
| Is a single input malformed or out of range? | `validation` |
| Do two inputs conflict with each other? | `validation` with a cross-variable reference (1.9+) |
| Does a resource depend on an assumption about a data source or another resource? | `precondition` on that resource |
| Must a created or looked-up object have a property that the rest of the config relies on? | `postcondition` with `self` |
| Must an output always satisfy a rule for its consumers? | `precondition` on the `output` |
| Should a problem be reported but never block a deployment? | `check` block |
| Should Terraform keep checking real infrastructure after deployment (health, expiry, drift)? | `check` block with a scoped data source |
| Is it an organization-wide policy across many workspaces? | Policy as code (Sentinel or OPA), not a module condition |

A rule of thumb: **validate inputs, precondition assumptions, postcondition guarantees, check health.**

## Testing Conditions with expect_failures

A condition that never fires might be broken. `terraform test` can prove each one works by expecting it to fail. List the **checkable object** that owns the condition:

| Condition | What to put in `expect_failures` |
|-----------|----------------------------------|
| Validation on `var.replicas` | `var.replicas` |
| Precondition or postcondition on `aws_instance.app` | `aws_instance.app` |
| Postcondition on `data.aws_vpc.selected` | `data.aws_vpc.selected` |
| Precondition on `output "api_url"` | `output.api_url` |
| Check block `"api_health"` | `check.api_health` |

```hcl
mock_provider "aws" {}

run "prod_requires_two_replicas" {
  command = plan

  variables {
    environment = "prod"
    replicas    = 1
    enable_tls  = true
  }

  expect_failures = [var.replicas]
}

run "rejects_arm64_ami" {
  command = plan

  override_data {
    target = data.aws_ami.app
    values = {
      architecture = "arm64"
    }
  }

  expect_failures = [aws_instance.app]
}
```

Things to know:

- A run with `expect_failures` **passes only if** every listed object fails. If the condition does not fire, you get `Missing expected failure`.
- Inside `terraform test`, a failing `check` block fails the run unless it is listed in `expect_failures`. Outside tests it is only a warning.
- With `command = plan`, a postcondition that reads a computed attribute is unknown and cannot fail. Use `override_resource` with `override_during = plan` (Terraform 1.11+) to give it a known value, or use `command = apply` with a mock provider.
- Test the **happy path** too. A run without `expect_failures` proves valid input is accepted.

## Hands-On: Custom Conditions Lab

Work through the [m06-custom-conditions lab](../../labs/m06-custom-conditions/README.md). It costs $0 and needs no AWS credentials: it uses the `local` and `random` providers to generate a service configuration file.

You will:

1. Apply a configuration protected by single-variable and cross-variable validation, a data source postcondition, a resource precondition, a resource postcondition, and a check block.
2. Trigger every condition on purpose and read the error or warning.
3. See a postcondition fail during plan on one run and during apply on another.
4. Run nine offline tests, seven of which use `expect_failures`.

## Best Practices

- **Validate at the edge.** Put rules on input variables whenever possible; they are cheapest and give the clearest message.
- **One rule per block.** Several focused `validation` blocks beat one long condition.
- **Prefer cross-variable validation over preconditions** for rules that only involve inputs (Terraform 1.9+).
- **Use preconditions for external assumptions** about data sources, remote state, or other modules.
- **Use postconditions for guarantees** that other resources or consumers rely on.
- **Keep check blocks for things that should warn.** Do not use a check where a failure must stop a deployment.
- **Do not duplicate provider validation.** If AWS already rejects the value with a clear error during plan, a condition adds noise.
- **Test every condition** with `expect_failures`, plus at least one valid run.
- **Document conditions** in the module README so callers know the contract before they hit it.

## Summary

- **`validation`** checks input variables before anything is planned; since Terraform 1.9 it can reference other variables
- **`precondition`** checks assumptions before a resource, data source, or output is evaluated
- **`postcondition`** checks the result after Terraform knows the object's attributes, using `self`
- **`check` blocks** are continuous assertions that warn instead of failing, and their scoped data source errors become warnings too
- Conditions that read unknown values are **deferred to apply**, and a failed postcondition does **not** roll back the object
- **Good error messages** name the input, show the value, state the rule, and suggest a fix
- **`expect_failures`** in `terraform test` proves that each condition actually fires

## Next Steps

Learn how to rename, reorganize, and split configurations without destroying anything in [Lesson 2: Refactoring at Scale](../02-refactoring-at-scale/README.md).
