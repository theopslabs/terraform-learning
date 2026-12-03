# Lesson 2: Refactoring at Scale

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [Why Refactoring Needs a Plan](#why-refactoring-needs-a-plan)
- [Prerequisites](#prerequisites)
- [moved Blocks in Depth](#moved-blocks-in-depth)
- [removed Blocks](#removed-blocks)
- [Config-Driven Import at Scale](#config-driven-import-at-scale)
- [Splitting a Monolith State](#splitting-a-monolith-state)
- [Merging Stacks](#merging-stacks)
- [Safe Refactoring Checklist](#safe-refactoring-checklist)
- [Keep or Delete moved Blocks?](#keep-or-delete-moved-blocks)
- [Hands-On: Refactoring Lab](#hands-on-refactoring-lab)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why Refactoring Needs a Plan

Terraform identifies every object by its **address** in state: `aws_instance.web[0]`, `module.network.aws_vpc.this`. Code structure and state addresses are tied together, so almost every structural change to your code changes an address:

| Code change | Old address | New address |
|-------------|-------------|-------------|
| Rename a resource | `aws_s3_bucket.bucket` | `aws_s3_bucket.audit_logs` |
| Switch `count` to `for_each` | `aws_instance.web[0]` | `aws_instance.web["api"]` |
| Extract a module | `aws_vpc.main` | `module.network.aws_vpc.this` |
| Rename a module call | `module.net` | `module.network` |
| Split one module call into two | `module.app["batch"]` | `module.batch` |

If Terraform sees an object at an old address that is no longer in the configuration and a new address with no object, it plans **destroy and create**. For a stateless resource that is a nuisance; for a database, a load balancer with DNS pointing at it, or a bucket full of data, it is an incident.

Refactoring "at scale" means doing these changes safely across many resources, many modules, and sometimes many state files, with every step visible in a plan and reviewed in a pull request.

## Prerequisites

This lesson builds on the basics you practised in [m02-import-refactor](../../labs/m02-import-refactor/README.md): a single `moved` block for a rename, a `removed` block, and an `import` block for one S3 bucket. If those are new to you, do that lab first.

You should also know [count vs for_each](../../02-core-concepts/05-meta-arguments/README.md) and how [modules](../../03-intermediate/01-modules/README.md) are called.

## moved Blocks in Depth

A `moved` block tells Terraform: "the object that was at `from` is now at `to`". During plan, Terraform rewrites the address in state before it compares the configuration with reality. If the configuration at the new address matches the object, the plan shows only `has moved to` and **0 to add, 0 to change, 0 to destroy**.

```hcl
moved {
  from = <old address>
  to   = <new address>
}
```

`moved` blocks never call the provider API. They work identically for every resource type, which is why the lab can practise them with free `local_file` resources.

### Renames

```hcl
resource "aws_s3_bucket" "audit_logs" {
  bucket = "acme-audit-logs"
}

moved {
  from = aws_s3_bucket.bucket
  to   = aws_s3_bucket.audit_logs
}
```

A whole module call is renamed the same way. Every resource inside it moves with it:

```hcl
moved {
  from = module.net
  to   = module.network
}
```

### count to for_each

With `count`, instances are identified by position. Removing an item from the middle of the list shifts every index after it, so Terraform replaces or destroys objects you did not mean to touch. Migrating to `for_each` fixes that, but every index needs its own `moved` block:

```hcl
variable "services" {
  type    = list(string)
  default = ["api", "web", "worker"]
}

resource "aws_instance" "app" {
  for_each = toset(var.services)

  ami           = data.aws_ami.al2023.id
  instance_type = "t3.micro"

  tags = {
    Name = each.key
  }
}

moved {
  from = aws_instance.app[0]
  to   = aws_instance.app["api"]
}

moved {
  from = aws_instance.app[1]
  to   = aws_instance.app["web"]
}

moved {
  from = aws_instance.app[2]
  to   = aws_instance.app["worker"]
}
```

`moved` blocks **do not support `for_each`**, so you cannot generate them in a loop. For dozens of instances, generate the blocks with a script from `terraform state list`, then review the result like any other code:

```bash
terraform state list | grep '^aws_instance.app\[' | while read -r addr; do
  idx=$(echo "$addr" | sed -E 's/.*\[([0-9]+)\]/\1/')
  name=$(terraform console <<< "var.services[$idx]" | tr -d '"')
  printf 'moved {\n  from = aws_instance.app[%s]\n  to   = aws_instance.app["%s"]\n}\n\n' "$idx" "$name"
done > moved_app.tf
```

The mapping must match the **old** list order. If you get two indexes the wrong way around, Terraform happily moves the objects and then plans to **replace** both, because their attributes no longer match. A `moved` block is not checked for "sameness": the plan is your only safety net.

### Into a module

Extracting resources into a module is the most common large refactor:

```hcl
module "network" {
  source = "./modules/network"

  cidr_block = "10.0.0.0/16"
}

moved {
  from = aws_vpc.main
  to   = module.network.aws_vpc.this
}

moved {
  from = aws_internet_gateway.main
  to   = module.network.aws_internet_gateway.this
}
```

The `moved` blocks go in the module that **calls** the new module (here, the root). A `moved` block can only refer to addresses in its own module and its child modules.

When the module uses `for_each`, move each instance explicitly:

```hcl
module "service" {
  source   = "./modules/service"
  for_each = toset(var.services)

  name = each.key
}

moved {
  from = aws_instance.app["api"]
  to   = module.service["api"].aws_instance.this
}
```

### Between module instances and calls

A whole module instance, with everything inside it, can move to another instance key or another module call:

```hcl
# "batch" leaves the shared for_each call and gets its own module block
module "batch" {
  source = "./modules/service"

  name          = "batch"
  instance_type = "c7i.large"
}

moved {
  from = module.service["batch"]
  to   = module.batch
}
```

### Chaining

Terraform follows `moved` blocks in sequence. If version 1 of a module has `aws_instance.app[0]`, version 2 moves it to `aws_instance.app["api"]`, and version 3 moves it into `module.service["api"]`, a state still on version 1 upgrades straight to version 3 in one plan, as long as both sets of `moved` blocks are present. Intermediate addresses do not need to exist in the configuration.

### Rules and limits

| Rule | Consequence |
|------|-------------|
| `from` must not exist in the configuration | Remove or rename the old block; otherwise Terraform reports a conflict |
| `to` must be declared (or be part of a chain) | A typo in `to` is caught at plan time |
| No `for_each` or `count` on `moved` | One block per instance; generate them with a script |
| Same resource type on both sides | Changing type (for example `aws_alb` to `aws_lb`) needs provider support for cross-type moves (Terraform 1.8+); otherwise use `removed` plus `import` |
| Same state only | `moved` cannot move objects to another state file; see [Splitting a Monolith State](#splitting-a-monolith-state) |
| Blocks live in the calling module | A child module cannot move objects into its parent |

## removed Blocks

A `removed` block (Terraform 1.7+) declares that a resource or module is intentionally gone from the configuration. Its main use is `destroy = false`: **forget** the object without destroying it.

```hcl
removed {
  from = aws_route53_zone.legacy

  lifecycle {
    destroy = false
  }
}
```

The plan says:

```text
 # aws_route53_zone.legacy will no longer be managed by Terraform, but will not be destroyed
 # (destroy = false is set in the configuration)
```

After apply, the zone still exists in AWS but is no longer in state. This is the declarative, reviewable replacement for `terraform state rm`.

### Variants

```hcl
# Forget a whole module and everything in it
removed {
  from = module.legacy_monitoring

  lifecycle {
    destroy = false
  }
}

# Document an intentional deletion (same effect as deleting the block,
# but reviewers see the intent and the plan explains why)
removed {
  from = aws_sqs_queue.old_jobs

  lifecycle {
    destroy = true
  }
}
```

Things to know:

- `from` cannot contain an instance key. `removed { from = aws_instance.app["api"] }` is an error; you remove a whole resource or module. To drop one instance, remove its key from `for_each` (which destroys it) or move it to a separate resource first.
- You must delete the `resource` block itself. A `removed` block and a resource block for the same address cannot coexist.
- If the address is not in state, the block does nothing. That is expected on fresh workspaces.

### Typical uses

- Handing a resource over to another team or another state (see the next sections)
- Stopping Terraform management of something that is now managed by AWS itself or by another tool
- Cleaning up a resource that was created by mistake in a shared module, without deleting it for every caller

## Config-Driven Import at Scale

`import` blocks (Terraform 1.5+) adopt existing objects through a normal plan and apply. At scale, two features matter: `for_each` on import, and config generation.

### import with for_each (Terraform 1.7+)

Instead of writing one `import` block per bucket, loop over a map:

```hcl
locals {
  existing_buckets = {
    logs    = "acme-prod-logs"
    assets  = "acme-prod-assets"
    backups = "acme-prod-backups"
  }
}

import {
  for_each = local.existing_buckets
  to       = aws_s3_bucket.this[each.key]
  id       = each.value
}

resource "aws_s3_bucket" "this" {
  for_each = local.existing_buckets

  bucket = each.value
}
```

`import` blocks can also target resources inside modules (`to = module.storage.aws_s3_bucket.this[each.key]`), but the `import` block itself must live in the **root** module.

The ID format depends on the resource type. Check the **Import** section at the bottom of each resource page in the AWS provider documentation: an S3 bucket uses its name, an IAM role its name, a security group rule a composite string. Terraform 1.12+ also accepts an `identity` attribute instead of `id` for resources whose provider supports resource identity; the provider docs show which form each resource accepts.

### Generating configuration

When you import resources with many settings, let Terraform write a first draft:

```bash
terraform plan -generate-config-out=generated.tf
```

For every `import` block whose `to` address has **no** resource block, Terraform reads the real object and writes a resource block into `generated.tf`:

```text
  # aws_s3_bucket.reports will be imported
  # (config will be generated)
```

Limits and gotchas:

- Generation works only for `import` blocks without `for_each`. For a `for_each` import, the resource block must already exist.
- The output file must not exist yet. Terraform refuses to overwrite it.
- The generated code is a **draft**. It sets every argument explicitly, including defaults and sometimes conflicting arguments. Remove what you do not need, replace hard-coded IDs with references, and move the block into the right file.
- Repeat `terraform plan` until it shows only imports. A line such as `# Warning: this will destroy the imported resource` means your configuration does not match the real object closely enough and Terraform would replace it right after importing it.

## Splitting a Monolith State

A single state that holds the network, the databases, and every application is slow to plan, risky to apply, and hard to grant permissions for. Splitting it into stacks (for example `network` and `app`) is a common refactor. `moved` cannot cross state files, so you combine **`removed` in the old stack** with **`import` in the new stack**.

### The declarative way

Suppose the `monolith` stack contains `aws_vpc.main` and its subnets, and you want them in a new `network` stack.

1. **Freeze applies** to the monolith for the duration of the change. Pause its CI pipeline.

2. **Add the resources to the new stack**, with `import` blocks:

   ```hcl
   # network/main.tf
   resource "aws_vpc" "main" {
     cidr_block = "10.0.0.0/16"

     tags = {
       Name = "main"
     }
   }

   import {
     to = aws_vpc.main
     id = "vpc-0a1b2c3d4e5f67890"
   }

   resource "aws_subnet" "private" {
     for_each = local.private_subnets

     vpc_id     = aws_vpc.main.id
     cidr_block = each.value.cidr
   }

   import {
     for_each = local.private_subnet_ids
     to       = aws_subnet.private[each.key]
     id       = each.value
   }
   ```

   Get the IDs with `terraform state show` in the monolith. Run `terraform plan` in `network/` until it shows **only imports**, then apply. For a short time both states track the same objects; that is why applies are frozen.

3. **Remove the resources from the monolith**: delete the resource blocks and add `removed` blocks:

   ```hcl
   # monolith/main.tf
   removed {
     from = aws_vpc.main

     lifecycle {
       destroy = false
     }
   }

   removed {
     from = aws_subnet.private

     lifecycle {
       destroy = false
     }
   }
   ```

   Replace references to the moved resources with data sources or `terraform_remote_state` outputs from the network stack. Plan: it must show "will no longer be managed" and **0 to destroy**. Apply.

4. **Verify** that `terraform plan` shows **No changes** in both stacks, then unfreeze.

Import into the new stack **before** removing from the old one. If something goes wrong between the steps, the objects are tracked twice (recoverable) rather than not at all (you would need to find and re-import them).

### The legacy way: state mv between files

Before `removed` and `import` blocks existed, teams moved state directly:

```bash
# Local state files only: -state and -state-out are legacy local-backend options
terraform state mv \
  -state=monolith.tfstate \
  -state-out=network.tfstate \
  aws_vpc.main aws_vpc.main
```

With remote backends you first `terraform state pull` both states to local files, run `state mv` against the files, and `terraform state push` them back. It works, but nothing is reviewed in a pull request, nothing shows in a plan, and a mistake while pushing can overwrite state. The next lesson covers these commands and how to recover when they go wrong.

| | `removed` + `import` | `state mv -state-out` |
|-|----------------------|------------------------|
| Reviewed in a pull request | Yes | No |
| Shows in a plan before it happens | Yes | No (`-dry-run` only) |
| Works with remote backends | Yes, directly | Only via `state pull` / `state push` |
| Needs the real IDs | Yes | No |
| Risk of overwriting state | Low | High |
| Recommended | **Yes** | Last resort |

## Merging Stacks

Merging is the same process in the other direction. To fold a small `dns` stack into `network`:

1. Freeze applies to both stacks.
2. In `network`, add the resource blocks and `import` blocks. Plan until it shows only imports, then apply.
3. In `dns`, replace the resources with `removed { ... destroy = false }` blocks, plan (0 to destroy), and apply.
4. Delete the now-empty `dns` stack and its state once both plans are clean.

If the resources were inside a module in the old stack, call the same module in the new stack and import into module addresses (`to = module.dns.aws_route53_zone.this`).

## Safe Refactoring Checklist

Use this list for every refactor, small or large:

- [ ] **Separate refactors from changes.** A refactor pull request changes addresses only. No new arguments, no version bumps.
- [ ] **Back up state** (or confirm S3 versioning is on) before applying.
- [ ] **Freeze other applies** to every affected state while the change is in flight.
- [ ] **Plan shows 0 to destroy.** Anything else means a mapping is wrong. Stop and fix it.
- [ ] **Plan shows 0 to change**, or only changes you can explain (for example an output that changed from a list to a map).
- [ ] **Read every `has moved to` line** and check it maps the right object to the right address.
- [ ] **Save the plan** with `terraform plan -out=refactor.tfplan` and apply exactly that file.
- [ ] **Run `terraform plan` again after apply.** It must say **No changes**.
- [ ] **Refactor one environment first** (dev), then promote the same commit to staging and prod.
- [ ] **Keep the `moved` blocks** at least until every environment and every caller has applied them.

For extra safety in CI, fail the pipeline if a refactor plan destroys anything:

```bash
terraform plan -out=refactor.tfplan
terraform show -json refactor.tfplan \
  | jq -e '[(.resource_changes // [])[] | select(.change.actions | index("delete"))] | length == 0'
```

## Keep or Delete moved Blocks?

A `moved` block only matters to a state that still has the old address. Once every state has been upgraded it is a no-op, but deleting it is only safe when you are sure no such state exists.

| Situation | Recommendation |
|-----------|----------------|
| Published or shared module (registry, other teams' repos) | **Keep indefinitely.** You do not know when each caller will upgrade; removing the block turns their upgrade into destroy-and-create |
| Root module with several environments or workspaces | Keep until **every** environment has applied it, then delete in a later pull request |
| Root module with one state you control | Delete after the apply, or keep a short while as documentation |
| A chain of `moved` blocks | Keep the whole chain; deleting a middle link breaks upgrades from older states |

Group old blocks in a dedicated file such as `moved.tf` with a comment that explains when and why each was added. The same applies to `removed` blocks in shared modules. `import` blocks are different: once the import has been applied in every state that needs it, delete them. Terraform skips an import whose target address already holds that object, so leftovers are harmless, but they are clutter and confuse readers.

## Hands-On: Refactoring Lab

Work through the [m06-refactor-at-scale lab](../../labs/m06-refactor-at-scale/README.md). It costs $0 and needs no AWS credentials.

You will take one state through four directories that share a state file:

1. **step1-count** - create resources with `count` and see why removing a middle item is dangerous.
2. **step2-for-each** - migrate to `for_each` with `moved` blocks and confirm the plan shows 0 to destroy.
3. **step3-module** - move every instance into a module with chained `moved` blocks.
4. **step4-cleanup** - move one module instance to its own module call and forget a resource with `removed`.

The "Break it" section has you skip steps to see chaining in action, delete and mis-order `moved` blocks, and switch `removed` from forget to destroy.

## Best Practices

- **Refactor in its own pull request** with no other changes, so reviewers only need to check addresses.
- **Prefer `moved`, `removed`, and `import` blocks** over `terraform state mv`, `state rm`, and `terraform import`. They are reviewed, planned, and applied by the same pipeline as everything else.
- **Make "0 to destroy" a hard rule** for refactors, and enforce it in CI.
- **Migrate `count` to `for_each`** for any collection of things with names; reserve `count` for "zero or one" toggles.
- **Keep `moved` blocks in published modules** and in multi-environment root modules until every consumer has applied them.
- **Split stacks along ownership and change-rate lines** (network, data, apps), and import into the new stack before removing from the old one.
- **Treat generated configuration as a draft.** Clean it up before merging.

## Summary

- Changing code structure changes **state addresses**; without help, Terraform plans destroy and create
- **`moved`** handles renames, `count` to `for_each`, moves into modules, and moves between module instances, and blocks chain across versions
- **`moved` has no `for_each`** and cannot cross state files
- **`removed` with `destroy = false`** forgets a resource or module without destroying it (Terraform 1.7+)
- **`import` with `for_each`** (1.7+) adopts many objects at once, and **`-generate-config-out`** drafts their configuration
- **Splitting or merging stacks** = `import` in the destination, then `removed` in the source, with applies frozen
- Every refactor plan must show **0 to destroy**, and a second plan after apply must show **No changes**
- **Keep `moved` blocks** in shared modules; delete them in root modules only once every state has applied them

## Next Steps

When declarative tools are not enough, you need to work on state directly. Continue to [Lesson 3: State Surgery & Disaster Recovery](../03-state-surgery-and-recovery/README.md).
