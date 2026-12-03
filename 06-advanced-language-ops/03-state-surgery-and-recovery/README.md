# Lesson 3: State Surgery & Disaster Recovery

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [Why This Lesson Exists](#why-this-lesson-exists)
- [When Is State Surgery Justified?](#when-is-state-surgery-justified)
- [Rule Zero: Back Up First](#rule-zero-back-up-first)
- [The State Toolbox](#the-state-toolbox)
- [state pull and state push](#state-pull-and-state-push)
- [Locks and force-unlock](#locks-and-force-unlock)
- [Recovery Scenarios](#recovery-scenarios)
- [Recovery Runbook](#recovery-runbook)
- [Protecting State](#protecting-state)
- [Hands-On: State Recovery Lab](#hands-on-state-recovery-lab)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why This Lesson Exists

The state file is Terraform's memory. It maps every resource address in your code (`aws_s3_bucket.logs`) to a real object (`my-logs-bucket-123`). When state is wrong, Terraform makes wrong decisions with total confidence: it recreates databases that exist, or forgets buckets that it should delete.

Most of the time you never touch state directly. But sooner or later something goes wrong: someone runs `terraform state rm` on the wrong address, a CI job is killed mid-apply and leaves a lock behind, or an apply writes state you need to roll back. This lesson teaches you how to diagnose and repair state **safely**, and how to set things up so that recovery is always possible.

> **Prerequisites:** You should be comfortable with [state basics](../../02-core-concepts/01-terraform-state/README.md) and the [S3 backend with native locking](../../03-intermediate/05-remote-state-and-backends/README.md).

## When Is State Surgery Justified?

Terraform 1.1+ gives you **declarative** ways to change state through code review. [Lesson 2](../02-refactoring-at-scale/README.md) covered them in depth:

| Goal | Declarative (preferred) | Imperative (state surgery) |
|------|-------------------------|----------------------------|
| Rename a resource or move it into a module | `moved` block | `terraform state mv` |
| Stop managing a resource without destroying it | `removed` block with `destroy = false` | `terraform state rm` |
| Adopt an existing object | `import` block | `terraform import` |
| Force recreation | `terraform apply -replace=ADDR` | `terraform taint` (deprecated) |

Prefer the declarative column. The change is visible in a pull request, the plan shows exactly what will happen, it runs in CI with the normal approvals, and it applies automatically to every workspace and every caller of a shared module.

Reach for the CLI state commands when:

- **You are recovering from an incident** — state is already wrong and you need to fix it before anything else can run.
- **You are moving resources between state files** — `moved` blocks only work inside one state.
- **The provider lacks import support** for a resource type and you need to restore a backup.
- **Provider source addresses changed** — `terraform state replace-provider`.
- **A one-off fix in a single workspace** where adding and later removing a block is more ceremony than it is worth (and you have a backup).

If you find yourself running state commands every week, something upstream is broken. Fix the process, not the state.

## Rule Zero: Back Up First

Before **any** command that writes state, take a copy you control:

```bash
terraform state pull > "backup-$(date +%Y%m%d-%H%M%S).tfstate"
```

`terraform state pull` works for every backend (local, S3, HCP Terraform), so this one habit covers all of them.

With the **local** backend, Terraform also writes `terraform.tfstate.backup` on every apply and a timestamped `terraform.tfstate.<unix-time>.backup` before each `state rm` / `state mv`. With **remote** backends such as S3, it does not write those files — your safety net is your own `state pull` backup plus S3 versioning.

> **⚠️ Warning:** State backups contain everything in state, including secrets such as generated passwords. Store them like secrets, never commit them, and delete them when you are done.

Two fields at the top of every state file matter for recovery:

```json
{
  "version": 4,
  "terraform_version": "1.17.1",
  "serial": 42,
  "lineage": "f8257d7e-8b26-3eed-be62-e5ee3716b7d3",
  "outputs": {},
  "resources": []
}
```

| Field | Meaning |
|-------|---------|
| `serial` | Incremented on every state write. A higher serial is newer. |
| `lineage` | UUID assigned when the state was first created. It identifies "this state" for its whole life; a different lineage means a different project or environment. |
| `version` | State file format version (currently 4). Not the Terraform version. |

## The State Toolbox

### Inspecting: list and show

Read-only commands are always safe:

```bash
# Every resource address in state
terraform state list

# Filter by address prefix or by real-world ID
terraform state list module.network
terraform state list -id=vpc-0abc123def4567890

# All attributes of one resource
terraform state show aws_s3_bucket.logs
terraform state show 'aws_subnet.private["us-east-1a"]'
```

> **Tip:** Quote addresses that contain `[` or `"` so your shell does not mangle them.

### Moving: state mv

`terraform state mv` changes the address an object is tracked under. Nothing in AWS is touched.

```bash
# Always preview first
terraform state mv -dry-run aws_instance.web aws_instance.frontend

# Rename
terraform state mv aws_instance.web aws_instance.frontend

# Into a module
terraform state mv aws_s3_bucket.logs module.logging.aws_s3_bucket.this

# count index to for_each key
terraform state mv 'aws_subnet.private[0]' 'aws_subnet.private["us-east-1a"]'
```

State changes **immediately**. Until you update the code to match, `terraform plan` will propose destroying the object at the new address and creating one at the old address. Update the code in the same sitting, then confirm the plan shows no changes.

To move resources between two **different** state files (for example, splitting a monolith), the simplest route on modern Terraform is a `removed` block (with `destroy = false`) in the old configuration and an `import` block in the new one. `terraform state mv -state-out=...` only works with local state files.

### Forgetting: state rm

`terraform state rm` removes an object from state but leaves the real resource running:

```bash
terraform state rm -dry-run aws_iam_role.legacy
terraform state rm aws_iam_role.legacy
terraform state rm 'module.old_app'   # every resource in the module
```

Typical use: handing a resource over to another team or another state, or dropping something Terraform should no longer manage. The declarative equivalent is a `removed` block.

### Changing providers: state replace-provider

Each resource in state records the provider that manages it. If the provider's source address changes — a fork, a namespace move, or very old state from before Terraform 0.13 — use `replace-provider`:

```bash
# Legacy pre-0.13 address to the official provider
terraform state replace-provider registry.terraform.io/-/aws registry.terraform.io/hashicorp/aws

# Switching to a fork or private registry mirror
terraform state replace-provider hashicorp/aws registry.example.com/platform/aws
```

It shows the affected resources and asks for confirmation (`-auto-approve` skips the prompt).

### Command summary

| Command | Writes state? | Typical use | Declarative alternative |
|---------|---------------|-------------|-------------------------|
| `state list` | No | Find addresses | — |
| `state show` | No | Inspect attributes | — |
| `state pull` | No | Backup, inspection with `jq` | — |
| `state mv` | Yes | Rename, move into module | `moved` |
| `state rm` | Yes | Forget without destroying | `removed` |
| `state replace-provider` | Yes | Provider source changed | — |
| `state push` | Yes (overwrites everything) | Restore a backup | — |
| `force-unlock` | Removes lock | Stale lock after a crash | — |

## state pull and state push

### state pull

`terraform state pull` downloads the current state from the configured backend and prints it as JSON. Combine it with `jq` for quick investigations:

```bash
# Serial and lineage
terraform state pull | jq '{serial, lineage}'

# Every resource type and name
terraform state pull | jq -r '.resources[] | "\(.type).\(.name)"'
```

### state push — the most dangerous state command

`terraform state push FILE` **replaces** the entire remote state with the contents of a local file. There is no merge. Whatever is in the file becomes the truth.

Terraform protects you with two checks:

| Check | Rejects when | Example error |
|-------|--------------|---------------|
| **Lineage** | The file's lineage differs from the current state | `cannot import state with lineage "..." over unrelated state with lineage "..."` |
| **Serial** | The file's serial is lower than the current state's | `cannot import state with serial 4 over newer state with serial 7` |

Both checks are there for a reason. A lineage mismatch almost always means "you are pushing dev state into prod". A lower serial means "someone has written state since your copy was taken" — pushing would silently discard their changes, and Terraform would then lose track of whatever they created.

`-force` disables **both** checks:

```bash
terraform state push -force restored.tfstate
```

Use `-force` only when all of the following are true:

1. You have a fresh `state pull` backup of the current state.
2. You have read the file you are pushing (`jq '.serial, .lineage, (.resources | length)'`).
3. You know why the serial is lower: you are deliberately rolling back.
4. Nobody else is running Terraform against this state — announce a change freeze.

After pushing, run `terraform plan` immediately. A clean plan (or one that shows only the drift you expected) is your confirmation.

## Locks and force-unlock

### How locking works with use_lockfile

With the S3 backend and `use_lockfile = true`, every command that writes state first creates a lock object next to the state file:

```text
s3://my-tf-state/prod/network/terraform.tfstate          <- state
s3://my-tf-state/prod/network/terraform.tfstate.tflock   <- lock (only while running)
```

Terraform creates the `.tflock` object with an S3 **conditional write** (`If-None-Match`), so only one process can win. A second `plan` or `apply` fails with:

```text
Error: Error acquiring the state lock

Error message: ... (backend-specific detail: the .tflock object already exists)
Lock Info:
  ID:        3f9c2a1e-6b7d-4e8f-9a0b-1c2d3e4f5a6b
  Path:      my-tf-state/prod/network/terraform.tfstate
  Operation: OperationTypeApply
  Who:       runner@ci-host-17
  Version:   1.17.1
  Created:   2026-11-20 14:03:11.123456 +0000 UTC
```

When the run finishes, Terraform deletes the `.tflock` object. If the process is killed (CI timeout, laptop lid closed, `kill -9`), the lock stays behind.

> **Legacy note:** older configurations use `dynamodb_table` for locking. That still works but is deprecated. If you see both `use_lockfile` and `dynamodb_table`, Terraform acquires both locks during the migration period. See [Remote State & Backends](../../03-intermediate/05-remote-state-and-backends/README.md).

### Waiting instead of failing

In CI, a short wait avoids false failures when two pipelines overlap:

```bash
terraform apply -lock-timeout=5m
```

### force-unlock

If you are **certain** the lock is stale, remove it with the ID from the error message:

```bash
terraform force-unlock 3f9c2a1e-6b7d-4e8f-9a0b-1c2d3e4f5a6b
```

Before you do, check:

- The `Who` and `Created` fields — is that pipeline or person still running?
- Your CI system — is there a job still in progress for this workspace?
- Ask in the team channel. Forcing the lock while another apply is running is how state gets corrupted.

With `use_lockfile`, deleting the `.tflock` object directly (`aws s3 rm s3://my-tf-state/prod/network/terraform.tfstate.tflock`) has the same effect. Prefer `force-unlock`, which checks the lock ID matches.

> **Note:** `force-unlock` does not work for the local backend from another process — local locks are held by the operating system and released when the process exits. Never use `-lock=false` to "get around" a lock on shared state.

## Recovery Scenarios

### Scenario 1: Local state file deleted

**Symptoms:** `terraform plan` proposes creating everything; `terraform state list` is empty.

**Recovery:**

1. **Stop.** Do not apply — you would create duplicates (or fail on name conflicts).
2. Look for `terraform.tfstate.backup` in the same directory, or your own `state pull` backup.
3. Restore it: `cp terraform.tfstate.backup terraform.tfstate` (local backend) or `terraform state push backup.tfstate`.
4. If there is no backup, re-adopt every resource with `import` blocks. `terraform plan -generate-config-out=generated.tf` helps when you do not have the configuration either.

This is the strongest argument for remote state: with S3 versioning, "deleted" state is one API call away.

### Scenario 2: Corrupted state

**Symptoms:** `Error: Failed to load state` or JSON parse errors, often after someone hand-edited the file or a write was interrupted.

**Recovery:**

1. Download the current object for inspection: `terraform state pull > broken.tfstate` (or `aws s3 cp` if Terraform cannot read it).
2. Check whether it is valid JSON: `jq . broken.tfstate > /dev/null`.
3. Restore the last good version (see [restore a previous version from S3](#scenario-4-a-bad-apply-wrote-wrong-state)).

Never hand-edit state as a first resort. If you must (for example, to remove one broken resource entry), edit a copy, increment `serial`, keep `lineage` unchanged, validate with `jq`, and push it.

### Scenario 3: Accidental state rm

**Symptoms:** The plan wants to **create** something that already exists (`will be created`), often followed by a name-conflict error from AWS if applied.

**Recovery — option A (preferred): import it back**

```hcl
import {
  to = aws_s3_bucket.logs
  id = "my-logs-bucket-123"
}
```

Run `terraform plan` — it should say `1 to import, 0 to add, 0 to change`. Apply, then delete the `import` block.

**Recovery — option B: restore the backup**

```bash
terraform state push backup-20261120-140311.tfstate
# Rejected because the serial is older? Read the file, then:
terraform state push -force backup-20261120-140311.tfstate
terraform plan
```

Option A is safer because it only touches one resource. Use option B when the resource type does not support import, or when many resources were removed.

### Scenario 4: A bad apply wrote wrong state

Maybe someone applied from an old branch, ran with the wrong `-var-file`, or pushed the wrong backup. If the state bucket has **versioning** enabled, every previous state is still there.

**Step 1: Find the version you want.**

```bash
BUCKET=my-tf-state
KEY=prod/network/terraform.tfstate

aws s3api list-object-versions \
  --bucket "$BUCKET" \
  --prefix "$KEY" \
  --query 'Versions[?Key==`'"$KEY"'`].[VersionId,LastModified,Size,IsLatest]' \
  --output table
```

**Step 2: Download a candidate and inspect it.**

```bash
aws s3api get-object \
  --bucket "$BUCKET" \
  --key "$KEY" \
  --version-id "3HL4kqtJlcpXroDTDmJ+rmSpXd3dIbrHY" \
  restored.tfstate

jq '{serial, lineage, terraform_version, resources: (.resources | length)}' restored.tfstate
```

Compare it with the current state (`terraform state pull > current.tfstate`). The lineage must match. The serial will be lower — that is expected when rolling back.

**Step 3: Restore it.** You have two options:

```bash
# Option A: through Terraform (respects locking; needs -force because the serial is older)
terraform state push -force restored.tfstate

# Option B: copy the old version back on top in S3 (creates a new "latest" version)
aws s3api copy-object \
  --bucket "$BUCKET" \
  --key "$KEY" \
  --copy-source "$BUCKET/$KEY?versionId=3HL4kqtJlcpXroDTDmJ+rmSpXd3dIbrHY"
```

Option A is preferred: Terraform takes the lock while it writes. Option B bypasses locking, so make sure nobody is running Terraform. Either way, the "bad" version stays in the bucket's history, so you can undo the undo.

> **Legacy DynamoDB setups:** if the backend still uses `dynamodb_table`, Terraform also stores an MD5 digest of the state in DynamoDB. Copying an old version directly in S3 causes a "state data in S3 does not have the expected content" error until the digest is updated. `state push` handles this for you — another reason to prefer it.

**Step 4: Reconcile.** Run `terraform plan`. Anything the bad apply really created or changed in AWS will now show up as drift. Decide resource by resource whether to keep it (import or accept) or let Terraform revert it — see [Lesson 4](../04-drift-detection/README.md).

### Scenario 5: Partial apply failure

**Symptoms:** `apply` fails halfway: some resources were created, others errored.

Terraform writes state as each resource completes, so state already records what succeeded. Resources that were **created but failed afterwards** (for example, a provisioner failed, or the instance never became healthy) are marked **tainted**:

```text
# aws_instance.app is tainted, so must be replaced
-/+ resource "aws_instance" "app" {
```

**Recovery:** fix the cause (quota, IAM permission, wrong AMI) and run `terraform apply` again. Terraform continues where it stopped and replaces tainted resources. If you know a tainted object is actually fine, `terraform untaint ADDR` clears the mark.

Do **not** delete state or start over — that turns a partial failure into orphaned resources.

### Scenario 6: Resources deleted outside Terraform

**Symptoms:** someone deleted a resource in the console. Refresh notices:

```text
Note: Objects have changed outside of Terraform

  # aws_security_group.app has been deleted
  - resource "aws_security_group" "app" {
```

**Recovery:** if the resource should exist, `terraform apply` recreates it. If it was deleted on purpose, remove it from the configuration (Terraform then drops it from state with nothing to destroy). This is a form of drift; Lesson 4 covers detection.

### Scenario 7: "Provider produced inconsistent result after apply"

```text
Error: Provider produced inconsistent result after apply

When applying changes to aws_iam_role_policy_attachment.app, provider
"provider[\"registry.terraform.io/hashicorp/aws\"]" produced an unexpected
new value: Root object was present, but now absent.

This is a bug in the provider, which should be reported in the provider's own
issue tracker.
```

This means the provider returned something different from what it promised in the plan — usually eventual consistency in an AWS API, or a provider bug. The AWS-side change may or may not have happened, and the object may be missing from state.

**Recovery:**

1. Run `terraform plan`. Often a second apply simply succeeds.
2. If the plan wants to create something that already exists, `import` it.
3. Check the AWS provider's changelog and issues for the resource; upgrading the provider often fixes it.
4. If it happens repeatedly, report it with `TF_LOG=DEBUG` output (with secrets redacted).

## Recovery Runbook

### Decision flow

```mermaid
flowchart TD
    A[Something is wrong with state] --> B{Is a lock blocking you?}
    B -- Yes --> C{Is the lock holder still running?}
    C -- Yes --> D[Wait or use -lock-timeout]
    C -- No --> E[terraform force-unlock LOCK_ID]
    B -- No --> F[Freeze changes and run terraform state pull to back up]
    F --> G{Can Terraform read the state?}
    G -- No --> H[Restore last good version from S3 versioning or backup]
    G -- Yes --> I{What does the plan show?}
    I -- Creates something that exists --> J[import block, or state push of a backup]
    I -- Everything recreated --> H
    I -- Resource deleted outside Terraform --> K[apply to recreate, or remove from code]
    I -- Tainted after a failed apply --> L[Fix the cause and re-run apply]
    I -- Unexpected changes after a bad apply --> M[Restore previous version, then reconcile drift]
    H --> N[terraform plan to verify]
    J --> N
    K --> N
    L --> N
    M --> N
```

### Decision table

| Symptom | Likely cause | First action | Recovery |
|---------|--------------|--------------|----------|
| `Error acquiring the state lock` | Another run, or a crashed run | Check `Who` / `Created`, check CI | Wait, or `force-unlock LOCK_ID` |
| Plan creates **everything** | State missing, wrong key/workspace, wrong backend config | Check `terraform workspace show` and backend config | Restore from backup or S3 version |
| Plan creates **one** existing resource | Accidental `state rm`, failed import, inconsistent result | `terraform state list` | `import` block (or `state push` of backup) |
| `Failed to load state` / JSON error | Corrupted file, bad hand edit | `state pull` / `aws s3 cp` and `jq .` | Restore previous S3 version |
| Plan shows many unexpected changes after an apply | Applied from wrong branch or vars | Compare `serial` with S3 history | Restore previous version, then reconcile |
| `is tainted, so must be replaced` | Create succeeded but a later step failed | Read the original error | Fix the cause, re-run `apply` (or `untaint`) |
| `has been deleted` in refresh | Deleted outside Terraform | Ask who and why | `apply` to recreate, or remove from code |
| `Provider produced inconsistent result` | API eventual consistency or provider bug | Re-run `plan` | Re-apply, `import`, or upgrade provider |
| `state push` rejected for serial | Your file is older than current state | Confirm you intend to roll back | Back up current, `state push -force` |
| `state push` rejected for lineage | File belongs to a different state | **Stop** | Find the correct backup |

### The golden rules

1. **Freeze** — stop pipelines and tell the team before you touch state.
2. **Back up** — `terraform state pull > backup.tfstate`, every time.
3. **Preview** — `-dry-run` for `state mv` / `state rm`; read files before `state push`.
4. **Smallest fix** — fix one resource rather than replacing the whole state.
5. **Verify** — finish with `terraform plan`; expect no changes, or only the changes you can explain.
6. **Write it down** — a short incident note helps the next person and often reveals a process fix.

## Protecting State

Recovery is only possible if the history exists. Harden the state bucket so the worst case is "restore yesterday's version", not "rebuild from memory".

| Control | Protects against | How |
|---------|------------------|-----|
| **S3 versioning** | Bad writes, deletes, corruption | `aws_s3_bucket_versioning` with `status = "Enabled"` |
| **Noncurrent version lifecycle** | Unbounded storage growth | Expire old versions after e.g. 90 days, keep a minimum number |
| **MFA delete** | Permanent deletion of versions by stolen credentials | Root user only, via CLI/API (`put-bucket-versioning --mfa`) |
| **Object Lock** | Deletion of versions by anyone, for a retention period | Governance or compliance mode; must be enabled on the bucket |
| **Restricted IAM** | Humans editing prod state casually | Read-only for humans, write only for the CI role |
| **Block public access + encryption** | Leaking secrets in state | `aws_s3_bucket_public_access_block`, SSE-KMS |
| **`prevent_destroy`** | `terraform destroy` on the bootstrap stack | `lifecycle { prevent_destroy = true }` |

A state bucket with the key protections, building on the [remote backend lab](../../labs/m03-remote-backend/README.md):

```hcl
resource "aws_s3_bucket" "state" {
  bucket = "acme-terraform-state-prod"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days           = 90
      newer_noncurrent_versions = 20
    }
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
```

`newer_noncurrent_versions = 20` keeps at least the 20 most recent old versions even after 90 days, so a rarely-changed stack never loses its history.

### Least-privilege IAM for state

The CI role needs only these permissions on the state bucket (for `use_lockfile`, the lock object needs `PutObject` and `DeleteObject`):

```hcl
data "aws_iam_policy_document" "tf_state" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::acme-terraform-state-prod"]
  }

  statement {
    sid       = "ReadWriteState"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["arn:aws:s3:::acme-terraform-state-prod/prod/*"]
  }

  statement {
    sid       = "ManageLockFile"
    actions   = ["s3:DeleteObject"]
    resources = ["arn:aws:s3:::acme-terraform-state-prod/prod/*.tflock"]
  }
}
```

Note what is **missing**: `s3:DeleteObjectVersion` and `s3:PutBucketVersioning`. Even a compromised pipeline cannot destroy state history. Give humans read-only access to prod state (`s3:GetObject`, `s3:ListBucket`, `s3:ListBucketVersions`) and a separate, audited break-glass role for recovery.

## Hands-On: State Recovery Lab

Practise every recovery technique in this lesson without an AWS account:

👉 **[Lab: State Surgery, Recovery & Drift](../../labs/m06-state-recovery/README.md)**

You will back up state, recover from an accidental `state rm` with both an `import` block and `state push`, see the serial and lineage checks reject unsafe pushes, and compare `state mv` with a `moved` block. Exercise 3 of the same lab is used in Lesson 4.

## Best Practices

- **Prefer declarative blocks** (`moved`, `removed`, `import`) for planned changes; keep CLI state commands for incidents.
- **Back up before every state write** with `terraform state pull`, and treat backups as secrets.
- **Enable S3 versioning** on every state bucket from day one — it is your undo button.
- **Never use `-lock=false`** on shared state, and verify a lock is stale before `force-unlock`.
- **Read before you push** — check `serial`, `lineage`, and resource count before `state push`, and use `-force` only for deliberate rollbacks.
- **Restrict who can write state** — CI writes prod state; humans use a break-glass role.
- **Protect the state bucket itself** with `prevent_destroy`, encryption, and blocked public access.
- **Verify with `terraform plan`** after every recovery, and document what happened.

## Summary

- State maps code to real resources; when it is wrong, Terraform acts wrongly with confidence
- Use `moved`, `removed`, and `import` blocks for normal changes; use `state mv`, `state rm`, and `state push` for recovery and cross-state work
- `terraform state pull` is a universal backup; `serial` orders versions, `lineage` identifies the state
- `state push` overwrites everything; its serial and lineage checks protect you and `-force` disables both
- `use_lockfile` locks with a `.tflock` object; `force-unlock LOCK_ID` removes a stale lock
- S3 versioning lets you list, download, and restore any previous state version
- Partial failures, tainted resources, out-of-band deletions, and inconsistent-result errors usually need a re-run or an import — not a fresh state
- Harden state with versioning, lifecycle rules, MFA delete or Object Lock, least-privilege IAM, and `prevent_destroy`

## Next Steps

State is now under control. In [Lesson 4: Drift Detection & Reconciliation](../04-drift-detection/README.md) you will learn how to detect when the real world changes behind Terraform's back, and decide whether to revert, accept, or ignore it.
