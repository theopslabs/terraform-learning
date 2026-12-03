# Lesson 4: Drift Detection & Reconciliation

**Duration:** 60 minutes | **Level:** Advanced

## Table of Contents

- [What Is Drift?](#what-is-drift)
- [How Terraform Sees Drift](#how-terraform-sees-drift)
- [Refresh-Only Plans and Applies](#refresh-only-plans-and-applies)
- [Scripted Detection with -detailed-exitcode](#scripted-detection-with--detailed-exitcode)
- [Scheduled Drift Detection in GitHub Actions](#scheduled-drift-detection-in-github-actions)
- [ignore_changes: Fields Managed Elsewhere](#ignore_changes-fields-managed-elsewhere)
- [Other Detection Tools](#other-detection-tools)
- [Choosing a Reconciliation Strategy](#choosing-a-reconciliation-strategy)
- [Preventing Drift](#preventing-drift)
- [Hands-On: Detect and Reconcile Drift](#hands-on-detect-and-reconcile-drift)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## What Is Drift?

**Drift** is any difference between the real infrastructure and what Terraform last recorded in state. Your code says one thing, state says what Terraform did last time, and AWS says what is actually running. Drift is when AWS disagrees.

| Source | Example | Usually... |
|--------|---------|------------|
| **Console changes** | Someone opens port 22 on a security group "just for a minute" | Unwanted — revert |
| **Other tools** | A script, CloudFormation, or another Terraform stack edits the same resource | A design problem — pick one owner |
| **Auto-scaling** | An Auto Scaling policy changes `desired_capacity` from 2 to 6 | Expected — ignore that field |
| **AWS-managed defaults** | AWS adds a default value or normalises a policy document after creation | Harmless — fix the code to match |
| **Other systems adding metadata** | A cost or security tool adds tags such as `LastScanned` | Expected — ignore those tags |
| **Deletions** | A resource is deleted by hand or by a cleanup job | Unwanted — recreate, or remove from code |
| **Incident response** | An on-call engineer scales up an RDS instance at 3 a.m. | Intentional — accept and update the code |

Drift is dangerous because the **next** `terraform apply` will "fix" it, whether or not you want it fixed. The emergency RDS scale-up gets silently reverted on Monday's unrelated deploy.

## How Terraform Sees Drift

Every normal `terraform plan` starts with a **refresh**: Terraform asks the provider to read each resource in state and compares what it finds with the last recorded values. If anything changed, the plan begins with a note:

```text
Note: Objects have changed outside of Terraform

Terraform detected the following changes made outside of Terraform since the
last "terraform apply" which may have affected this plan:

  # aws_security_group.web has changed
  ~ resource "aws_security_group" "web" {
        id      = "sg-0abc123def4567890"
      ~ ingress = [
          + {
              + cidr_blocks = ["0.0.0.0/0"]
              + from_port   = 22
              + protocol    = "tcp"
              + to_port     = 22
                # (4 unchanged attributes hidden)
            },
            # (1 unchanged element hidden)
        ]
        name    = "web"
        # (7 unchanged attributes hidden)
    }

Unless you have made equivalent changes to your configuration, or ignored the
relevant attributes using ignore_changes, the following plan may include
actions to undo or respond to these changes.
```

The rest of the plan then shows what Terraform would do to make reality match the **code** again — in this case, remove the SSH rule.

There are three layers to keep apart:

```text
Configuration (.tf)  --plan/apply-->  Real infrastructure
        ^                                   |
        |                               refresh
        |                                   v
        +-------- compare --------  State (last known)
```

- **Normal apply**: makes reality match the configuration (reverts drift).
- **Refresh-only apply**: makes state match reality (accepts drift into state, changes nothing in AWS).
- **Changing the code**: makes the configuration match reality, so the drift stops being drift.

## Refresh-Only Plans and Applies

### terraform plan -refresh-only

Shows **only** the drift, without mixing in pending code changes:

```bash
terraform plan -refresh-only
```

```text
Note: Objects have changed outside of Terraform

  # aws_autoscaling_group.app has changed
  ~ resource "aws_autoscaling_group" "app" {
      ~ desired_capacity = 2 -> 6
        id               = "app-asg"
        # (24 unchanged attributes hidden)
    }

This is a refresh-only plan, so Terraform will not take any actions to undo
these. If you were expecting these changes then you can apply this plan to
record the updated values in the Terraform state without changing any remote
objects.
```

This is the right command for detection: a normal plan's output also contains changes that someone merged but has not applied yet, which are not drift.

### terraform apply -refresh-only

Accepts reality into state, without touching any infrastructure:

```bash
terraform apply -refresh-only
```

Use it when the drift is correct and you want state to reflect it, for example after you have confirmed an out-of-band change was intentional. Two things to remember:

- **It does not change your code.** If the configuration still says `desired_capacity = 2`, the next normal plan proposes `6 -> 2`. Accepting drift is usually a two-step job: `apply -refresh-only` **and** update the `.tf` files (or add `ignore_changes`).
- **Deleted resources are dropped from state.** If refresh finds an object gone, accepting the refresh removes it from state. The next normal plan will propose creating it again.

> **Older syntax:** `terraform refresh` does the same as `terraform apply -refresh-only -auto-approve`, but without showing you what will change first. It is deprecated; use `apply -refresh-only` so you can review the changes.

### Normal apply — revert to code

```bash
terraform plan    # review: the plan should undo only the drift you expect
terraform apply
```

This is the default answer for unauthorised console changes: the code is the source of truth, and the apply puts it back.

### Refresh behaviour varies by resource

The provider decides how a change shows up. Most AWS resources report attribute-level changes (`~ has changed`). Some resources cannot tell "modified" from "gone". In the lab, editing a `local_file` on disk is reported as **`has been deleted`**, because the `local` provider only checks whether a file with the expected content hash exists. Always read refresh output closely before acting on it.

## Scripted Detection with -detailed-exitcode

By default `plan` exits `0` whether or not there are changes. Add `-detailed-exitcode` for scripts and CI:

| Exit code | Meaning |
|-----------|---------|
| `0` | Success, no changes — no drift |
| `1` | Error (credentials, syntax, provider failure) |
| `2` | Success, **changes present** — drift detected |

```bash
terraform plan -refresh-only -detailed-exitcode -input=false -no-color > drift.txt
rc=$?

case "$rc" in
  0) echo "No drift" ;;
  2) echo "Drift detected"; cat drift.txt ;;
  *) echo "Drift check failed"; exit 1 ;;
esac
```

Treat `1` as a failure of the check itself, not as "no drift" — expired credentials should page someone too.

> **Note:** With `-refresh-only`, exit code `2` can also be caused by output values that changed. If you see drift reports with no resource changes, look at the `Changes to Outputs` section.

## Scheduled Drift Detection in GitHub Actions

Drift you find on Monday morning is much cheaper than drift you find in the middle of a deploy. Run a refresh-only plan on a schedule and open an issue when it finds something. This builds on the OIDC setup from [CI/CD with Terraform](../../05-advanced/03-cicd-with-terraform/README.md) and the [m05-ci lab](../../labs/m05-ci/README.md).

```yaml
# .github/workflows/drift-detection.yml
name: Drift detection

on:
  schedule:
    - cron: "0 6 * * 1-5" # 06:00 UTC, Monday to Friday
  workflow_dispatch: {}

permissions:
  contents: read
  id-token: write # OIDC to AWS
  issues: write   # open a drift issue

concurrency:
  group: drift-${{ github.ref }}
  cancel-in-progress: false

jobs:
  drift:
    name: Drift (${{ matrix.stack }})
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        stack: [network, app]
    defaults:
      run:
        working-directory: stacks/${{ matrix.stack }}

    steps:
      - name: Checkout
        uses: actions/checkout@v4

      - name: Setup Terraform
        uses: hashicorp/setup-terraform@v3
        with:
          terraform_version: 1.17.2
          terraform_wrapper: false # keep the real exit code

      - name: Configure AWS credentials (OIDC, read-only role)
        uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: ${{ vars.AWS_DRIFT_ROLE_ARN }}
          aws-region: ${{ vars.AWS_REGION }}
          role-session-name: gha-drift-${{ matrix.stack }}

      - name: Init
        run: terraform init -input=false -no-color

      - name: Refresh-only plan
        id: plan
        run: |
          set +e
          terraform plan -refresh-only -detailed-exitcode -input=false -no-color -lock=false > drift.txt 2>&1
          rc=$?
          set -e
          echo "exitcode=$rc" >> "$GITHUB_OUTPUT"
          cat drift.txt
          if [ "$rc" -eq 1 ]; then
            echo "::error::Drift check failed for ${{ matrix.stack }}"
            exit 1
          fi

      - name: Open or update drift issue
        if: steps.plan.outputs.exitcode == '2'
        env:
          GH_TOKEN: ${{ github.token }}
          STACK: ${{ matrix.stack }}
        run: |
          title="Drift detected: ${STACK}"
          {
            echo "Scheduled refresh-only plan found drift in \`${STACK}\`."
            echo
            echo "Run: ${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
            echo
            echo '```text'
            tail -c 60000 drift.txt
            echo '```'
          } > body.md

          existing=$(gh issue list --state open --label drift --search "\"${title}\" in:title" --json number --jq '.[0].number')
          if [ -n "$existing" ]; then
            gh issue comment "$existing" --body-file body.md
          else
            gh issue create --title "$title" --label drift --body-file body.md
          fi
```

Design notes:

- **Read-only role.** Drift detection never needs write access to infrastructure. Give the job a role with `ReadOnlyAccess` (plus `s3:GetObject` on the state). If someone changes the workflow to run `apply`, it fails.
- **`-lock=false` is acceptable here** because a refresh-only *plan* never writes state, and taking the lock would make the scheduled check block (or be blocked by) real deploys. Never use `-lock=false` for anything that writes.
- **`terraform_wrapper: false`.** The setup-terraform wrapper intercepts output; disabling it keeps the plain exit code simple to read.
- **One issue per stack.** Searching for an open issue first avoids a new issue every morning. Create the `drift` label once in the repository.
- **Notify where people look.** Swap the issue step for a Slack webhook or a page if drift in production should wake someone up.

## ignore_changes: Fields Managed Elsewhere

Some attributes are **supposed** to change outside Terraform. Tell Terraform to stop fighting over them with `lifecycle { ignore_changes }`.

### Auto Scaling desired capacity

```hcl
resource "aws_autoscaling_group" "app" {
  name             = "app-asg"
  min_size         = 2
  max_size         = 10
  desired_capacity = 2 # starting value only; scaling policies own it afterwards

  vpc_zone_identifier = var.private_subnet_ids

  launch_template {
    id      = aws_launch_template.app.id
    version = "$Latest"
  }

  lifecycle {
    ignore_changes = [desired_capacity]
  }
}
```

Without this, every apply would reset the group to 2 instances — in the middle of a traffic spike.

### Tags added by other systems

You can ignore individual map keys:

```hcl
resource "aws_instance" "app" {
  ami           = data.aws_ami.al2023.id
  instance_type = "t3.micro"

  tags = {
    Name = "app"
  }

  lifecycle {
    ignore_changes = [tags["LastPatched"], tags["BackupPlan"]]
  }
}
```

For tags that other systems add across **many** resources, configure the AWS provider once instead of repeating `ignore_changes` everywhere:

```hcl
provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      ManagedBy = "terraform"
    }
  }

  ignore_tags {
    keys         = ["LastScanned"]
    key_prefixes = ["aws:", "cost-tool:"]
  }
}
```

### The dangers of ignore_changes

`ignore_changes` is a scalpel, not a broom:

- **It also ignores your own code.** After creation, changing `desired_capacity` in the `.tf` file does nothing. The code now lies about what is deployed.
- **`ignore_changes = all` hides everything**, including security-relevant drift. Avoid it except for resources that Terraform only bootstraps.
- **It hides real drift on that attribute forever.** If you ignore `ingress` on a security group, nobody will notice port 22 being opened.
- **It only affects updates.** It does not help when the provider reports an object as deleted or when an attribute change forces replacement for other reasons.
- **Leave a comment** explaining who owns the ignored attribute and why.

## Other Detection Tools

| Tool | What it adds | Scope |
|------|--------------|-------|
| **HCP Terraform health assessments** | Built-in scheduled drift detection and continuous validation of `check` blocks for each workspace, with notifications. Availability depends on your HCP Terraform plan. | Terraform-managed resources |
| **AWS Config** | Records every configuration change with a timeline and evaluates rules (for example "security groups must not allow 0.0.0.0/0 on port 22") in near real time | All supported resources, including those Terraform does not manage |
| **AWS CloudTrail** | Tells you **who** made the change and when — essential for the "why" conversation | All API calls |
| **Scheduled refresh-only plan** (this lesson) | Exactly the drift Terraform would act on, using your own code | Terraform-managed resources |

They complement each other: Terraform tells you what differs from the code, Config tells you what changed and whether it breaks a rule, and CloudTrail tells you who did it.

## Choosing a Reconciliation Strategy

| Situation | Strategy | How |
|-----------|----------|-----|
| Unauthorised or accidental change (console click, debugging leftover) | **Revert** | `terraform apply` |
| Intentional change that should become the new standard (incident fix, tuned setting) | **Accept** | Update the `.tf` code to match; plan shows no changes; optionally `apply -refresh-only` first |
| Attribute legitimately owned by another system (ASG capacity, scanner tags) | **Ignore** | `lifecycle { ignore_changes = [...] }` or provider `ignore_tags` |
| Resource created outside Terraform that should be managed | **Import** | `import` block plus matching `resource` block |
| Resource deleted on purpose | **Remove** | Delete it from the code (or a `removed` block if it is still in state) |
| Resource deleted by mistake | **Recreate** | `terraform apply` |
| Resource managed by two tools | **Fix ownership** | Pick one owner; remove it from the other tool |

When unsure, **talk to whoever made the change before you revert it**. CloudTrail tells you who that was.

## Preventing Drift

Detection tells you about drift after it happens. These controls stop most of it:

- **Make Terraform the only writer.** Give humans read-only console access in production. Changes go through pull requests and the CI role.
- **Break-glass access for emergencies** — a separate, audited role, followed by a pull request that codifies whatever was changed.
- **Tag everything** with `ManagedBy = terraform` (the provider `default_tags` block above does this automatically), so people and policies can tell what not to touch.
- **Guardrails in IAM or SCPs.** Deny writes to Terraform-managed resources for everyone except the pipeline role:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "DenyChangesToTerraformManagedEC2",
      "Effect": "Deny",
      "Action": [
        "ec2:AuthorizeSecurityGroupIngress",
        "ec2:RevokeSecurityGroupIngress",
        "ec2:ModifyInstanceAttribute",
        "ec2:TerminateInstances"
      ],
      "Resource": "*",
      "Condition": {
        "StringEquals": {
          "aws:ResourceTag/ManagedBy": "terraform"
        },
        "ArnNotLike": {
          "aws:PrincipalArn": [
            "arn:aws:iam::*:role/terraform-ci-*",
            "arn:aws:iam::*:role/break-glass-admin"
          ]
        }
      }
    }
  ]
}
```

As a Service Control Policy in AWS Organizations, this applies to every principal in the member accounts, including administrators. Test SCPs in a sandbox account first: not every action supports `aws:ResourceTag`, and an overly broad deny can lock out your own pipeline. Also protect the `ManagedBy` tag itself (deny `ec2:DeleteTags` / `ec2:CreateTags` on that key for non-pipeline roles), or someone can remove the tag and then make their change.

- **Detect what slips through** with the scheduled workflow above, and review drift issues like any other incident.

## Hands-On: Detect and Reconcile Drift

Exercise 3 of the state recovery lab simulates drift on a local file — no AWS account needed:

👉 **[Lab: State Surgery, Recovery & Drift](../../labs/m06-state-recovery/README.md)**

You will edit a Terraform-managed file by hand, detect the change with `terraform plan -refresh-only -detailed-exitcode` (exit code `2`), compare accepting the drift with `apply -refresh-only` against reverting it with `apply`, and see why `ignore_changes` does not help when a provider reports an object as deleted.

## Best Practices

- **Run drift detection on a schedule** with `plan -refresh-only -detailed-exitcode`, and alert on exit code `2` **and** on `1`.
- **Use a read-only role** for drift checks.
- **Investigate before reverting** — check CloudTrail and ask the person who made the change.
- **Accept drift in code**, not only in state; `apply -refresh-only` alone just postpones the revert.
- **Use `ignore_changes` narrowly**, per attribute or per tag key, with a comment explaining the owner.
- **Prefer provider-level `ignore_tags`** for tags added by organisation-wide tools.
- **Prevent drift** with read-only console access, `ManagedBy` tags, and IAM or SCP guardrails.
- **Fix ownership conflicts** — one resource, one tool.

## Summary

- Drift is any difference between real infrastructure and Terraform's state; the next apply will "fix" it whether you want it or not
- `terraform plan -refresh-only` shows only drift; `apply -refresh-only` accepts it into state; a normal `apply` reverts reality to the code
- `-detailed-exitcode` returns `0` (no changes), `1` (error), or `2` (changes) — the basis of scripted detection
- A scheduled GitHub Actions workflow with OIDC and a read-only role can open an issue whenever drift appears
- `lifecycle { ignore_changes }` and provider `ignore_tags` handle attributes owned by other systems, but hide changes to those attributes forever
- HCP Terraform health assessments, AWS Config, and CloudTrail complement Terraform's own detection
- Prevention beats detection: limit console write access, tag resources `ManagedBy = terraform`, and enforce it with IAM or SCPs

## Next Steps

You can now keep state healthy and real infrastructure in line with your code. In [Lesson 5: Ephemeral Values & Write-only Arguments](../05-ephemeral-values/README.md) you will learn how to keep secrets out of state entirely.
