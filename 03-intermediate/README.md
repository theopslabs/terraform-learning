# Module 3: Intermediate Concepts

**Duration:** ~7-8 hours | **Level:** Intermediate | **Prerequisites:** Modules 1 & 2 completed

## 1. Overview and Learning Objectives

This module is where Terraform stops being a single-person tool and becomes a team platform. You will package infrastructure into reusable **modules**, separate environments with **workspaces** (and learn when not to), compute values with **functions and expressions**, inspect and repair state with the **CLI**, and move state into a shared **remote backend** with locking. These are the skills that decide whether a Terraform codebase scales to many engineers and environments or collapses into copy-paste and state conflicts.

### Visual Workflow Connection

This module scales the workflow. **Modules** package reusable sections of the graph, **workspaces** separate state, **functions** compute values, the **CLI** inspects and repairs state, and **remote backends** move the state box to shared storage with locking.

**Diagram focus:** a larger, modular dependency graph and a remote state box that a team can share safely.

See the [Visual Workflow Guide](../resources/visual-workflow-guide.md#module-3-intermediate) for the diagram-first explanation and the Module 3 walkthrough.

### Learning Objectives

By the end of this module, you will be able to:

- Create and use Terraform modules for reusable infrastructure
- Structure modules following best practices
- Design a module interface (inputs, outputs, validation) that callers cannot misuse
- Use workspaces to manage multiple environments, and explain when separate directories are the better choice
- Use Terraform's built-in functions (string, numeric, collection, etc.)
- Write complex expressions with conditionals and for loops
- Use advanced CLI commands like `import`, `taint`/`replace`, `graph`
- Configure a remote S3 backend with state locking (`use_lockfile`, the current recommendation)
- Understand backend configuration and partial configuration
- Migrate local state to a remote backend with `terraform init -migrate-state`
- Refactor a flat root into a modular architecture and migrate state without destroying resources

## 2. Core Concepts and Architecture

**Root and child modules.** Every Terraform directory is a module. The directory you run `terraform` in is the *root module*; anything it calls with a `module` block is a *child module*. Child modules receive values through `variable` blocks and return values through `output` blocks, so the root module becomes a composition layer that wires modules together. See [Lesson 1: Modules](./01-modules/README.md).

**Module sources and versioning.** A module's `source` can be a local path, the Terraform Registry, a git repository, or an S3 bucket. Local paths are always read from disk; remote sources are downloaded during `terraform init` and should be pinned (`version` for registry modules, `?ref=` tags for git) so a change upstream cannot silently change your plan. See [Lesson 1: Modules](./01-modules/README.md#module-types).

**Module composition.** Small, focused modules (network, compute, data) are composed in the root module by passing one module's outputs into another's inputs. This keeps the dependency graph explicit and lets each module be tested and reused on its own. See [Lesson 1: Module Composition](./01-modules/README.md#module-composition).

**Flat roots versus modular architecture.** A flat root keeps every resource at the top level in one state. It is fine for a small experiment but fails at scale through slow plans, a large blast radius, weak ownership, and copy-pasted environments. The fix is a thin root module that composes focused child modules, with separate stacks only where lifecycle or ownership requires its own state. Extracting modules changes resource addresses, so plan the refactor with `moved` blocks and migrate state deliberately. See [Lesson 6: Flat Roots, Modules, and State Migration](./06-flat-root-module-architecture/README.md).

**Workspaces.** A workspace is a named state file for the same configuration and backend. `terraform.workspace` lets the configuration vary by workspace, for example instance size per environment. Workspaces isolate *state*, not *code, credentials, or backend*, which is why many teams prefer separate directories for production. See [Lesson 2: Workspaces](./02-workspaces/README.md).

**Functions and expressions.** Terraform has no user-defined functions, but its built-in library (string, collection, numeric, encoding, filesystem, date/time, IP network, type conversion) plus conditionals, `for` expressions, and splat operators cover most data shaping. `terraform console` is the fastest way to test them. See [Lesson 3: Functions and Expressions](./03-functions-and-expressions/README.md).

**The CLI as a state tool.** Beyond `plan` and `apply`, the CLI formats and validates code, renders the graph, imports existing resources, forces replacement with `apply -replace`, and edits state with `terraform state` subcommands. These commands are how you repair drift and refactor safely. See [Lesson 4: Terraform CLI Deep Dive](./04-terraform-cli-deep-dive/README.md).

**Remote state and locking.** A backend decides where state lives. Remote backends such as S3 give the team one source of truth, versioned history, and encryption at rest. Locking prevents two runs from writing the same state at once. With Terraform 1.10+, the S3 backend can lock natively with `use_lockfile = true`, which is the approach used in this course's lesson and lab; the older DynamoDB lock table (`dynamodb_table`) still appears in many existing codebases but is deprecated. See [Lesson 5: Remote State & Backends](./05-remote-state-and-backends/README.md) and [Supported Versions](../resources/versions.md).

**Partial backend configuration.** Backend blocks cannot use variables, so environment-specific values (bucket, key, region) are supplied at `terraform init` time with `-backend-config` files or flags. This keeps one codebase usable across accounts and environments. See [Lesson 5: Partial Backend Configuration](./05-remote-state-and-backends/README.md#partial-backend-configuration).

## 3. Architecture Diagrams

Look at how values flow: the root module passes inputs down to child modules, and outputs from one module become inputs to the next.

```mermaid
flowchart TB
    ROOT["Root module (envs/prod)"]
    NET["module.network"]
    COMP["module.compute"]
    DATA["module.data"]

    ROOT -->|"cidr_block, azs"| NET
    NET -->|"vpc_id, private_subnet_ids"| COMP
    NET -->|"vpc_id, private_subnet_ids"| DATA
    ROOT -->|"instance_type"| COMP
    ROOT -->|"db_instance_class"| DATA
    COMP -->|"app_security_group_id"| DATA
    COMP -->|"alb_dns_name"| OUT["Root outputs"]
    DATA -->|"db_endpoint"| OUT
```

Follow the lock: no state is read or written until the lock is held, and the lock is always released at the end, even when apply fails.

```mermaid
sequenceDiagram
    participant U as Engineer
    participant TF as Terraform CLI
    participant S3 as S3 state bucket
    participant AWS as AWS APIs

    U->>TF: terraform apply
    TF->>S3: Create lock object (key.tflock), conditional write
    S3-->>TF: Lock acquired
    TF->>S3: Read terraform.tfstate
    S3-->>TF: Current state
    TF->>AWS: Refresh and compute plan
    U->>TF: Approve plan
    TF->>AWS: Create, update, delete resources
    AWS-->>TF: Results
    TF->>S3: Write new state (new object version)
    TF->>S3: Delete lock object
    S3-->>TF: Lock released
    TF-->>U: Apply complete
```

Compare the two layouts: workspaces share one directory and backend with many state files, while directory-per-environment gives each environment its own code entry point and backend settings.

```mermaid
flowchart LR
    subgraph WS["Workspaces: one config, many states"]
        CFG["main.tf + terraform.workspace"]
        CFG --> SD["env:/dev/app.tfstate"]
        CFG --> SS["env:/staging/app.tfstate"]
        CFG --> SP["env:/prod/app.tfstate"]
    end

    subgraph DIRS["Directory per environment"]
        MOD["modules/app"]
        DEV["envs/dev"] --> MOD
        STG["envs/staging"] --> MOD
        PRD["envs/prod"] --> MOD
        DEV --> DS["dev bucket: app.tfstate"]
        STG --> STS["staging bucket: app.tfstate"]
        PRD --> PS["prod bucket: app.tfstate"]
    end
```

## 4. Real-World Engineering Scenarios

### Two engineers apply at the same time

- **Situation:** Two engineers working on the same stack both run `terraform apply` within a minute of each other.
- **What goes wrong:** With local state or a backend without locking, both read the same starting state and the second write overwrites the first. Resources created by the first run are now unmanaged, or state no longer matches reality.
- **Terraform answer:** Use a remote backend with locking. With S3 and `use_lockfile = true`, the second run fails with `Error acquiring the state lock` and waits or exits. Only use `terraform force-unlock` after confirming no run is active. See [Lesson 5](./05-remote-state-and-backends/README.md) and [labs/m03-remote-backend](../labs/m03-remote-backend/).

### Copy-pasted config across three environments

- **Situation:** Dev, staging, and prod were created by copying the same `.tf` files into three folders.
- **What goes wrong:** Over months, someone fixes encryption in prod only, adds a tag in dev only, and changes a security group in staging. Environments diverge, and "it worked in staging" stops meaning anything.
- **Terraform answer:** Extract the shared pattern into a module with validated inputs and secure defaults. Each environment becomes a short call with only the values that should differ. See [Lesson 1](./01-modules/README.md) and [labs/m03-local-module](../labs/m03-local-module/).

### A shared module change breaks consumers

- **Situation:** A platform team updates a shared VPC module, renaming an output and changing a default.
- **What goes wrong:** Every stack that references the module without a pinned version picks up the change on its next `terraform init -upgrade`, and plans suddenly fail or propose replacing resources.
- **Terraform answer:** Publish modules with semantic version tags (git tags or a registry) and pin consumers (`version = "~> 2.1"` or `?ref=v2.1.0`). Treat output renames and default changes as breaking (major version) and use `moved` blocks inside the module when resource addresses change.

### Applied to the wrong workspace

- **Situation:** A team uses workspaces for dev and prod. An engineer tests a change in dev, switches terminals, and runs `apply` without checking `terraform workspace show`.
- **What goes wrong:** The change lands in prod. Both workspaces share the same credentials and backend, so nothing stops it.
- **Terraform answer:** Use separate directories (and ideally separate AWS accounts and state buckets) for production. If you keep workspaces, show the workspace in your shell prompt, and add a guard such as a `precondition` that checks `terraform.workspace` against an expected account. See [Lesson 2: Workspaces vs Separate Directories](./02-workspaces/README.md#workspaces-vs-separate-directories).

### Migrating local state to S3

- **Situation:** A prototype was built with local state on a laptop and now needs to be shared with the team.
- **What goes wrong:** Someone copies `terraform.tfstate` into a bucket by hand, a teammate initializes against an empty key, and the plan proposes recreating everything.
- **Terraform answer:** Add a `backend "s3"` block and run `terraform init -migrate-state -backend-config=backend.hcl`. Terraform copies state to the backend; infrastructure is untouched. Confirm with `terraform plan` (expect no changes), then remove the local file. See [Lesson 5: State Migration](./05-remote-state-and-backends/README.md#state-migration).

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|
| Environment separation | Workspaces | Directory per environment | Environments are near-identical, short-lived (feature branches, demos), and share one account | Environments differ, live in different accounts, or production needs separate access controls and review |
| Multi-environment orchestration | Plain directories + modules | Terragrunt (or similar wrapper) | You have a handful of stacks and want zero extra tooling | You have many stacks with repeated backend/provider boilerplate and need dependency orchestration across them |
| Module source | Local path (`./modules/x`) | Registry or git with version tags | The module is used only inside one repository and evolves with it | Several repositories or teams consume it and need stable, versioned releases |
| Public vs private registry | Public Registry module | Private module (git, private registry) | A well-maintained community module fits your needs and policies | You must enforce company defaults (tagging, encryption, naming) or need to control the release cadence |
| Module granularity | Thin wrapper around one resource type | Larger opinionated module (e.g., full "service") | You need to enforce defaults on one resource type (e.g., S3 bucket with encryption) | You want teams to get a complete, reviewed pattern with few inputs |
| Backend configuration | Fully hard-coded in `backend` block | Partial config via `-backend-config` | Single environment, single account, learning setups | One codebase is deployed to several accounts or environments, or CI injects backend values |
| Locking for S3 | `use_lockfile = true` | DynamoDB table (legacy) | New projects on Terraform 1.10+ | Existing stacks not yet migrated, or tooling that still requires the table |

## 6. Technology Comparisons

### State backends

| Backend | Locking | Team sharing | History and recovery | Operational cost | Typical use |
|---------|---------|--------------|----------------------|------------------|-------------|
| Local (`terraform.tfstate`) | Local file lock only | No | None unless you back it up | None | Learning, throwaway experiments |
| S3 with `use_lockfile` | Native S3 lock object | Yes, via IAM | S3 versioning | Very low; one bucket | AWS teams self-managing state |
| S3 with DynamoDB (legacy) | DynamoDB item | Yes, via IAM | S3 versioning | Bucket plus table | Older stacks being migrated |
| HCP Terraform | Built in | Yes, with RBAC | Built-in state versions and run history | Subscription per resource/user tier | Teams wanting managed runs, policy, and UI |
| Others (`azurerm`, `gcs`, `pg`, `consul`, `http`) | Varies by backend | Yes | Varies | Varies | Teams standardized on another cloud or platform |

### Module sources

| Source | Example `source` | Versioning | Downloaded at init | Best for |
|--------|------------------|------------|--------------------|----------|
| Local path | `./modules/s3_bucket` | Same commit as caller | No (read in place) | Modules owned by the same repo |
| Terraform Registry | `terraform-aws-modules/vpc/aws` + `version` | `version` constraint | Yes | Public, widely used modules |
| Git | `git::https://github.com/org/modules.git//vpc?ref=v1.4.0` | Tags or commits via `ref` | Yes | Private modules without a registry |
| S3 | `s3::https://s3.amazonaws.com/bucket/vpc.zip` | Object key or versioned path | Yes | Air-gapped or AWS-only distribution |

### Key function categories

| Category | Examples | Typical use |
|----------|----------|-------------|
| String | `format`, `join`, `split`, `lower`, `replace` | Naming conventions, building ARNs |
| Collection | `merge`, `lookup`, `length`, `flatten`, `keys`, `toset` | Merging tags, feeding `for_each` |
| Numeric | `min`, `max`, `ceil`, `floor` | Sizing, capacity math |
| IP network | `cidrsubnet`, `cidrhost` | Subnet layout from one VPC CIDR |
| Encoding | `jsonencode`, `yamldecode`, `base64encode` | IAM policies, user data |
| Filesystem | `file`, `templatefile`, `fileset` | Loading scripts and templates |
| Type conversion | `tostring`, `tonumber`, `try`, `can` | Defensive handling of optional inputs |
| Date/time | `timestamp`, `formatdate` | Tags and labels (beware perpetual diffs) |

## 7. Best Practices and Anti-patterns

### Best Practices

- Give every module a `README.md`, `variables.tf` with descriptions and types, and `outputs.tf`, because the interface is the contract callers rely on.
- Validate inputs inside the module (`validation` blocks), because every caller then gets the same guardrails.
- Keep `provider` blocks out of child modules, because modules should inherit the caller's provider configuration.
- Pin remote module versions and provider versions, because unpinned dependencies change plans without code changes.
- Store state remotely with versioning, encryption, public access blocked, and `use_lockfile = true`, because state is both shared and sensitive.
- Use partial backend configuration for environment values, because it keeps one codebase deployable to many accounts.
- Prefer `terraform apply -replace` over `terraform taint`, because it shows the replacement in a reviewable plan.
- Test expressions in `terraform console` before using them in code, because it is faster than plan/apply cycles.
- Split state by blast radius (environment, then layer such as network/data/app), because one bad apply should not touch everything.

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|
| Copy-pasting `.tf` files between environments | Environments drift and fixes are applied unevenly | Extract a module and call it from each environment |
| Unpinned git or registry modules | Upstream changes break plans unexpectedly | Pin with `version` or `?ref=vX.Y.Z` |
| One giant state for everything | Slow plans, huge blast radius, frequent lock contention | Split state by environment and layer |
| Workspaces for prod and dev in one account | Easy to apply to the wrong environment | Separate directories, accounts, and backends for prod |
| Committing `terraform.tfstate` to git | Leaks secrets and causes merge conflicts | Remote backend with encryption and access control |
| `force-unlock` as a reflex | Can let two runs write state concurrently | Confirm no run is active first |
| Hand-editing state JSON | Easy to corrupt serials and lineage | Use `terraform state mv`, `rm`, `import`, or `moved`/`removed` blocks |
| "God modules" with 80 inputs | Hard to understand, test, and upgrade | Compose smaller modules with focused interfaces |

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|
| 1 | [Modules](./01-modules/README.md) | What are modules, module structure, local modules, inputs/outputs, module composition | 90 min |
| 2 | [Workspaces](./02-workspaces/README.md) | Workspace concepts, default workspace, creating/switching workspaces, workspace in configuration | 60 min |
| 3 | [Functions and Expressions](./03-functions-and-expressions/README.md) | Built-in functions, string/numeric/collection functions, conditionals, for expressions, splat operator | 90 min |
| 4 | [Terraform CLI Deep Dive](./04-terraform-cli-deep-dive/README.md) | terraform import, replace/taint, validate/fmt, graph, console, state advanced commands | 60 min |
| 5 | [Remote State & Backends](./05-remote-state-and-backends/README.md) | Backend types, S3 backend, native state locking, partial backend config, state migration | 90 min |
| 6 | [Flat Roots, Modules & State Migration](./06-flat-root-module-architecture/README.md) | Flat root symptoms, module boundaries, zero-destroy extraction, backend and cross-state migration | 90 min |

### Labs

| Lab | What you build | AWS cost |
|-----|----------------|----------|
| [m03-local-module](../labs/m03-local-module/) | Reusable S3 module used by two environments | ≈ $0 |
| [m03-remote-backend](../labs/m03-remote-backend/) | Hardened S3 backend with native locking (`use_lockfile`) and partial configuration | < $0.10/day |

Both the lesson and the remote backend lab use `use_lockfile = true` instead of a DynamoDB table. See the [labs index](../labs/README.md) for setup and cleanup guidance.

### Quick Example

A root module calling a local module, with an S3 backend whose environment values are supplied at init time:

```hcl
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial configuration: bucket, key, and region come from backend.hcl
  backend "s3" {}
}

module "app_bucket" {
  source = "./modules/s3_bucket"

  bucket_prefix = "terraform-learning"
  project_name  = "terraform-learning"
  environment   = terraform.workspace == "default" ? "dev" : terraform.workspace
  extra_tags    = { Team = "platform" }
}

output "app_bucket_name" {
  value = module.app_bucket.bucket_name
}
```

```hcl
# backend.hcl
bucket       = "my-terraform-state-bucket"
key          = "app/terraform.tfstate"
region       = "us-east-1"
use_lockfile = true
encrypt      = true
```

```bash
terraform init -backend-config=backend.hcl
terraform plan
```

## 9. Practical Exercises

Work through the [Module 3 Exercises](./exercises.md) first. They cover modules, workspaces, functions, CLI commands, and remote state.

Then try these scenario challenges:

1. **Refactor into modules without destroying anything.** Take a flat configuration with a VPC and two subnets, move the resources into `modules/network`, and use `moved` blocks so `terraform plan` shows zero changes. See [Lesson 6](./06-flat-root-module-architecture/README.md) for the full sequence.
2. **Version a shared module.** Push a module to a git repository, tag `v1.0.0`, consume it with `?ref=v1.0.0`, then make a breaking change in `v2.0.0` and observe that the consumer is unaffected until you change the ref.
3. **Prove locking works.** With the remote backend lab running, start `terraform apply` in one terminal and leave it at the approval prompt. Run `terraform plan` in a second terminal and record the lock error and lock ID.
4. **Migrate and roll back.** Apply a small configuration with local state, migrate it to S3 with `terraform init -migrate-state`, confirm a no-change plan, then use S3 object versioning to identify the previous state version.
5. **Design a layout.** Sketch the directory and state-key layout for three environments and three layers (network, data, app). Explain which outputs cross layer boundaries and how they are read.

## 10. System Design Interview Questions

<details>
<summary><strong>Q1. What is the difference between a root module and a child module, and how do they exchange data?</strong></summary>

The root module is the working directory where you run Terraform; child modules are called with `module` blocks. Data flows in through input variables and out through outputs, referenced as `module.<name>.<output>`. Child modules cannot read the caller's variables or resources directly, which is what makes them reusable. A strong answer also mentions that child modules should not configure providers; they inherit them (or receive them via `providers = {}` for aliases).

</details>

<details>
<summary><strong>Q2. How does state locking work with the S3 backend, and what happens if a run crashes?</strong></summary>

Before reading state, Terraform acquires a lock. With `use_lockfile = true` (Terraform 1.10+), it writes a `.tflock` object next to the state key using an S3 conditional write, so only one writer can create it. Terraform then reads state, plans, applies, writes the new state, and deletes the lock. If a run crashes, the lock remains and other runs fail with `Error acquiring the state lock`. The fix is to confirm no run is active (check CI and teammates) and then run `terraform force-unlock <LOCK_ID>`. Older setups used a DynamoDB table for the lock; that approach is legacy and new projects should use the native lock file.

</details>

<details>
<summary><strong>Q3. How would you design the interface of a reusable module?</strong></summary>

Expose the smallest set of inputs that callers genuinely need to vary, with types, descriptions, sensible secure defaults, and `validation` blocks. Use object types for related settings rather than dozens of flat variables. Return focused outputs (IDs, ARNs, names) instead of whole resource objects, so internals can change without breaking callers. Document the interface in a README, version the module semantically, and treat renamed inputs/outputs or changed defaults as breaking. Keep provider configuration out of the module.

</details>

<details>
<summary><strong>Q4. When are workspaces the wrong tool for managing environments?</strong></summary>

Workspaces share one configuration, one backend, and the same credentials; they only separate state. That is wrong when environments need different AWS accounts, different access controls, different backend settings, or meaningfully different resources. It is also risky because the active workspace is invisible state on a laptop, so applying to prod by mistake is easy. Workspaces fit short-lived, near-identical copies such as feature-branch or test environments. For long-lived dev/staging/prod, prefer separate directories (or Terragrunt) calling shared modules, ideally in separate accounts.

</details>

<details>
<summary><strong>Q5. How do you safely migrate a team from local state to an S3 backend?</strong></summary>

Bootstrap a state bucket (versioning, encryption, public access block, restricted IAM) in a separate configuration. Add a `backend "s3"` block, ideally with partial configuration, and run `terraform init -migrate-state -backend-config=backend.hcl`. Freeze changes during the migration, confirm `terraform plan` shows no changes afterwards, then delete or archive the local state file and stop committing it. Migration copies state only; it never changes infrastructure.

</details>

<details>
<summary><strong>Q6. How do you share outputs between separate stacks, for example network and application?</strong></summary>

Three common options. `terraform_remote_state` reads another stack's outputs directly; it is simple but couples stacks tightly and requires read access to the whole state file, which may contain secrets. Publishing values to SSM Parameter Store (or a similar store) from the producer and reading them in the consumer decouples the stacks, works across tools, and allows fine-grained IAM. Data sources that look up resources by tag or name (for example `aws_vpc` filtered by tags) avoid any explicit contract but depend on naming conventions. Strong candidates prefer SSM or data sources for cross-team boundaries and reserve `terraform_remote_state` for tightly owned stacks.

</details>

<details>
<summary><strong>Q7. A shared module is used by 30 stacks. How do you roll out a breaking change?</strong></summary>

Release it as a new major version with a changelog and upgrade notes, keeping the old version available. Use `moved` blocks inside the module where resource addresses change, so consumers do not see replacements. Consumers stay pinned and upgrade on their own schedule; the platform team tests the new version against representative consumers in CI first. Track adoption and deprecate the old major version with a date, rather than forcing a simultaneous upgrade.

</details>

<details>
<summary><strong>Q8. Design a state layout for 10 teams sharing AWS. How do you limit blast radius?</strong></summary>

Split state along ownership and change frequency: per account or environment first, then per team, then per layer (network, shared data, application). Each stack has its own state key and its own lock, so one team's apply cannot touch another's resources and lock contention stays local. Use separate state buckets or at least IAM policies scoped to key prefixes so teams can only write their own state. Shared foundations (VPC, DNS, IAM baselines) live in platform-owned stacks and publish outputs through SSM or data sources. Run applies through CI with per-stack roles, and keep each state small enough that plans are fast and reviews are meaningful.

</details>

<details>
<summary><strong>Q9. Why can't backend blocks use variables, and how do you handle multiple environments?</strong></summary>

The backend is initialized before Terraform evaluates variables, because Terraform needs the backend to load state. So backend values must be literals or supplied at `terraform init` time. Partial configuration solves this: leave environment-specific settings out of the `backend` block and pass them with `-backend-config=env/prod.hcl` or `-backend-config="key=..."`. CI selects the right file per environment, and `terraform init -reconfigure` switches backends explicitly.

</details>

## 11. Official References and Further Reading

- [Modules overview](https://developer.hashicorp.com/terraform/language/modules) - module structure, calling modules, and sources
- [Module sources](https://developer.hashicorp.com/terraform/language/modules/sources) - local, registry, git, S3, and other source types
- [Workspaces](https://developer.hashicorp.com/terraform/language/state/workspaces) - how workspaces work and when to use them
- [Built-in functions](https://developer.hashicorp.com/terraform/language/functions) - full function reference by category
- [Expressions](https://developer.hashicorp.com/terraform/language/expressions) - conditionals, `for` expressions, splat operators
- [CLI commands](https://developer.hashicorp.com/terraform/cli/commands) - reference for every Terraform command
- [S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3) - configuration, `use_lockfile`, IAM permissions
- [Backend configuration](https://developer.hashicorp.com/terraform/language/backend) - partial configuration and changing backends
- [Terraform Registry](https://registry.terraform.io/) - public modules and providers
- [Supported Versions](../resources/versions.md) - versions this course is tested against

## Next Steps

Once you've completed all lessons and exercises in this module, move on to [Module 4: AWS-Specific Deep Dive](../04-aws-deep-dive/README.md).
