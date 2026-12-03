# Lab: Refactoring at Scale

**Module:** 6 | **Lesson:** 2 | **Time:** 45–60 minutes | **Cost:** $0

## Goal

Take a small configuration through three refactors without destroying a single object: migrate `count` to `for_each`, move resources into a module, then split one module instance into its own module block and stop managing a resource with a `removed` block. Each step is a separate directory, and all steps share one state file, so you watch the same objects move from address to address.

The lab uses `local_file` resources, so it is free, offline, and needs no AWS credentials. `moved` and `removed` blocks work the same way for `aws_instance`, `aws_s3_bucket`, or any other resource type: they only rewrite addresses in state and never call the provider API.

Lesson: [Refactoring at Scale](../../06-advanced-language-ops/02-refactoring-at-scale/README.md)

## What you will learn

- Why `count` is fragile when items are removed from the middle of a list
- How to migrate `count` to `for_each` with one `moved` block per instance
- How to move resources from the root module into module instances
- How to move a whole module instance to a different module call
- How Terraform chains `moved` blocks, so old states can skip steps
- How `removed` with `destroy = false` forgets a resource but leaves the real object alone

## Before you start

- Terraform 1.11+ (`terraform version`)
- No AWS credentials required
- Completed [m02-import-refactor](../m02-import-refactor/README.md) Part 2, which introduces `moved` and `removed`

## Files

| Path | Purpose |
|------|---------|
| `step1-count/` | Starting point: `local_file.service` with `count`, plus `local_file.legacy_notes` |
| `step2-for-each/` | Same resources with `for_each` and three `moved` blocks |
| `step3-module/` | Per-service resource moved into `modules/service` |
| `step4-cleanup/` | `worker` gets its own module block; `legacy_notes` is removed from state |
| `modules/service/` | Child module with one `local_file.this` |
| `out/` | Created by the lab: the files Terraform manages (git-ignored) |
| `refactor-lab.tfstate` | Created by the lab: the state file shared by every step (git-ignored) |

Each step's `versions.tf` contains:

```hcl
backend "local" {
  path = "../refactor-lab.tfstate"
}
```

That is why every step sees the same state. It is a lab shortcut: in a real project you refactor in place, in one directory, through a pull request.

## Step 1: Build the "before" state

```bash
cd labs/m06-refactor-at-scale/step1-count
terraform init
terraform apply
terraform state list
```

```text
local_file.legacy_notes
local_file.service[0]
local_file.service[1]
local_file.service[2]
```

Four files now exist in `../out/`: `api.conf`, `web.conf`, `worker.conf`, and `LEGACY_NOTES.txt`. Note their timestamps with `ls -l ../out`. If any step replaces a file, its timestamp changes.

### See the problem with count

Plan the removal of `web`, the middle item, but do not apply:

```bash
terraform plan -var='services=["api","worker"]'
```

```text
  # local_file.service[1] must be replaced
  ...
  # local_file.service[2] will be destroyed
  # (because index [2] is out of range for count)
  ...
Plan: 1 to add, 0 to change, 2 to destroy.
```

Removing one service touches two objects: `worker` slides from index 2 to index 1, so Terraform replaces `[1]` and destroys `[2]`. With real servers, that is an outage for a service nobody meant to change.

## Step 2: Migrate count to for_each

```bash
cd ../step2-for-each
terraform init
terraform plan
```

```text
  # local_file.service[0] has moved to local_file.service["api"]
  ...
  # local_file.service[1] has moved to local_file.service["web"]
  ...
  # local_file.service[2] has moved to local_file.service["worker"]
  ...
Plan: 0 to add, 0 to change, 0 to destroy.
```

The plan has three moves and **0 to destroy**. The output changes from a list to a map, which is expected. Apply it:

```bash
terraform apply
terraform state list
```

```text
local_file.legacy_notes
local_file.service["api"]
local_file.service["web"]
local_file.service["worker"]
```

Run `ls -l ../out` again: the timestamps did not change. Now repeat the earlier experiment:

```bash
terraform plan -var='services=["api","worker"]'
```

```text
  # local_file.service["web"] will be destroyed
  # (because key ["web"] is not in for_each map)
Plan: 0 to add, 0 to change, 1 to destroy.
```

Only `web` is affected. Do not apply.

## Step 3: Move resources into a module

```bash
cd ../step3-module
terraform init
terraform plan
```

```text
  # local_file.service["api"] has moved to module.service["api"].local_file.this
  # local_file.service["web"] has moved to module.service["web"].local_file.this
  # local_file.service["worker"] has moved to module.service["worker"].local_file.this
Plan: 0 to add, 0 to change, 0 to destroy.
```

Open `step3-module/main.tf`. The `moved` blocks from step 2 are still there, followed by three new ones. Terraform does not care that `local_file.service["api"]` no longer exists in the configuration: it is the middle of a chain `[0]` → `["api"]` → `module.service["api"].local_file.this`.

