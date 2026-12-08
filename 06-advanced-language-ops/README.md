# Module 6: Advanced Language & Operations

**Duration:** ~9-11 hours | **Level:** Advanced | **Prerequisites:** Modules 1-5 completed

## 1. Overview and Learning Objectives

Modules 1-5 taught you to build and ship infrastructure. This module is about **running it for years**: proving that inputs and results are correct, changing large codebases without destroying anything, getting out of trouble when state goes wrong, noticing when reality drifts away from code, keeping secrets out of state, designing modules other teams can depend on, and keeping plans fast as everything grows.

These are the skills that separate someone who can write Terraform from someone a team trusts to own it in production.

### Visual Workflow Connection

Every lesson in this module hardens one edge of the same Write → Init → Plan → Apply → Destroy loop:

- **Custom conditions** add guard rails inside Plan and Apply
- **Refactoring** and **state recovery** change the state box without touching real infrastructure
- **Drift detection** runs Plan on a schedule to compare state with reality
- **Ephemeral values** keep secrets out of the state box entirely
- **Module design** and **performance** keep the loop usable as the number of states grows

See the [Visual Workflow Guide](../resources/visual-workflow-guide.md) for the base diagram this module builds on.

### Learning Objectives

By the end of this module, you will be able to:

- Enforce contracts with variable validation, preconditions, postconditions, and `check` blocks
- Refactor large configurations with `moved`, `removed`, and `import` blocks while planning zero destroys
- Back up, inspect, repair, and restore state, and choose the right recovery path for a broken state
- Detect drift on a schedule and decide whether to revert, accept, ignore, or import a change
- Keep secrets out of state with ephemeral values and write-only arguments
- Design, version, test, and document reusable modules with stable interfaces
- Diagnose slow plans and split state by lifecycle, ownership, and blast radius

## 2. Core Concepts and Architecture

