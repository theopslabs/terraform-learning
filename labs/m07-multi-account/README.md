# Lab: Multi-Account Guard Rails

**Module:** 7 | **Lesson:** 1 | **Time:** 45-60 minutes | **Cost:** $0

## Goal

Build the smallest honest version of a multi-account Terraform setup: a cross-account **deploy role** protected by an `ExternalId`, a **permission boundary** that caps whatever that role can ever be granted, a policy composed with `source_policy_documents`, a second provider configuration that **assumes** the role, and a **guard rail** that refuses to plan against the wrong AWS account.

The lab creates IAM roles and policies only. There is no compute, no NAT gateway and no database, so it costs **$0** and nothing keeps running after you leave it.

It is designed to work in a **single AWS account**, because that is what most learners have. Everything you write here is the same code a two-account setup uses; only two variables change. The [One account vs two](#one-account-vs-two) section spells out exactly what differs.

Lesson: [Multi-Account AWS](../../07-aws-professional/01-multi-account/README.md)

## What you will learn

- Why a `precondition` on the resolved account ID is the cheapest safety net in multi-account Terraform
- How a trust policy combines a principal, `sts:AssumeRole`, `sts:ExternalId` and `aws:PrincipalOrgID`
- How `aws_iam_policy_document` composes documents with `source_policy_documents`, and what happens to statements that share a `Sid`
- What a permission boundary does and does not do
- How `provider "aws" { alias = "target" assume_role { ... } }` consumes a role, and why its configuration may not depend on resource attributes
- How `mock_provider` and `override_resource` let `terraform test` prove all of this offline with no credentials

## Before you start

- Terraform 1.11+ (`terraform version`)
- One AWS account with permission to create IAM roles and policies
- Your account ID: `aws sts get-caller-identity --query Account --output text`
- No budget alarm is needed; the lab creates no billable resources

You can run `terraform test` with **no AWS credentials at all**.

## Files

| Path | Purpose |
|------|---------|
| `versions.tf` | Terraform and AWS provider constraints |
| `providers.tf` | The default provider and the aliased `aws.target` provider that assumes the deploy role |
| `variables.tf` | Inputs, including `expected_account_id` and the validation on it |
| `main.tf` | Guard rail, trust policy, boundary policy, composed deploy policy, role, verification data source and `check` block |
| `outputs.tf` | Account IDs, role and policy ARNs, and the merged policy JSON |
| `terraform.tfvars.example` | Sample inputs; copy to `terraform.tfvars` |
| `tests/multi_account.tftest.hcl` | Nine offline tests using `mock_provider` |

## What gets created

| Address | Resource | Purpose |
|---------|----------|---------|
| `terraform_data.account_guard` | Built-in, no provider | Carries the account precondition |
| `aws_iam_policy.boundary` | Managed policy | Permission boundary for delegated roles |
| `aws_iam_policy.deploy` | Managed policy | What the deploy role may do |
| `aws_iam_role.deploy` | Role | Assumed by the `aws.target` provider |
| `aws_iam_role_policy_attachment.deploy` | Attachment | Joins the two |

## Run it

The lab applies in two passes, because the `aws.target` provider cannot assume a role that does not exist yet.

```bash
cd labs/m07-multi-account
cp terraform.tfvars.example terraform.tfvars

# Put your real account ID in terraform.tfvars
aws sts get-caller-identity --query Account --output text

terraform init
terraform apply
```

Then turn on the verification pass, which actually assumes the role:

```bash
terraform apply -var='verify_target_account=true'
```

## Expected output

The first apply:

```text
Apply complete! Resources: 4 added, 0 changed, 0 destroyed.

Outputs:

boundary_policy_arn      = "arn:aws:iam::111122223333:policy/m07-lab-boundary"
caller_account_id        = "111122223333"
deploy_role_arn          = "arn:aws:iam::111122223333:role/m07-lab-deploy"
deploy_role_arn_expected = "arn:aws:iam::111122223333:role/m07-lab-deploy"
assumed_account_id       = null
```

`deploy_role_arn` and `deploy_role_arn_expected` must be identical. The first is what Terraform created; the second is what the provider configuration was built from. If they ever disagree, the aliased provider is pointing at a role that does not exist.

The second apply reads a caller identity through the assumed role:

```text
data.aws_caller_identity.target: Reading...
data.aws_caller_identity.target: Read complete after 1s [id=111122223333]

Apply complete! Resources: 0 added, 0 changed, 0 destroyed.

Outputs:

assumed_account_id = "111122223333"
```

Inspect the merged policy to see what `source_policy_documents` produced:

```bash
terraform output -raw deploy_policy_json | jq '.Statement[].Sid'
```

```text
"ReadOnlyDiscovery"
"ReadRemoteState"
"DenyWorkOutsideAllowedRegions"
```

There is exactly **one** `ReadRemoteState` statement. `deploy_base` declared it with `s3:GetObject`, and the document that sourced it declared the same `Sid` with `GetObject`, `PutObject` and `DeleteObject`. A statement with a matching `Sid` **replaces** the one it came from rather than being appended, which is how you override a published base policy without editing it.

## Run the tests

```bash
terraform test
```

```text
tests/multi_account.tftest.hcl... in progress
  run "names_use_the_prefix"... pass
  run "role_arn_matches_the_provider_configuration"... pass
  run "target_account_id_overrides_the_default"... pass
  run "boundary_is_attached_to_the_role"... pass
  run "verification_is_skipped_by_default"... pass
  run "wrong_account_is_rejected"... pass
  run "expected_account_id_must_be_twelve_digits"... pass
  run "short_external_id_is_rejected"... pass
  run "assumed_account_mismatch_warns"... pass
tests/multi_account.tftest.hcl... tearing down
tests/multi_account.tftest.hcl... pass

Success! 9 passed, 0 failed.
```

Three details in the test file are worth reading:

- There are **two** `mock_provider "aws"` blocks. A mock is per provider *configuration*, so the aliased `aws.target` provider needs its own, with `alias = "target"`.
- `mock_data "aws_iam_policy_document"` returns a fixed, valid JSON string. Without it, the mock would invent a random value for `json` and `aws_iam_policy` would reject it with `contains an invalid JSON policy`.
- `boundary_is_attached_to_the_role` uses `override_resource` with `override_during = plan`, because a policy ARN is `(known after apply)` and a `command = plan` assertion cannot compare unknown values.

## One account vs two

Everything in this lab is written the way a real cross-account stack is written. In a single account the trust relationship is a loop: the account trusts itself, and the role you assume is in the account you already are in. That is a slightly odd thing to do in production, but it exercises every mechanism.

| Thing | This lab (one account) | Real two-account setup |
|-------|------------------------|------------------------|
| `expected_account_id` | Your only account | The **management / shared-services** account the pipeline runs from |
| `target_account_id` | Empty, so it falls back to `expected_account_id` | The **workload** account ID (`prod`, `staging`, ...) |
| Where `aws_iam_role.deploy` is created | By the default provider, in your account | By a bootstrap stack run **inside** the workload account, usually once per account |
| Trust policy principal | `arn:aws:iam::<you>:root` | `arn:aws:iam::<management-account>:root`, or the specific CI role ARN |
| `aws.target` provider | Assumes a role in the same account | Assumes a role across the account boundary |
| Backend | Local state | S3 bucket in the shared-services account, with `use_lockfile = true` and a bucket policy allowing the workload accounts' roles |
| `organization_id` | Usually unset | Set, so `aws:PrincipalOrgID` blocks principals outside the organization |

To convert this lab into the real thing:

1. Split it into two root modules. The first (`bootstrap/`) creates the role and boundary and runs with credentials **of the workload account**. The second (`stack/`) runs with management-account credentials and only ever uses the `aws.target` provider.
2. In `bootstrap/`, change the trust principal from `data.aws_caller_identity.current.account_id` to a `management_account_id` variable.
3. In `stack/`, set `target_account_id` to the workload account and keep `expected_account_id` pointed at the management account, so the guard rail still checks the credentials the pipeline starts with.
4. Give every environment its own directory and its own state key: one stack per account per environment.

## Break it

### 1. Point the guard rail at the wrong account

```bash
terraform plan -var='expected_account_id=999988887777'
```

```text
Error: Resource precondition failed

  on main.tf line 37, in resource "terraform_data" "account_guard":
  37:       condition     = data.aws_caller_identity.current.account_id == var.expected_account_id

Wrong AWS account. Credentials resolve to 111122223333 but expected_account_id
is 999988887777. Switch your AWS profile instead of changing the variable.
```

Read what did **not** happen: there is no plan at all. A failed precondition aborts the whole run, so no IAM resource was even evaluated. That is the behaviour you want from a guard rail. Notice also that the fix is to change your credentials, not the variable; the error message says so on purpose, because the obvious "fix" of editing the variable defeats the entire control.

### 2. Break the ExternalId handshake

Apply once, then assume the role with the wrong handshake:

```bash
terraform apply -var='verify_target_account=true' -var='external_id=wrong-handshake-value'
```

The provider gets `AccessDenied` from `sts:AssumeRole`. The trust policy requires `sts:ExternalId` to equal the stored value, and the new value is also written into the role, so expect to run `terraform apply` twice to settle: once to update the trust policy, once for the assumption to succeed. This is exactly why an `ExternalId` is a *handshake* and not a secret rotation mechanism.

### 3. Watch the check block warn instead of fail

```bash
terraform plan -var='verify_target_account=true' -var='target_account_id=444455556666'
```

The provider now tries to assume a role in an account you do not own, so you get an STS error. Comment out the `assume_role` block in `providers.tf` and re-run to see the softer version: the plan succeeds and the `check` block prints a warning that the assumed session landed in the wrong account. A `check` is for observations; a `precondition` is for stop conditions. Put the account guard in a precondition.

### 4. Hit the permission boundary

```bash
aws iam create-role \
  --role-name m07-lab-child \
  --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"AWS":"'"$(aws sts get-caller-identity --query Account --output text)"'"},"Action":"sts:AssumeRole"}]}' \
  --permissions-boundary "$(terraform output -raw boundary_policy_arn)"
```

Attach `AdministratorAccess` to `m07-lab-child`, then try to use it to create an IAM user. It fails: the boundary's explicit `Deny` on `iam:CreateUser` wins over the `Allow`. The boundary did not grant anything, it only lowered the ceiling. Delete the role when you are done:

```bash
aws iam delete-role --role-name m07-lab-child
```

### 5. Make the region deny visible

```bash
terraform output -raw deploy_policy_json | jq '.Statement[] | select(.Sid=="DenyWorkOutsideAllowedRegions")'
```

The statement uses `NotAction` for global services. Remove `iam` from `local.global_services` in `main.tf`, re-apply, and the deploy role can no longer call IAM at all, because IAM requests carry no `aws:RequestedRegion` and `StringNotEquals` is true for a missing key. That missing-key behaviour is the single most common way a region deny locks people out of their own account.

### 6. Make a test fail

In `tests/multi_account.tftest.hcl`, change the mocked target account to `444455556666` in the aliased `mock_provider`. The `assumed_account_mismatch_warns` run now reports `Missing expected failure`, which proves the test really depended on the check block. Change it back.

## Cleanup

```bash
terraform destroy
terraform state list   # should print nothing
rm -rf .terraform terraform.tfstate* terraform.tfvars
```

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `Wrong AWS account` on the very first plan | Put your real account ID in `terraform.tfvars`; do not change the precondition |
| `NoCredentialProviders` on `terraform apply` | Run `aws sts get-caller-identity` first; `terraform test` is the only command that needs no credentials |
| `AccessDenied` when `verify_target_account = true` | The role does not exist yet. Apply once with the default `false`, then turn it on |
| `AccessDenied` mentioning `sts:ExternalId` | `external_id` differs from the value stored in the trust policy. Re-apply to update the role first |
| `Provider configuration ... depends on resource attributes` | Something in `providers.tf` references a resource. Provider configurations may only use variables, locals and constants |
| `"policy" contains an invalid JSON policy` during `terraform test` | A `mock_data "aws_iam_policy_document"` block is missing, so `json` is a random string |
| `Unknown condition value` in a test | The asserted attribute is `(known after apply)`. Add an `override_resource` with `override_during = plan` |
| `EntityAlreadyExists` on apply | A previous run left the role behind. Change `name_prefix`, or delete the old role |

## Next

Continue to [Lesson 2: IAM Deep Dive](../../07-aws-professional/02-iam-deep-dive/README.md).