```bash
terraform apply
terraform state list
```

```text
local_file.legacy_notes
module.service["api"].local_file.this
module.service["web"].local_file.this
module.service["worker"].local_file.this
```

## Step 4: Move a module instance and remove a resource

`worker` is about to get its own settings, so it leaves the shared `for_each` call and gets a dedicated `module "worker"` block. At the same time, the old ops team takes back `LEGACY_NOTES.txt`: Terraform should stop managing it but must not delete it.

```bash
cd ../step4-cleanup
terraform init
terraform plan
```

```text
 # local_file.legacy_notes will no longer be managed by Terraform, but will not be destroyed
 # (destroy = false is set in the configuration)
 . resource "local_file" "legacy_notes" {
        id                   = "45fd0f37fc8071eac716d4941960c42e0fa831ed"
        # (10 unchanged attributes hidden)
    }

  # module.service["worker"].local_file.this has moved to module.worker.local_file.this
  ...
Plan: 0 to add, 0 to change, 0 to destroy.

Warning: Some objects will no longer be managed by Terraform

If you apply this plan, Terraform will discard its tracking information for
the following objects, but it will not delete them:
 - local_file.legacy_notes
```

One `moved` block moves the module instance and every resource inside it. Apply and check:

```bash
terraform apply
terraform state list
ls ../out
```

```text
module.service["api"].local_file.this
module.service["web"].local_file.this
module.worker.local_file.this
```

`LEGACY_NOTES.txt` is still in `../out`, but it is no longer in state. A final `terraform plan` prints `No changes. Your infrastructure matches the configuration.`

## Applying this to AWS

Nothing in this lab is specific to `local_file`. Replace it with an AWS resource and the plans look the same:

| Lab address | Real-world equivalent |
|-------------|-----------------------|
| `local_file.service[0]` → `local_file.service["api"]` | `aws_instance.web[0]` → `aws_instance.web["api"]` |
| `local_file.service["api"]` → `module.service["api"].local_file.this` | `aws_s3_bucket.logs` → `module.logging.aws_s3_bucket.this` |
| `module.service["worker"]` → `module.worker` | `module.app["batch"]` → `module.batch` |
| `removed { from = local_file.legacy_notes }` | Hand an `aws_route53_zone` to another team's state |

The only difference: with AWS, a mistake in a `moved` block can show up as a **replace** of a database or a load balancer. Always read the plan and stop if it shows anything to destroy.

## Break it

1. **Skip the steps.** Destroy everything (see [Cleanup](#cleanup)), apply `step1-count` again, then go straight to `step4-cleanup` and run `terraform plan`. You should see `local_file.service[2] has moved to module.worker.local_file.this`: Terraform followed the whole chain of `moved` blocks in one plan. This is why published modules keep old `moved` blocks.
2. **Delete a moved block.** In `step2-for-each/main.tf`, comment out the `moved` block for `[1]`. Start from a fresh step 1 state, then run `terraform plan` in step 2. Predict the result before you look: `web` is destroyed and created again. Restore the block.
3. **Wrong index.** Swap the `from` addresses of the `[0]` and `[1]` blocks in step 2 and plan from a fresh step 1 state. Terraform moves the objects, then has to **replace** both, because the filename and content no longer match. A `moved` block is not checked for "sameness"; you must check the plan.
4. **Destroy instead of forget.** In `step4-cleanup/main.tf`, change `destroy = false` to `destroy = true` and plan against a state that still has `legacy_notes`. The plan now shows `1 to destroy`.
5. **Try `for_each` on `moved`.** Replace the three `[0]`/`[1]`/`[2]` blocks with one block that uses `for_each`. `terraform validate` fails: `moved` blocks do not support `for_each` (only `import` blocks do).

## Cleanup

The state is at the step you last applied. Destroy from that step directory, then remove the files Terraform no longer manages:

```bash
# from the step directory you last applied, for example step4-cleanup
terraform destroy
terraform state list   # should print nothing
cd ..
rm -rf out refactor-lab.tfstate refactor-lab.tfstate.backup
```

`LEGACY_NOTES.txt` survives `terraform destroy` after step 4. That is the `removed` block doing its job, so `rm -rf out` deletes it by hand.

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `Backend initialization required` | Run `terraform init` in every step directory before its first plan |
| Plan shows `4 to add` in step 2, 3, or 4 | The shared state is empty or you ran from the wrong directory. Check `ls ../refactor-lab.tfstate` |
| Plan shows a replace after a move | The new configuration does not produce the same attributes. Compare filename and content with the previous step |
| `Moved object still exists` | Both the old and new address are declared in the configuration. Remove the old resource block |
| `removed` block has no effect | The address is not in state, which is expected on a fresh state |

## Next

Continue to [Lesson 3: State Surgery & Disaster Recovery](../../06-advanced-language-ops/03-state-surgery-and-recovery/README.md).