**Contracts, not comments.** Terraform has four kinds of condition: variable `validation`, `precondition`, `postcondition`, and `check` blocks. The first three stop a run with an error, while a `check` only warns, which makes it the right tool for continuous health assertions. Conditions turn assumptions ("this AMI is x86", "the certificate has not expired") into code that fails early with a clear message. See [Lesson 1: Custom Conditions](./01-custom-conditions/README.md#the-four-kinds-of-condition).

**State is an address book.** Terraform links each resource address (such as `aws_instance.web["api"]`) to a real object ID. Renaming an address without telling Terraform looks like "destroy the old one and create a new one". `moved`, `removed`, and `import` blocks change the address book through code review, so refactors are planned, visible, and repeatable. See [Lesson 2: Refactoring at Scale](./02-refactoring-at-scale/README.md).

**Declarative first, surgery last.** `terraform state mv/rm/push` edit state directly with no plan and no review. They are emergency tools. The rule is: back up first (`terraform state pull > backup.tfstate`), prefer a block in code, and only then reach for the CLI. See [Lesson 3: State Surgery & Disaster Recovery](./03-state-surgery-and-recovery/README.md#when-is-state-surgery-justified).

**Three versions of the truth.** Code says what *should* exist, state says what Terraform *last saw*, and the cloud says what *actually* exists. Drift is any gap between state and reality. `plan -refresh-only` shows that gap without proposing changes to infrastructure, and `-detailed-exitcode` turns it into a signal a pipeline can act on. See [Lesson 4: Drift Detection](./04-drift-detection/README.md#how-terraform-sees-drift).

**Values that never touch disk.** Ephemeral variables, outputs, and resources (Terraform 1.10+) exist only during a single run. Write-only arguments (1.11+), such as `password_wo` on `aws_db_instance`, accept them and are never stored in state or plan files. A `*_wo_version` argument tells Terraform when to send a new value. See [Lesson 5: Ephemeral Values](./05-ephemeral-values/README.md).

**A module is a public API.** Inputs, outputs, and supported provider versions are a contract with every consumer. Typed objects with `optional()` defaults, validation, semantic versioning, tests, and examples let a module change without breaking the teams that use it. See [Lesson 6: Module Design](./06-module-design/README.md#designing-the-input-interface).

**Blast radius is a design choice.** One giant state is slow to plan, risky to apply, and owned by everyone and no one. Splitting state by lifecycle (network, data, application) and ownership keeps plans fast and failures contained. See [Lesson 7: Performance & Large Codebases](./07-performance-and-scale/README.md#splitting-state).

## 3. Architecture Diagrams

When each kind of condition runs during a normal plan and apply. Notice that only `check` blocks never block the run:

```mermaid
sequenceDiagram
    participant U as Engineer
    participant TF as Terraform
    participant P as Provider
    U->>TF: terraform plan
    TF->>TF: Evaluate variable validation
    TF->>P: Read data sources
    TF->>TF: Data source postconditions
    TF->>TF: Resource preconditions
    TF->>TF: Check blocks (warn only)
    TF-->>U: Plan or error
    U->>TF: terraform apply
    TF->>P: Create or update resources
    TF->>TF: Resource postconditions on self
    TF->>TF: Check blocks again (warn only)
    TF-->>U: Apply complete or error
```

How to choose a tool when state and code no longer line up. Read it top to bottom and stop at the first "yes":

```mermaid
flowchart TD
    A["State and code disagree"] --> B{"Resource renamed or moved in code?"}
    B -- Yes --> C["moved block"]
    B -- No --> D{"Stop managing but keep the real object?"}
    D -- Yes --> E["removed block with destroy = false"]
    D -- No --> F{"Real object exists but not in state?"}
    F -- Yes --> G["import block"]
    F -- No --> H{"State file lost or corrupted?"}
    H -- Yes --> I["Restore an S3 object version or a state pull backup"]
    H -- No --> J{"Real object changed outside Terraform?"}
    J -- Yes --> K["Drift: revert, accept, ignore_changes, or import"]
    J -- No --> L["Back up, then terraform state mv or rm as a last resort"]
```

A scheduled drift-detection pipeline. The exit code from `plan -detailed-exitcode` decides what happens next:

```mermaid
flowchart LR
    S["Nightly schedule"] --> O["Assume role via OIDC"]
    O --> P["terraform plan -refresh-only -detailed-exitcode"]
    P --> X{"Exit code"}
    X -- "0" --> N["No drift: done"]
    X -- "1" --> E["Error: alert on-call"]
    X -- "2" --> D["Drift: open an issue with the plan"]
    D --> R["Engineer reviews and chooses: revert, accept, ignore, or import"]
```

## 4. Real-World Engineering Scenarios

### The renamed resource that almost deleted production

- **Situation:** A team renames `aws_db_instance.db` to `aws_db_instance.orders` to match a new naming standard.
- **What goes wrong:** The plan shows `1 to add, 1 to destroy`. A tired reviewer approves it and the database is replaced.
- **Terraform answer:** Add a `moved { from = aws_db_instance.db  to = aws_db_instance.orders }` block, and fail CI when a refactor plan destroys anything. See [Lesson 2: Safe Refactoring Checklist](./02-refactoring-at-scale/README.md#safe-refactoring-checklist).

### The 3 a.m. console fix

- **Situation:** During an incident, someone opens port 22 on a security group in the AWS console and forgets to close it.
- **What goes wrong:** Nobody notices for weeks. The next unrelated `apply` silently closes the port and breaks a debug workflow that came to depend on it.
- **Terraform answer:** A nightly `plan -refresh-only -detailed-exitcode` job opens an issue the morning after. The team then decides deliberately to revert or to codify the change. See [Lesson 4: Scheduled Drift Detection](./04-drift-detection/README.md#scheduled-drift-detection-in-github-actions).

### The state file that went missing

- **Situation:** A teammate runs `terraform state rm` on the wrong address, or a bad CI job writes corrupted state to S3.
- **What goes wrong:** Terraform no longer knows about live resources and plans to create duplicates.
- **Terraform answer:** Restore the previous S3 object version (versioning is on, as Module 3 required) or `import` the lost objects, then confirm with a plan that shows no changes. See [Lesson 3: Recovery Runbook](./03-state-surgery-and-recovery/README.md#recovery-runbook).

### The database password in the state file

- **Situation:** A security audit finds the RDS master password in plaintext in `terraform.tfstate`, which 40 engineers can read.
- **What goes wrong:** `sensitive = true` hid it from the CLI output, but not from the state file or saved plan files.
- **Terraform answer:** Generate it with `ephemeral "random_password"`, pass it through `password_wo`, and bump `password_wo_version` to rotate it, or let RDS manage it with `manage_master_user_password`. See [Lesson 5: Choosing an Approach](./05-ephemeral-values/README.md#choosing-an-approach).

### The module upgrade that broke ten teams

- **Situation:** The platform team adds a required `kms_key_arn` input to the shared bucket module and pushes to `main`.
- **What goes wrong:** Every consumer pinned to the branch breaks on their next plan.
- **Terraform answer:** Make new inputs `optional()` with safe defaults, release with semantic version tags, and pin consumers to `?ref=v1.2.0`. See [Lesson 6: Versioning Modules](./06-module-design/README.md#versioning-modules).

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|
| Guard rail | `precondition` / `postcondition` (blocks the run) | `check` block (warns only) | A wrong value would create broken or unsafe infrastructure | You want ongoing health signals that must not block unrelated changes |
| Refactor method | `moved` / `removed` / `import` blocks | `terraform state mv/rm` / `import` CLI | Almost always: the change is reviewed in a PR and works in every environment | Emergency fix on a single state, after a backup, when no code change is possible |
| Drift response | Revert to code (normal `apply`) | Accept into state (`apply -refresh-only`) and update code | The out-of-band change was a mistake | The change was correct and code should catch up |
| Field owned by another system | `lifecycle { ignore_changes = [...] }` | Remove the field from Terraform entirely | Terraform must create the field once, then something else owns it (ASG `desired_capacity`) | Terraform never needs to set the field |
| Secret handling | Ephemeral value + write-only argument | Service-managed secret (`manage_master_user_password`) | You need control of the value or the resource has no managed option | The service can generate and rotate the secret itself |
| Module input style | One typed object with `optional()` attributes | Many scalar variables | Settings belong together and grow over time | Two or three independent, required values |
| State layout | Few large states | Many small states by lifecycle and owner | Small team, few resources, fast plans | Plans are slow, many teams, or one bad apply must not reach everything |

## 6. Technology Comparisons

### Custom condition types

| Type | Where it lives | Can reference | On failure | Typical use |
|------|----------------|---------------|------------|-------------|
| `validation` | `variable` block | The variable, and other variables (1.9+) | Error before plan | Input format, allowed values, cross-variable rules |
| `precondition` | `lifecycle` of resource, data source, or output | Anything in scope | Error, object not changed | Assumptions about inputs or other resources |
| `postcondition` | `lifecycle` of resource or data source | `self` plus anything in scope | Error after the object is read or changed | Guarantees about the result |
| `check` | Top-level block | Anything, plus one scoped data source | Warning only | Ongoing health: endpoints respond, certificates valid |

### Ways to change state

| Tool | Reviewed in PR | Works across environments | Leaves a record in code | Risk |
|------|----------------|---------------------------|-------------------------|------|
| `moved` block | Yes | Yes | Yes | Low |
| `removed` block | Yes | Yes | Yes | Low |
| `import` block | Yes | Yes | Yes | Low |
| `terraform state mv` / `rm` | No | One state at a time | No | High |
| `terraform state push` | No | One state at a time | No | Very high; can roll state backwards |

### Secret handling options

| Approach | Value in state? | Value in plan file? | Rotation | Needs |
|----------|-----------------|---------------------|----------|-------|
| Variable or data source + normal argument | Yes | Yes | Manual | Nothing |
| Ephemeral resource + write-only argument | No | No | Bump `*_wo_version` | Terraform 1.11+, provider support |
| `manage_master_user_password` (RDS) | No (only the secret ARN) | No | Managed by AWS | RDS / Aurora |

### Drift detection tools

| Tool | Scope | Cost | Best for |
|------|-------|------|----------|
| Scheduled `plan -refresh-only` in CI | Everything Terraform manages | CI minutes | Any team; works with any backend |
| HCP Terraform health assessments | Workspaces in HCP Terraform | Depends on plan tier | Teams already on HCP Terraform |
| AWS Config rules | AWS resources, managed or not | Per rule evaluation | Compliance and resources outside Terraform |

## 7. Best Practices and Anti-patterns

### Best Practices

- Write error messages that say what is wrong **and** how to fix it, as a full sentence
- Use `check` blocks for things that can change after apply (certificates, endpoints)
- Run `terraform state pull > backup-$(date +%s).tfstate` before any state command
- Require every refactor PR to plan `0 to destroy`, and enforce it in CI
- Keep `moved` blocks in published modules for at least one major version
- Run drift detection on a schedule and route results to an owner, not a shared channel
- Prefer write-only arguments or service-managed secrets over `sensitive` alone
- Give modules a small required interface, secure defaults, examples, and `terraform test` coverage
- Split state by lifecycle and ownership before plans become painful, not after

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|
| Renaming resources without `moved` | Plans a destroy and recreate of live infrastructure | Add a `moved` block in the same commit |
| `terraform state rm` to "fix" a plan | Terraform forgets the object; it keeps running and costing money untracked | Use a `removed` block, or `import` it back |
| `state push -force` with an old backup | Rolls state backwards and hides newer resources | Restore the correct S3 object version and plan to verify |
| `ignore_changes = all` | Terraform can no longer fix anything on that resource | Ignore only the specific attributes another system owns |
| Accepting drift without updating code | The next normal apply reverts the "accepted" change | Update code in the same PR as `apply -refresh-only` |
| `sensitive = true` as the only secret protection | The value is still stored in state and plan files | Ephemeral values plus write-only arguments |
| Provider blocks inside reusable modules | Consumers cannot choose region or account; `count` / `for_each` on the module breaks | Pass providers in with the `providers` map |
| Routine `-target` to make plans faster | Partial applies leave state inconsistent with code | Split the state instead |

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|
| 1 | [Custom Conditions & Contracts](./01-custom-conditions/README.md) | Validation, cross-variable rules, preconditions, postconditions, `check` blocks, `expect_failures` | 90 min |
| 2 | [Refactoring at Scale](./02-refactoring-at-scale/README.md) | `moved`, `removed`, `import` with `for_each`, generated config, splitting and merging state | 90 min |
| 3 | [State Surgery & Disaster Recovery](./03-state-surgery-and-recovery/README.md) | State commands, `pull`/`push`, locks, recovery scenarios and runbook, protecting state | 90 min |
| 4 | [Drift Detection & Reconciliation](./04-drift-detection/README.md) | Refresh-only plans, `-detailed-exitcode`, scheduled detection, `ignore_changes`, prevention | 60 min |
| 5 | [Ephemeral Values & Write-only Arguments](./05-ephemeral-values/README.md) | Ephemeral variables, outputs, and resources; `*_wo` arguments; rotation; `ephemeralasnull` | 60 min |
| 6 | [Module Design for Reuse](./06-module-design/README.md) | Interfaces with `optional()`, provider passing, versioning, distribution, terraform-docs, tests | 90 min |
| 7 | [Performance & Large Codebases](./07-performance-and-scale/README.md) | Parallelism, refresh, `-target`, splitting state, plugin cache, `TF_LOG`, repo layout | 60 min |

### Labs

All Module 6 labs run locally with no AWS account and cost nothing.

| Lab | Lessons | What you practise | Cost |
|-----|---------|-------------------|------|
| [m06-custom-conditions](../labs/m06-custom-conditions/README.md) | 1 | Trigger each kind of condition, then prove them with `terraform test` | $0 |
| [m06-refactor-at-scale](../labs/m06-refactor-at-scale/README.md) | 2 | `count` → `for_each`, moving into a module, `removed`, all with zero destroys | $0 |
| [m06-state-recovery](../labs/m06-state-recovery/README.md) | 3-4 | Back up state, recover from `state rm`, detect and reconcile drift | $0 |

Lesson 5 continues in the paid [m05-secrets](../labs/m05-secrets/README.md) lab for the AWS part. Lessons 6 and 7 have self-contained, no-cost hands-on sections.

### Quick Example

A contract, a safe rename, and a secret that never reaches state, in one file:

```hcl
variable "environment" {
  type = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging, or prod."
  }
}

# The resource used to be called aws_db_instance.db
moved {
  from = aws_db_instance.db
  to   = aws_db_instance.orders
}

ephemeral "random_password" "db" {
  length  = 24
  special = false
}

resource "aws_db_instance" "orders" {
  identifier          = "orders-${var.environment}"
  engine              = "mysql"
  instance_class      = "db.t4g.micro"
  allocated_storage   = 20
  username            = "app"
  password_wo         = ephemeral.random_password.db.result
  password_wo_version = 1 # bump to rotate
  skip_final_snapshot = var.environment != "prod"

  lifecycle {
    postcondition {
      condition     = self.storage_encrypted || var.environment != "prod"
      error_message = "Production databases must have storage encryption enabled. Set storage_encrypted = true."
    }
  }
}
```

The `validation` rejects bad input before planning, `moved` renames without a replace, the password never reaches state, and the `postcondition` checks the result using `self`. With `storage_encrypted` unset, the postcondition fails for `prod`: fixing that is a quick first exercise.

## 9. Practical Exercises

Work through the [Module 6 Exercises](./exercises.md). They build on the three labs and lead into these scenario challenges:

1. **Zero-destroy migration:** Take the Module 4 VPC lab, convert its subnets from `count` to `for_each` keyed by AZ, and move them into a module. Your final plan must show `0 to destroy`.
2. **Incident drill:** With a partner, have one person break a state (delete it, `state rm` a resource, or push an old version) and the other recover it using only the Lesson 3 runbook. Time it.
3. **Drift bot:** Add a scheduled workflow to your Module 5 CI repo that runs `plan -refresh-only -detailed-exitcode` and opens a GitHub issue on exit code 2.
4. **Secret audit:** Search the state of the Module 4 RDS lab for the password (`terraform state pull | grep -i password`). Rework it so the search finds nothing.
5. **Publish a module:** Turn the Module 3 S3 module into a versioned module with `optional()` inputs, a `tests/` folder, an `examples/` folder, and a generated README. Release v1.0.0 and v1.1.0 without breaking the consumer.

## 10. System Design Interview Questions

<details>
<summary><strong>Q1. What is the difference between a precondition, a postcondition, and a check block?</strong></summary>

A precondition runs before Terraform creates or changes an object and blocks the run if an assumption is false. A postcondition runs after the object is read or changed, can reference `self`, and blocks the run if the result is wrong; the object is not rolled back. A `check` block is top-level, can use one scoped data source, and only produces a warning, so it is used for ongoing health assertions that should never stop an unrelated deployment. Strong answers mention that variable `validation` is a fourth kind and that `terraform test` can assert each one with `expect_failures`.

</details>

<details>
<summary><strong>Q2. You need to rename 200 resources across 30 environments. How do you do it safely?</strong></summary>

Use `moved` blocks in code rather than `terraform state mv`, because the same commit then works in every environment as it is deployed and is reviewed once. Generate the blocks with a script if there are many. Gate the PR in CI by checking the JSON plan for any `delete` action and failing if found. Roll out to dev first, confirm `0 to add, 0 to change, 0 to destroy`, then promote. Keep the `moved` blocks until every environment has applied them, and for published modules keep them across at least one major version.

</details>

<details>
<summary><strong>Q3. A teammate ran terraform state rm on a production database by mistake. Walk through the recovery.</strong></summary>

First, stop: freeze pipelines for that state so no one applies a plan that would create a duplicate. The database itself is untouched, only Terraform's record of it is gone. Options: add an `import` block with the database identifier and apply, which is reviewable and leaves the real resource alone; or restore the previous state version from S3 versioning. Then run `terraform plan` and confirm no changes. Afterwards, explain why direct state commands were possible: restrict `s3:PutObject` on the state bucket to the CI role and require state changes to go through code.

</details>

<details>
<summary><strong>Q4. How would you design drift detection for 150 Terraform stacks?</strong></summary>

Run a scheduled CI job that loops over stacks (or a matrix of jobs) and runs `terraform plan -refresh-only -detailed-exitcode` with a read-only role assumed via OIDC. Exit code 2 opens or updates one issue per stack, tagged with the owning team from a stacks catalog. Exit code 1 alerts the platform team. Stagger schedules to avoid API throttling, and cache providers. Pair detection with prevention: SCPs or IAM that limit console writes to break-glass roles, and a `ManagedBy = terraform` tag. Discuss HCP Terraform health assessments and AWS Config as alternatives or complements.

</details>

<details>
<summary><strong>Q5. Why is sensitive = true not enough to protect a secret, and what do you use instead?</strong></summary>

`sensitive` only redacts values in CLI output; the value is still written to the state file and saved plan files, which are often readable by many people and systems. Instead, generate or read the secret with an ephemeral resource (for example `ephemeral "random_password"` or `ephemeral "aws_secretsmanager_secret_version"`) and pass it to a write-only argument such as `password_wo`, with `password_wo_version` to control rotation. Where available, prefer service-managed secrets like RDS `manage_master_user_password`. State encryption and tight IAM on the state bucket remain necessary as defence in depth.

</details>

<details>
<summary><strong>Q6. What makes a Terraform module's interface good?</strong></summary>

Few required inputs, secure defaults, strong types with `optional()` attributes for grouped settings, validation with helpful messages, and outputs that expose IDs and ARNs consumers need without leaking internals. No provider blocks inside the module; accept providers through the `providers` map and declare `configuration_aliases` when needed. Specify minimum provider versions with `>=` in the module and leave pinning to root modules. Version with semantic tags, document with examples and generated docs, and protect behaviour with `terraform test`. Breaking changes ship in a new major version with `moved` blocks to keep consumers' state intact.

</details>

<details>
<summary><strong>Q7. Plans take 20 minutes. How do you investigate and fix it?</strong></summary>

Measure first: run with `TF_LOG=DEBUG` and `TF_LOG_PATH` to see where time goes (API calls, throttling retries, provider startup). Count resources per state. Quick wins: provider plugin cache in CI, a sensible `-parallelism`, and avoiding data sources that make slow API calls. The structural fix is to split the state by lifecycle and ownership (network, data, application, per team) and share values between stacks with data sources or SSM parameters. `-refresh=false` and `-target` are emergency tools, not routine speedups, because they hide drift and produce partial applies.

</details>

<details>
<summary><strong>Q8. When would you accept drift instead of reverting it?</strong></summary>

When the out-of-band change was correct and the code is what is wrong: for example, an emergency instance resize during an incident that the team decides to keep. Run `apply -refresh-only` to update state and, in the same PR, update the code so a normal plan shows no changes. If another system legitimately owns the field permanently (autoscaling capacity, tags added by a cost tool), use a narrow `ignore_changes` instead. Revert when the change was a mistake or violates policy. Always record the decision; silent acceptance is how drift becomes permanent.

</details>

<details>
<summary><strong>Q9. How do you split a monolith state into separate stacks without downtime?</strong></summary>

Plan the target layout first (for example network, data, app). For each resource moving out: add `removed` blocks with `lifecycle { destroy = false }` in the old configuration and `import` blocks (with `for_each` for many objects) in the new one, so nothing is destroyed. Apply the new stack's imports, confirm a clean plan, then apply the removal in the old stack. Replace direct references with data sources or SSM parameters. Back up both states first, keep CI gates that block destroys, and move one layer at a time.

</details>

## 11. Official References and Further Reading

- [Custom Conditions](https://developer.hashicorp.com/terraform/language/expressions/custom-conditions) - validation, preconditions, and postconditions
- [Checks](https://developer.hashicorp.com/terraform/language/checks) - `check` blocks and scoped data sources
- [Refactoring](https://developer.hashicorp.com/terraform/language/modules/develop/refactoring) - `moved` blocks
- [Removing Resources](https://developer.hashicorp.com/terraform/language/resources/syntax#removing-resources) - `removed` blocks
- [Import](https://developer.hashicorp.com/terraform/language/import) - `import` blocks and generating configuration
- [State Command](https://developer.hashicorp.com/terraform/cli/commands/state) - `list`, `show`, `mv`, `rm`, `pull`, `push`, `replace-provider`
- [terraform plan](https://developer.hashicorp.com/terraform/cli/commands/plan) - `-refresh-only`, `-detailed-exitcode`, `-parallelism`
- [Ephemeral Values](https://developer.hashicorp.com/terraform/language/manage-sensitive-data/ephemeral) - ephemeral resources, variables, outputs, and write-only arguments
- [Module Development](https://developer.hashicorp.com/terraform/language/modules/develop) - structure, providers in modules, publishing
- [Debugging Terraform](https://developer.hashicorp.com/terraform/internals/debugging) - `TF_LOG` and `TF_LOG_PATH`
- [CLI Configuration](https://developer.hashicorp.com/terraform/cli/config/config-file) - `plugin_cache_dir`
- [terraform-docs](https://terraform-docs.io/) - generate module documentation
- [Supported Versions](../resources/versions.md) - minimum Terraform version for each feature used in this module

## Next Steps

The language and operating discipline are in place. Continue to [Module 7: Professional AWS](../07-aws-professional/README.md), where the same loop runs across multiple accounts with deliberate IAM, serverless and container workloads, private origins, observability, and cost control.

- Complete the [Module 6 Exercises](./exercises.md)
- Revisit the [Capstone](../capstone/README.md) and add drift detection, write-only secrets, and a zero-destroy refactor
