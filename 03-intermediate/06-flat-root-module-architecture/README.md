# Lesson 6: Flat Roots, Modules, and State Migration

**Duration:** 90 minutes | **Level:** Intermediate | **Prerequisites:** [Lesson 1: Modules](../01-modules/README.md) and [Lesson 5: Remote State & Backends](../05-remote-state-and-backends/README.md)

## Table of Contents

- [What Is a Flat Root?](#what-is-a-flat-root)
- [Why Flat Roots Stop Scaling](#why-flat-roots-stop-scaling)
- [Target Architecture: Roots, Modules, and Stacks](#target-architecture-roots-modules-and-stacks)
- [Choosing Module Boundaries](#choosing-module-boundaries)
- [State Migration Is Part of the Refactor](#state-migration-is-part-of-the-refactor)
- [Refactoring a Flat Root Without Destroying Anything](#refactoring-a-flat-root-without-destroying-anything)
- [Worked Example: Flat Root to Module](#worked-example-flat-root-to-module)
- [Moving State to a Remote Backend](#moving-state-to-a-remote-backend)
- [Splitting One State into Stacks](#splitting-one-state-into-stacks)
- [Verifying a Zero-Destroy Migration](#verifying-a-zero-destroy-migration)
- [Common Mistakes](#common-mistakes)
- [Hands-On](#hands-on)
- [Summary](#summary)
- [Module 3 Wrap-up](#module-3-wrap-up)
- [Next Steps](#next-steps)

## What Is a Flat Root?

A **flat root** is a single root module where every resource lives in the top-level `.tf` files and every object is tracked in one state file. There are no child modules, no stack boundaries, and often no clear ownership.

```text
infra/
├── main.tf          # VPC, subnets, EC2, S3, RDS, IAM, DNS...
├── variables.tf
├── outputs.tf
└── terraform.tfstate
```

A flat root is the right starting point for a small experiment. It becomes a liability when the same directory is asked to hold several environments, several teams, and the entire lifecycle of the infrastructure.

You can recognise one quickly:

```bash
# Every resource is declared at the top level
terraform state list | head

# A large state and no module addresses
terraform state list | wc -l
terraform state list | grep '^module\.' || echo "no modules"
```

## Why Flat Roots Stop Scaling

| Symptom | What it looks like in practice | Consequence |
|---------|--------------------------------|-------------|
| One giant state | Every plan reads and refreshes every resource | Plans get slow and flaky |
| One blast radius | A typo in a bucket can appear in the same plan as a database | One apply can affect unrelated systems |
| No ownership | Everyone edits the same files | Reviews stall and changes collide |
| No interface | Values are hard-coded or passed through dozens of flat variables | Copy-paste grows between environments |
| Coupled lifecycles | Network, data, and app resources share a state | You cannot change one layer without touching the others |
| Weak guardrails | Validation and defaults live at the call site | Every new stack repeats the same mistakes |

The structural answer is not "use `-target` more often". It is to turn the flat root into a small composition layer that calls focused child modules, then split state where the lifecycle, ownership, or blast radius requires it.

## Target Architecture: Roots, Modules, and Stacks

Three terms are often confused. Keep them separate:

- **Root module** - the directory where you run Terraform. It owns provider configuration and wires modules together.
- **Child module** - a reusable package called with a `module` block. It receives inputs, returns outputs, and never configures providers.
- **Stack** - a root module plus its own state file and backend configuration. A stack is a deployment boundary, not a code package.

A layout that scales keeps reusable code and deployable roots apart:

```text
terraform/
├── modules/
│   ├── network/
│   │   ├── main.tf
│   │   ├── variables.tf
│   │   └── outputs.tf
│   └── service/
│       ├── main.tf
│       ├── variables.tf
│       └── outputs.tf
└── live/
    ├── dev/
    │   ├── backend.hcl
    │   └── main.tf        # root module for the dev stack
    └── prod/
        ├── backend.hcl
        └── main.tf        # root module for the prod stack
```

Look at the dependency direction: the root module composes modules, and modules never reach back into the root or into each other.

```mermaid
flowchart TB
    subgraph ROOT["Root module: live/dev"]
        PROV["provider aws"]
        CALL_NET["module.network"]
        CALL_APP["module.app"]
        CALL_DATA["module.data"]
    end

    subgraph MODULES["Reusable child modules"]
        NET["modules/network"]
        APP["modules/service"]
        DATA["modules/data"]
    end

    CALL_NET --> NET
    CALL_APP --> APP
    CALL_DATA --> DATA
    NET -->|"vpc_id, subnet_ids"| CALL_APP
    NET -->|"vpc_id, subnet_ids"| CALL_DATA
    APP -->|"security_group_id"| CALL_DATA
```

Compare that with the flat root, where every object sits in one state and every change shares one blast radius:

```mermaid
flowchart LR
    subgraph FLAT["Flat root: one state"]
        VPC["aws_vpc"]
        SUBNET["aws_subnet"]
        EC2["aws_instance"]
        S3["aws_s3_bucket"]
        RDS["aws_db_instance"]
        STATE["terraform.tfstate"]
    end

    VPC --> STATE
    SUBNET --> STATE
    EC2 --> STATE
    S3 --> STATE
    RDS --> STATE
```

## Choosing Module Boundaries

Do not create one module per resource, and do not create one "god module" that hides the whole platform. Choose boundaries along the lines that change together:

| Boundary signal | Good module candidate | Why |
|-----------------|-----------------------|-----|
| Shared lifecycle | Network: VPC, subnets, route tables, gateways | These objects are created, changed, and destroyed together |
| Ownership | One team owns the module and its releases | The interface has a clear owner |
| Change rate | Stable network layer versus frequently deployed application | Fast and slow changes do not block each other |
| Blast radius | Data layer separated from stateless application layer | A bad app deploy cannot threaten the database |
| Provider or account | One stack per account or region | Provider configuration is static and belongs in the root |
| Interface | Callers vary only a few values | The module has a small, testable contract |

A useful rule: **a module should have a name that describes a capability, not a resource type**. `modules/network` is a capability. `modules/aws_vpc` is usually just a wrapper around one resource. Wrappers are valid when they enforce company defaults, but they should not be the default design.

For the full interface design process, see [Lesson 6: Module Design for Reuse](../../06-advanced-language-ops/06-module-design/README.md). For state-splitting strategy, see [Splitting State](../../06-advanced-language-ops/07-performance-and-scale/README.md#splitting-state).

## State Migration Is Part of the Refactor

Moving code is only half the job. Terraform tracks objects by **address** in state, so changing the code layout changes the address. There are three migration mechanisms, and they solve different problems:

| Migration | Mechanism | Crosses state files? | Typical use |
|-----------|-----------|----------------------|-------------|
| Rename or move within one state | `moved` block | No | Resource rename, `count` to `for_each`, extraction into a module |
| Copy an object into another state | `import` block in the destination | Yes, combined with `removed` in the source | Splitting a monolith into stacks |
| Change where state is stored | `terraform init -migrate-state` | Not applicable | Local state to S3, or one backend to another |

The critical distinction:

- `moved` changes the **address** of an object in the same state.
- `-migrate-state` changes the **storage location** of the whole state, but not the addresses inside it.
- A cross-state split needs **both** an import in the destination and a `removed` block in the source; `moved` cannot cross state files.

A refactor can therefore use all three in sequence: extract modules with `moved`, migrate the backend with `-migrate-state`, and later split the state with `import` plus `removed`.

## Refactoring a Flat Root Without Destroying Anything

Treat the refactor as a small project. Each step is reviewable and reversible.

### Step 0: Freeze, back up, and baseline

1. Pause automated applies and merges to the stack for the duration of the change.
2. Record the current state version. With a remote backend, note the S3 object version ID. With local state, copy `terraform.tfstate` somewhere safe.
3. Run a clean plan and save it. It should show no changes before you start.

```bash
terraform plan -out=before.tfplan
terraform show before.tfplan
```

### Step 1: Inventory the addresses

You cannot write correct `moved` blocks without knowing the old addresses:

```bash
terraform state list
```

Example output for a flat root:

```text
aws_vpc.main
aws_subnet.public[0]
aws_subnet.public[1]
aws_route_table.public
aws_route_table_association.public[0]
aws_route_table_association.public[1]
```

Write the old addresses down. They are the `from` side of every move.

### Step 2: Design the target interface first

Before copying code, decide what the root module should pass in and what the module should return:

```hcl
# modules/network/variables.tf
variable "cidr_block" {
  type        = string
  description = "CIDR block for the VPC"
}

variable "availability_zones" {
  type        = list(string)
  description = "Availability zones for the public subnets"
}

variable "environment" {
  type        = string
  description = "Environment name used in tags"
}
```

```hcl
# modules/network/outputs.tf
output "vpc_id" {
  value       = aws_vpc.this.id
  description = "ID of the VPC"
}

output "public_subnet_ids" {
  value       = aws_subnet.public[*].id
  description = "IDs of the public subnets"
}
```

### Step 3: Create the module and move the resources

Copy the resource definitions into the module and rename them if the new interface calls for it. Then replace the flat resources in the root module with a `module` call.

```hcl
# modules/network/main.tf
resource "aws_vpc" "this" {
  cidr_block           = var.cidr_block
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name        = "${var.environment}-vpc"
    Environment = var.environment
  }
}

resource "aws_subnet" "public" {
  count = length(var.availability_zones)

  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.cidr_block, 8, count.index)
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name        = "${var.environment}-public-${count.index}"
    Environment = var.environment
  }
}
```

Keep the instance keys stable. If the old resource used `count` and the module still uses `count` with the same order, the keys still match. If you switch to `for_each`, each key needs its own `moved` block.

### Step 4: Add `moved` blocks in the root module

```hcl
# live/dev/moved.tf
moved {
  from = aws_vpc.main
  to   = module.network.aws_vpc.this
}

moved {
  from = aws_subnet.public
  to   = module.network.aws_subnet.public
}

moved {
  from = aws_route_table.public
  to   = module.network.aws_route_table.public
}
```

A `moved` block without an index moves every instance of a `count` or `for_each` resource, provided the instance keys are the same on both sides. Explicit per-index blocks are clearer when keys change.

The root module after the move is only composition and wiring:

```hcl
# live/dev/main.tf
module "network" {
  source = "../../modules/network"

  cidr_block         = "10.0.0.0/16"
  availability_zones = ["us-east-1a", "us-east-1b"]
  environment        = "dev"
}

output "vpc_id" {
  value = module.network.vpc_id
}
```

### Step 5: Plan, apply, verify

```bash
terraform init
terraform plan
```

Look for these lines and for a summary with **0 to destroy**:

```text
# aws_vpc.main has moved to module.network.aws_vpc.this
# aws_subnet.public[0] has moved to module.network.aws_subnet.public[0]
# aws_subnet.public[1] has moved to module.network.aws_subnet.public[1]
Plan: 0 to add, 0 to change, 0 to destroy.
```

Apply the move, then run a second plan. It must show no changes:

```bash
terraform apply
terraform state list
terraform plan
```

## Worked Example: Flat Root to Module

This short local example needs no AWS account. It uses a `local_file` to show the same mechanics you would use for a VPC.

**Before:** one flat file and one state.

```hcl
# main.tf
resource "local_file" "app" {
  filename = "${path.module}/out/app.conf"
  content  = "environment=dev\n"
}

resource "local_file" "notes" {
  filename = "${path.module}/out/notes.txt"
  content  = "legacy flat root\n"
}
```

```bash
terraform init
terraform apply
terraform state list
```

```text
local_file.app
local_file.notes
```

**After:** a module and three moves.

```hcl
# modules/service/main.tf
resource "local_file" "this" {
  filename = "${var.output_dir}/${var.name}.conf"
  content  = "environment=${var.environment}\n"
}

# modules/service/variables.tf
variable "name" {
  type = string
}

variable "environment" {
  type = string
}

variable "output_dir" {
  type = string
}

# modules/service/outputs.tf
output "path" {
  value = local_file.this.filename
}
```

```hcl
# main.tf
module "app" {
  source = "./modules/service"

  name        = "app"
  environment = "dev"
  output_dir  = "${path.module}/out"
}

module "notes" {
  source = "./modules/service"

  name        = "notes"
  environment = "dev"
  output_dir  = "${path.module}/out"
}

moved {
  from = local_file.app
  to   = module.app.local_file.this
}

moved {
  from = local_file.notes
  to   = module.notes.local_file.this
}
```

The plan shows two moves and **0 to destroy**. After apply, the files on disk are untouched and `terraform state list` shows `module.app.local_file.this` and `module.notes.local_file.this`.

For a longer, AWS-free version of this exercise, see [m03-local-module](../../labs/m03-local-module/README.md) and [m06-refactor-at-scale](../../labs/m06-refactor-at-scale/README.md).

## Moving State to a Remote Backend

Extracting modules does not move state. When the flat root is ready to be shared, migrate the backend **after** the module refactor is applied and the plan is clean.

```hcl
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  backend "s3" {}
}
```

```hcl
# backend.hcl
bucket       = "acme-terraform-state"
key          = "dev/network/terraform.tfstate"
region       = "us-east-1"
use_lockfile = true
encrypt      = true
```

```bash
terraform init -migrate-state -backend-config=backend.hcl
terraform plan
```

`-migrate-state` copies the existing state to the new backend and keeps its lineage. It does not change resource addresses, so all `moved` blocks stay valid. Confirm the plan is clean, then archive the old local `terraform.tfstate`. The full workflow, including bootstrapping the bucket, is in [Lesson 5: State Migration](../05-remote-state-and-backends/README.md#state-migration).

## Splitting One State into Stacks

If the refactored root is still too large, split it by lifecycle and ownership: network, data, and application are the usual first cut. `moved` cannot cross state files, so use `import` in the new stack and `removed` in the old one.

1. Freeze applies to the old stack.
2. Read the resource IDs from the old state with `terraform state show`.
3. Create the new stack and its own backend key.
4. Add `import` blocks in the new stack and apply until the plan shows only imports.
5. Remove the resource blocks from the old stack and add `removed` blocks with `destroy = false`.

```hcl
# stacks/app/moved.tf in the destination
import {
  to = module.network.aws_vpc.this
  id = "vpc-0123456789abcdef0"
}
```

```hcl
# old flat stack
removed {
  from = module.network.aws_vpc.this

  lifecycle {
    destroy = false
  }
}
```

For a short window both states track the same object. That is why applies are frozen during the split. Once the destination owns the object, apply the `removed` block in the source and confirm that a plan there no longer mentions it. See [Splitting a Monolith State](../../06-advanced-language-ops/02-refactoring-at-scale/README.md#splitting-a-monolith-state) for the full sequence and the warning about `terraform state mv -state-out`, which only works with local state.

## Verifying a Zero-Destroy Migration

A refactor is not finished until the evidence says so:

- The apply plan showed `has moved to` and **0 to destroy**.
- `terraform state list` contains the new addresses and none of the old ones.
- A second `terraform plan` reports **No changes**.
- `terraform plan -detailed-exitcode` exits with code `0` after the apply.
- The state serial increased, but the lineage is the same as the backup.
- Resource timestamps, IDs, or ARNs are unchanged.

In CI, fail the pull request if a refactor plan proposes any delete:

```bash
terraform plan -out=refactor.tfplan
terraform show -json refactor.tfplan \
  | jq -e '[(.resource_changes // [])[] | select(.change.actions | index("delete"))] | length == 0'
```

Keep the `moved` blocks in shared modules until every caller has upgraded. In a root module with one state, you can delete them after the apply, but keeping them for one more review cycle is harmless and documents the change.

## Common Mistakes

| Mistake | Result | Fix |
|---------|--------|-----|
| Editing code without `moved` blocks | Plan proposes destroy and create | Add a `moved` block for every changed address |
| Trying to use `moved` across state files | Terraform rejects the move or cannot find the object | Use `import` in the destination plus `removed` in the source |
| Combining a move with a configuration change | Plan shows replacements you cannot attribute | Split into two pull requests: move first, change second |
| Refactoring and migrating the backend in one step | Two sources of failure at once | Apply the module refactor, verify a clean plan, then migrate state |
| Moving resources without checking dependencies | Outputs and references break after the move | Update every reference to the module output in the same pull request |
| Putting provider blocks in the child module | The module cannot be used with `count` or `for_each` and cannot change account or region | Configure providers only in the root module |
| Leaving old and new stacks both managing an object | Two states fight over one resource | Freeze applies, import first, then remove from the source |
| Making one module per resource | Dozens of trivial modules and a root that is still a monolith | Group by capability, lifecycle, and ownership |

## Hands-On

1. Work through [m03-local-module](../../labs/m03-local-module/README.md). It creates a reusable S3 module and calls it from two environments.
2. Work through [m06-refactor-at-scale](../../labs/m06-refactor-at-scale/README.md). It moves a `count` resource into `for_each`, then into a module, then into a second module call, all with zero destroys.
3. Then do this lesson's own exercise: take your Module 3 exercise configuration, inventory its addresses, extract `modules/network`, and prove a zero-destroy plan. Finally, migrate its state to the remote backend you built in Lesson 5.

Both labs are free and the second needs no AWS credentials.

## Summary

- A **flat root** is one root module, one state, and no module boundaries
- Flat roots fail through slow plans, huge blast radius, weak ownership, and copy-paste environments
- The target is a thin **root module** that composes focused **child modules**, with **stacks** where lifecycle or ownership requires separate state
- Terraform tracks objects by **address**, so moving code requires a state migration
- Use **`moved`** for renames, `count` to `for_each`, and extraction into modules within one state
- Use **`removed` plus `import`** to move objects between state files
- Use **`terraform init -migrate-state`** to change where state is stored, not what it contains
- Every refactor plan must show **0 to destroy**, and a second plan must show **No changes**
- Refactor in small, reviewable pull requests: move first, change behaviour second, split state last

## Module 3 Wrap-up

Congratulations! You have completed Module 3: Intermediate Concepts. You now know how to:

- Create and compose reusable modules with clear inputs and outputs
- Manage environments with workspaces and explain when separate directories are better
- Shape data with functions, conditionals, and `for` expressions
- Inspect, import, replace, and repair resources with the Terraform CLI
- Run a shared remote backend with native state locking and partial configuration
- Refactor a flat root into a modular architecture and migrate its state without destroying infrastructure

## Next Steps

Move on to [Module 4: AWS-Specific Deep Dive](../../04-aws-deep-dive/README.md), where you will build real AWS infrastructure including VPCs, EC2, S3, RDS, load balancers, and Auto Scaling groups.
