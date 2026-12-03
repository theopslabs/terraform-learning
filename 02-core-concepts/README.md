# Module 2: Core Concepts

**Duration:** ~5-6 hours | **Level:** Beginner-Intermediate | **Prerequisites:** Module 1 completed

## 1. Overview and Learning Objectives

This module builds on the foundations from Module 1. You'll learn how Terraform tracks infrastructure with state, how to make configurations reusable with variables and outputs, how to query existing resources with data sources, how to manage providers and versions, and how to create multiple resources efficiently with meta-arguments. These are the ideas that decide whether a plan is safe to apply: almost every production incident caused by Terraform traces back to state, versions, or resource addressing.

### Visual Workflow Connection

This module makes the workflow accurate. **State** is Terraform's memory, **variables and outputs** shape the desired state, **data sources** read the real cloud, **providers** connect Terraform to APIs, and **meta-arguments** change the dependency graph.

**Diagram focus:** the three inputs to the plan engine and the graph that `apply` walks.

See the [Visual Workflow Guide](../resources/visual-workflow-guide.md#module-2-core-concepts) for the diagram-first explanation and the Module 2 walkthrough.

### Learning Objectives

By the end of this module, you will be able to:

- Explain what the Terraform state file is and why it's critical
- Understand local vs remote state and state locking
- Use input variables, variable types, validation, and `.tfvars` files
- Define and use outputs, including sensitive outputs
- Query existing AWS resources using data sources
- Configure providers with version constraints and use provider aliases
- Use `count` and `for_each` to create multiple resources
- Use `depends_on` and control resource behavior with `lifecycle` blocks
- Predict how a plan will change when a resource address, variable value, or provider version changes
- Rename resources with `moved` blocks and adopt existing infrastructure with `import` blocks

## 2. Core Concepts and Architecture

**State is Terraform's memory.** The state file maps each resource address in your configuration (for example `aws_s3_bucket.logs`) to a real object ID in AWS, and caches its attributes. Without state, Terraform cannot tell "create a new bucket" from "this bucket already exists". State is plain JSON and can contain secrets, so it never belongs in Git. See [Lesson 1: Terraform State](./01-terraform-state/README.md).

**A plan is a three-way comparison.** `terraform plan` reads the configuration (desired state), the state file (recorded state), and the real infrastructure (refreshed through the provider). Differences between state and reality are **drift**; differences between configuration and refreshed state become planned actions: create, update in place, replace, or destroy.

**Local vs remote state and locking.** Local state works for learning, but teams need a remote backend with locking so two applies never write the same state at once. This course uses the S3 backend with native locking (`use_lockfile = true`), covered in depth in [Module 3: Remote State and Backends](../03-intermediate/05-remote-state-and-backends/README.md). See the [state locking section](./01-terraform-state/README.md#state-locking) of Lesson 1.

**Variables in, outputs out, locals in between.** Input variables are the configuration's API: typed, validated, and supplied from defaults, `.tfvars` files, environment variables, or the CLI. Locals name derived values (tags, prefixes) so they are computed once. Outputs expose results to humans, scripts, and other configurations, and can be marked `sensitive`. See [Lesson 2: Variables and Outputs](./02-variables-and-outputs/README.md).

**Data sources read, resources manage.** A data source looks up something Terraform does not own (the latest AMI, the current account ID, the list of availability zones) during plan. It never creates or destroys anything. See [Lesson 3: Data Sources Deep Dive](./03-data-sources-deep-dive/README.md).

**Providers are versioned plugins.** `required_providers` declares where a provider comes from and which versions are acceptable; `terraform init` resolves an exact version and records it, with checksums, in `.terraform.lock.hcl`. Aliases let one configuration talk to several regions or accounts. This course targets AWS provider `~> 6.0` (see [Supported Versions](../resources/versions.md)). See [Lesson 4: Providers and Versions](./04-providers-and-versions/README.md).

**Meta-arguments shape the graph.** `count` and `for_each` turn one block into many instances; the instance key (`[0]` vs `["alice"]`) becomes part of the address stored in state. `depends_on` adds an edge Terraform cannot infer from references, and `lifecycle` changes how replacements and deletions happen. See [Lesson 5: Meta-Arguments](./05-meta-arguments/README.md).

**Addresses are identity, so refactoring needs care.** Because state is keyed by address, renaming a resource looks like "destroy old, create new". `moved` blocks rewrite the address instead, `import` blocks adopt objects created outside Terraform, and `removed` blocks let Terraform forget an object without destroying it. Practice all three in the [m02-import-refactor lab](../labs/m02-import-refactor/README.md).

## 3. Architecture Diagrams

How `terraform plan` decides what to do: look for the refresh step, where state is compared with real infrastructure before any diff against your configuration.

```mermaid
flowchart LR
    CFG["Configuration: .tf files + variable values"] --> DIFF
    DS["Data sources: read-only lookups"] --> CFG
    STATE["Recorded state: terraform.tfstate"] --> REFRESH["Refresh: read each object via provider"]
    REAL["Real AWS infrastructure"] --> REFRESH
    REFRESH --> DIFF{"Compare desired vs refreshed"}
    DIFF -->|"no difference"| NOOP["No changes"]
    DIFF -->|"not in state"| CREATE["+ create"]
    DIFF -->|"mutable argument differs"| UPDATE["~ update in place"]
    DIFF -->|"immutable argument differs"| REPLACE["-/+ replace"]
    DIFF -->|"in state, not in config"| DESTROY["- destroy"]
```

Where a variable's value comes from: each source to the right overrides the ones to its left, matching the [Terraform variable definition precedence](https://developer.hashicorp.com/terraform/language/values/variables#variable-definition-precedence).

```mermaid
flowchart LR
    DEF["default in variable block"] --> ENV["TF_VAR_name environment variables"]
    ENV --> TFV["terraform.tfvars"]
    TFV --> JSON["terraform.tfvars.json"]
    JSON --> AUTO["*.auto.tfvars and *.auto.tfvars.json, lexical order"]
    AUTO --> CLI["-var and -var-file, in command-line order"]
    CLI --> FINAL(["Value used in plan"])
```

How Terraform orders work: solid arrows are implicit dependencies created by references; the dashed arrow is an explicit `depends_on` for a dependency Terraform cannot see. Independent branches run in parallel.

```mermaid
flowchart TD
    AMI["data.aws_ami.al2023"] --> WEB["aws_instance.web"]
    VPC["aws_vpc.main"] --> SUBNET["aws_subnet.app"]
    VPC --> SG["aws_security_group.web"]
    SUBNET --> WEB
    SG --> WEB
    ROLE["aws_iam_role.app"] --> PROFILE["aws_iam_instance_profile.app"]
    ROLE --> POLICY["aws_iam_role_policy.s3_read"]
    PROFILE --> WEB
    POLICY -.->|"depends_on"| WEB
```

## 4. Real-World Engineering Scenarios

### Lost or corrupted local state

- **Situation:** An engineer runs Terraform from a laptop with local state. The laptop is rebuilt, or two people apply the same stack at the same time from different copies of `terraform.tfstate`.
- **What goes wrong:** Terraform no longer knows it owns the resources. The next plan proposes creating everything again, which fails on unique names or silently creates duplicates. Concurrent applies overwrite each other's state.
- **Terraform answer:** Store state in a remote backend with encryption, versioning, and locking (S3 with `use_lockfile = true`). Recover lost entries with `import` blocks rather than hand-editing JSON. See [Lesson 1](./01-terraform-state/README.md#local-vs-remote-state) and [Module 3: Remote State and Backends](../03-intermediate/05-remote-state-and-backends/README.md).

### Renaming a resource destroys it

- **Situation:** A team renames `aws_s3_bucket.bucket` to `aws_s3_bucket.audit_logs` to follow a naming convention.
- **What goes wrong:** The plan shows `- destroy` for the old address and `+ create` for the new one. For a bucket full of audit logs or a database, that is an outage or data loss.
- **Terraform answer:** Add a `moved { from = ... to = ... }` block. The plan shows the address change with no infrastructure changes, and the move is reviewed like any other code. Practice it in the [m02-import-refactor lab](../labs/m02-import-refactor/README.md).

### Removing one server deletes the wrong ones

- **Situation:** Three web servers are created with `count = length(var.servers)` from `["web-a", "web-b", "web-c"]`. The team removes `web-a` from the list.
- **What goes wrong:** Indexes shift: `[0]` becomes `web-b` and `[1]` becomes `web-c`. Terraform updates or replaces `[0]` and `[1]` and destroys `[2]`, touching every server instead of one.
- **Terraform answer:** Use `for_each` with a set or map so each instance is keyed by a stable name (`["web-a"]`). Removing one key destroys only that instance. Migrate existing `count` instances with `moved` blocks per index. See [Lesson 5: count vs for_each](./05-meta-arguments/README.md).

### A provider upgrade breaks the plan

- **Situation:** A CI job runs `terraform init` on a fresh runner. The configuration has no version constraint, so it downloads the newest AWS provider major version.
- **What goes wrong:** Arguments were renamed or removed in the new major version. The plan errors, or worse, proposes unexpected changes in production.
- **Terraform answer:** Declare `version = "~> 6.0"` in `required_providers` and commit `.terraform.lock.hcl` so every machine installs the same build. Upgrade deliberately with `terraform init -upgrade` on a branch, review the plan, and read the provider upgrade guide. See [Lesson 4: Version Constraints](./04-providers-and-versions/README.md#version-constraints).

### Adopting console-created resources

- **Situation:** A bucket and a security group were created by hand in the console during an incident. The team wants them managed by Terraform.
- **What goes wrong:** Writing a matching `resource` block alone makes Terraform try to create a second object, which fails or duplicates the resource.
- **Terraform answer:** Add an `import` block with the target address and the real ID, run `terraform plan` (optionally with `-generate-config-out`) to see an import instead of a create, then apply. The [m02-import-refactor lab](../labs/m02-import-refactor/README.md) walks through this with an S3 bucket.

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|
| Multiple instances | `count` | `for_each` | Instances are identical and interchangeable, or you need an on/off toggle (`count = var.enabled ? 1 : 0`) | Instances have identities or different settings, or items may be removed from the middle |
| Named values | Input variable | Local value | Callers or environments must be able to change the value | The value is derived or fixed inside the configuration and should not be overridden |
| Finding existing IDs | Data source lookup | Hard-coded ID | The ID changes over time (latest AMI) or differs per account/region | The ID must never change silently and a lookup would add risk (a pinned, approved AMI) |
| Provider versions | Pessimistic `~> 6.0` | Exact `= 6.x.y` | You want bug fixes and features within a major version, with the lock file pinning the exact build | A regulated stack needs every upgrade to be an explicit code change, accepting more upgrade toil |
| Secret outputs | `sensitive = true` output | No output at all | Another tool or configuration genuinely needs the value | Nobody needs it; remember sensitive values are still stored in plain text in state |

## 6. Technology Comparisons

### Creating many similar resources

| Dimension | `count` | `for_each` | Separate resource blocks |
|-----------|---------|------------|--------------------------|
| Input | Whole number | Map or set of strings | None |
| Address in state | `aws_instance.web[0]` | `aws_instance.web["web-a"]` | `aws_instance.web_a` |
| Remove a middle item | Shifts indexes, touches later instances | Removes only that key | Delete one block |
| Per-instance differences | Awkward (index lookups) | Natural (`each.value`) | Full freedom |
| Best for | Identical copies, conditional creation | Named or configured items | Two or three truly different resources |

Nested repeated blocks inside a resource (such as ingress rules) are handled with [`dynamic` blocks](https://developer.hashicorp.com/terraform/language/expressions/dynamic-blocks), which this course does not cover yet.

### Values in a configuration

| Dimension | Input variables | Locals | Outputs |
|-----------|-----------------|--------|---------|
| Direction | Into the configuration | Internal only | Out of the configuration |
| Set by | Defaults, tfvars, env vars, CLI | Expressions in code | Expressions in code |
| Validation | `type` and `validation` blocks | Not applicable | `precondition` in an output |
| Can be sensitive | Yes | Inherits sensitivity | Yes |
| Typical use | Environment name, instance size | Common tags, name prefixes | IDs, endpoints, ARNs for other tools |

### Reading values Terraform does not manage here

| Dimension | Data source | `terraform_remote_state` | SSM Parameter Store lookup |
|-----------|-------------|--------------------------|-----------------------------|
| Reads from | Provider API (AWS) | Another stack's state file | `aws_ssm_parameter` data source |
| Coupling | To the real resource | To the other stack's outputs and backend | To a published parameter name |
| Access needed | API read permissions | Read access to the whole state file, including secrets | `ssm:GetParameter` on specific paths |
| Works for non-Terraform producers | Yes | No | Yes |
| Best for | Looking up AMIs, accounts, existing VPCs | Small teams sharing outputs between stacks | Publishing stable contracts between teams |

## 7. Best Practices and Anti-patterns

### Best Practices

- Keep state remote, encrypted, versioned, and locked, because it is the only record of what Terraform owns.
- Run `terraform plan` and read every `-/+` line before applying, because replacements are where data loss hides.
- Give every variable a `type` and `description`, and add `validation` for constrained values, so mistakes fail before any AWS call.
- Use locals for derived values such as tags and name prefixes, so one change updates every resource.
- Prefer `for_each` over `count` for anything with an identity.
- Pin `required_version` and providers with `~>` and commit `.terraform.lock.hcl`, so every machine and CI runner plans with the same code.
- Refactor with `moved`, adopt with `import`, and forget with `removed` blocks, so state changes go through code review.
- Use `lifecycle { prevent_destroy = true }` on stateful resources such as databases and log buckets.

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|
| Committing `terraform.tfstate` to Git | Leaks secrets and causes conflicting copies of state | Remote backend; add `*.tfstate*` to `.gitignore` |
| Hand-editing state JSON | One typo corrupts state for the whole team | `moved`, `import`, `removed` blocks, or `terraform state` commands with a backup |
| No provider version constraints | A new major version breaks plans without warning | `~>` constraints plus a committed lock file |
| `count` over a list of names | Removing one item shifts and recreates others | `for_each` over a set or map |
| `depends_on` everywhere | Hides real data flow and slows plans | Reference attributes; use `depends_on` only for hidden dependencies |
| Hard-coded AMI and account IDs | Breaks across regions and accounts | Data sources such as `aws_ami` and `aws_caller_identity` |
| Treating `sensitive = true` as encryption | The value is still plain text in state | Restrict state access; keep secrets in a secrets manager |

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|
| 1 | [Terraform State](./01-terraform-state/README.md) | State file, purpose, local state, state locking, remote state basics, state commands | 60 min |
| 2 | [Variables and Outputs](./02-variables-and-outputs/README.md) | Input variables, types, defaults, validation, tfvars, outputs, sensitive values | 90 min |
| 3 | [Data Sources Deep Dive](./03-data-sources-deep-dive/README.md) | Querying existing resources, filters, combining data sources with resources | 60 min |
| 4 | [Providers and Versions](./04-providers-and-versions/README.md) | required_providers, version constraints, multiple providers, aliases, regions | 60 min |
| 5 | [Meta-Arguments](./05-meta-arguments/README.md) | count, for_each, depends_on, lifecycle (create_before_destroy, prevent_destroy, ignore_changes) | 90 min |

### Labs

| Lab | What you build | AWS cost |
|-----|----------------|----------|
| [m02-variables-meta](../labs/m02-variables-meta/README.md) | Variables, validation, locals, `count` / `for_each`, `depends_on` with SSM parameters | $0 |
| [m02-import-refactor](../labs/m02-import-refactor/README.md) | Import an existing S3 bucket, then practice `moved` and `removed` blocks | $0 |

See the [labs index](../labs/README.md) for setup, cost guidance, and cleanup.

### Quick Example

Validated input, shared locals, stable `for_each` keys, a safe rename, and an output in one file:

```hcl
variable "environment" {
  type        = string
  description = "Deployment environment"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging, or prod."
  }
}

variable "app_config" {
  type        = map(string)
  description = "Application settings keyed by name"
  default     = { log_level = "info", page_size = "50" }
}

locals {
  prefix = "/myapp/${var.environment}"
}

resource "aws_ssm_parameter" "config" {
  for_each = var.app_config # keyed by name, not position

  name  = "${local.prefix}/${each.key}"
  type  = "String"
  value = each.value
}

# This resource used to be called "settings": rename it without recreating
moved {
  from = aws_ssm_parameter.settings
  to   = aws_ssm_parameter.config
}

output "parameter_names" {
  value = [for p in aws_ssm_parameter.config : p.name]
}
```

## 9. Practical Exercises

Start with the [Module 2 Exercises](./exercises.md) - Practice what you've learned. Then try these scenario challenges:

1. **Index shift drill:** Create three `terraform_data` resources with `count` from a list of names, then remove the first name and read the plan. Convert to `for_each` and write the `moved` blocks that migrate each index to its key with no changes.
2. **Precedence detective:** Set the same variable in a default, `TF_VAR_`, `terraform.tfvars`, an `*.auto.tfvars` file, and `-var`. Predict the value before each `terraform plan`, then remove sources one at a time.
3. **Drift hunt:** Apply a tagged S3 bucket, change a tag in the console, and run `terraform plan -refresh-only`. Decide whether to accept the drift into state or revert it with a normal apply.
4. **Controlled upgrade:** In a lab directory, inspect `.terraform.lock.hcl`, run `terraform init -upgrade`, and compare the lock file diff. Write down what you would check before merging that change.
5. **Adopt and protect:** Import a console-created bucket with an `import` block, add `prevent_destroy`, and confirm that `terraform destroy` is refused.

## 10. System Design Interview Questions

<details>
<summary><strong>Q1. What is stored in Terraform state, and why is the state file sensitive?</strong></summary>

State maps each resource address to a real object ID and stores the last known attributes of every managed resource and data source, plus outputs, provider addresses, and metadata such as the serial and lineage. Attributes are stored in plain text, so database passwords, generated keys, and `sensitive` outputs all appear in state. A strong answer covers controls: remote backend with encryption at rest, least-privilege IAM on the bucket, versioning for recovery, locking to prevent concurrent writes, and never committing state to Git.

</details>

<details>
<summary><strong>Q2. How does Terraform detect drift, and what can you do about it?</strong></summary>

During plan, Terraform refreshes: it asks the provider to read each object recorded in state and compares the result with the stored attributes. Differences are drift. The plan then diffs your configuration against the refreshed values, so drift on a managed argument shows up as a change that reverts it. `terraform plan -refresh-only` shows only drift and lets you accept it into state. Strong candidates mention that Terraform only sees attributes it manages, that `ignore_changes` is for attributes intentionally owned elsewhere, and that scheduled plans in CI are a cheap drift detector.

</details>

<details>
<summary><strong>Q3. When do you choose count, and when for_each?</strong></summary>

`count` addresses instances by position, so it suits identical copies and conditional creation (`count = var.enabled ? 1 : 0`). `for_each` addresses instances by key, so adding or removing one item never renumbers the others, and each instance can have different settings. The trade-off is that `for_each` keys must be known at plan time and cannot come from values computed during apply. Mention the index-shift failure mode and that switching an existing resource from `count` to `for_each` needs `moved` blocks to avoid recreation.

</details>

<details>
<summary><strong>Q4. How do you rename a resource or move it into a module without recreating it?</strong></summary>

Add a `moved` block with the old and new addresses. Terraform updates the address in state during the next apply and the plan shows no infrastructure changes. Compared with `terraform state mv`, a `moved` block is code: it is reviewed, it applies to every workspace and environment that uses the configuration, and it can stay in a shared module so consumers upgrade safely. Strong answers mention removing old `moved` blocks only after every state has applied them.

</details>

<details>
<summary><strong>Q5. What is .terraform.lock.hcl for, and should it be committed?</strong></summary>

The dependency lock file records the exact provider version selected by `terraform init` and the checksums of the packages for each platform. Version constraints say what is allowed; the lock file says what is used. Commit it, so laptops and CI install identical, verified providers. Upgrades happen with `terraform init -upgrade`, which produces a reviewable diff. If CI runs on a different OS than developers, add platform hashes with `terraform providers lock -platform=...`.

</details>

<details>
<summary><strong>Q6. What is the difference between a data source and terraform_remote_state for sharing information between stacks?</strong></summary>

A data source asks the provider API for a real resource, so it works no matter who created the resource. `terraform_remote_state` reads another stack's outputs directly from its state file, which requires read access to that whole state, including any secrets in it, and couples the consumer to the producer's backend layout. Many teams prefer publishing values to SSM Parameter Store or using tag-based data source lookups as an explicit contract between teams.

</details>

<details>
<summary><strong>Q7. A teammate added depends_on to almost every resource. What is your review feedback?</strong></summary>

Terraform builds its dependency graph from references, so most `depends_on` entries are redundant. Extra edges serialize work that could run in parallel and can make data sources defer reads until apply, producing noisier plans. `depends_on` is for hidden dependencies only, such as an IAM policy that must exist before an application on an instance calls AWS. The better fix is usually to reference an attribute so the dependency is visible in the data flow.

</details>

<details>
<summary><strong>Q8. How do you bring 40 console-created resources under Terraform safely?</strong></summary>

Write `import` blocks with the target address and real ID for each resource, then run `terraform plan -generate-config-out=generated.tf` to get starting configuration. Clean up the generated code (variables, references, remove computed or conflicting arguments) until the plan shows only imports and no updates or replacements. Apply in small batches per stack, add `prevent_destroy` on stateful resources, and keep the import blocks in a pull request so the adoption is reviewed.

</details>

<details>
<summary><strong>Q9. Design a safe AWS provider major-version upgrade across 50 Terraform stacks.</strong></summary>

Every stack should already use `~>` constraints and a committed lock file, so nothing upgrades by accident. Read the upgrade guide, then raise the constraint and run `terraform init -upgrade` in a canary stack (dev or a low-risk service). Automate the rest: a bot or script opens one pull request per stack, CI runs `terraform plan` and fails on any replacement or destroy, and humans review only stacks with non-empty plans. Roll out by environment (dev, staging, prod) with a pause between waves and a rollback path (revert the constraint and lock file). Strong answers mention tracking progress centrally and fixing deprecations before the major bump.

</details>

## 11. Official References and Further Reading

- [State](https://developer.hashicorp.com/terraform/language/state) - purpose of state, remote state, locking, and sensitive data
- [Input Variables](https://developer.hashicorp.com/terraform/language/values/variables) - types, validation, sensitive variables, and definition precedence
- [Output Values](https://developer.hashicorp.com/terraform/language/values/outputs) - declaring outputs and sensitive outputs
- [Local Values](https://developer.hashicorp.com/terraform/language/values/locals) - when and how to use locals
- [Data Sources](https://developer.hashicorp.com/terraform/language/data-sources) - reading external information during plan
- [Provider Requirements](https://developer.hashicorp.com/terraform/language/providers/requirements) - `required_providers`, sources, and version constraints
- [Dependency Lock File](https://developer.hashicorp.com/terraform/language/files/dependency-lock) - how `.terraform.lock.hcl` works
- [The count Meta-Argument](https://developer.hashicorp.com/terraform/language/meta-arguments/count) - creating instances by index
- [The for_each Meta-Argument](https://developer.hashicorp.com/terraform/language/meta-arguments/for_each) - creating instances by key
- [The depends_on Meta-Argument](https://developer.hashicorp.com/terraform/language/meta-arguments/depends_on) - explicit dependencies
- [The lifecycle Meta-Argument](https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle) - `create_before_destroy`, `prevent_destroy`, `ignore_changes`
- [Refactoring with moved blocks](https://developer.hashicorp.com/terraform/language/modules/develop/refactoring) - renaming and moving resources without recreation
- [Import](https://developer.hashicorp.com/terraform/language/import) - `import` blocks and configuration generation
- [Supported Versions](../resources/versions.md) - the Terraform and provider versions this course targets

## Next Steps

Once you've completed all lessons and exercises in this module, move on to [Module 3: Intermediate Concepts](../03-intermediate/README.md).
