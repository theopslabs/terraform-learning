# Lab: Custom Conditions & Contracts

**Module:** 6 | **Lesson:** 1 | **Time:** 45–60 minutes | **Cost:** $0

## Goal

Build a small "service config generator" that protects itself with every kind of custom condition Terraform offers: variable validation (including a rule that reads another variable), a precondition, two postconditions, and a `check` block. You will then break each rule on purpose, read the error, and prove the rules with `terraform test`.

The lab uses the `local` and `random` providers only. It needs no AWS credentials and creates nothing in the cloud. The same blocks work unchanged on AWS resources such as `aws_instance` or `aws_s3_bucket`.

Lesson: [Custom Conditions & Contracts](../../06-advanced-language-ops/01-custom-conditions/README.md)

## What you will learn

- How `validation` blocks reject bad input before Terraform plans anything
- How a cross-variable validation enforces rules such as "prod needs 2+ replicas" (Terraform 1.9+)
- How a `precondition` checks an assumption about data from somewhere else
- How a `postcondition` uses `self` to check the result of a resource or data source
- How a `check` block reports problems as warnings without blocking a run
- How `expect_failures` in `terraform test` proves that each rule fires

## Before you start

- Terraform 1.11+ (`terraform version`)
- No AWS credentials required
- Completed [m05-terraform-test](../m05-terraform-test/README.md) or know the basics of `terraform test`

## Files

| Path | Purpose |
|------|---------|
| `versions.tf` | Terraform and provider constraints (`local`, `random`) |
| `variables.tf` | Inputs with single-variable and cross-variable validation |
| `main.tf` | Data source postcondition, resource precondition and postcondition, `check` block |
| `outputs.tf` | Port, file path, and service URL |
| `terraform.tfvars.example` | Sample inputs; copy to `terraform.tfvars` |
| `config/platform.json` | Limits "published by the platform team" (read by a data source) |
| `config/certificate.json` | Simulated certificate status that the `check` block watches |
| `tests/conditions.tftest.hcl` | Nine offline tests, seven of them use `expect_failures` |
| `tests/fixtures/` | Broken inputs used by the tests and the "Break it" steps |

## Where each condition lives

| Rule | Kind | Runs during | Blocks the run? |
|------|------|-------------|-----------------|
| `service_name` format, `environment` allowed values | `validation` | Plan, before anything else | Yes |
| `replicas >= 2` in prod, `enable_tls` in prod | Cross-variable `validation` | Plan, before anything else | Yes |
| `port_range.min < port_range.max` | `validation` on an object | Plan, before anything else | Yes |
| `platform.json` has `max_replicas` | `postcondition` on `data.local_file.platform` | Plan (when the data is read) | Yes |
| `replicas <= max_replicas` | `precondition` on `local_file.service_config` | Plan, before the resource is planned | Yes |
| Allocated port is not reserved | `postcondition` on `random_integer.port` | Plan if `result` is known, otherwise apply | Yes |
| Certificate has not expired | `check` block with a scoped data source | End of plan and apply | No, warning only |

## Run it

```bash
cd labs/m06-custom-conditions
cp terraform.tfvars.example terraform.tfvars
terraform init
terraform apply
```

## Expected output

```text
random_integer.port: Creating...
random_integer.port: Creation complete after 0s [id=8930]
local_file.service_config: Creating...
local_file.service_config: Creation complete after 0s [id=...]
data.local_file.certificate: Reading...
data.local_file.certificate: Read complete after 0s [id=...]

Apply complete! Resources: 2 added, 0 changed, 0 destroyed.

Outputs:

config_file = "./out/orders-dev.json"
port = 8930
service_url = "http://orders.dev.internal:8930"
```

The port is always `8930` for `orders` in `dev` because `random_integer.port` uses `seed = "orders-dev"`. A fixed seed makes the "Break it" steps repeatable.

Now run `terraform plan`. It reports `0 to add, 0 to change, 0 to destroy`, but it also shows this:

```text
  # data.local_file.certificate will be read during apply
  # (config will be reloaded to verify a check block)
```

That is normal. Data sources inside a `check` block are always read again at the end of apply so the assertion reflects the latest reality.

## Run the tests

```bash
terraform test
```

```text
tests/conditions.tftest.hcl... in progress
  run "valid_dev_configuration"... pass
  run "valid_prod_configuration"... pass
  run "rejects_unknown_environment"... pass
  run "prod_requires_two_replicas"... pass
  run "prod_requires_tls"... pass
  run "replicas_above_platform_limit"... pass
  run "broken_platform_file"... pass
  run "allocated_port_is_reserved"... pass
  run "expired_certificate_warns"... pass
tests/conditions.tftest.hcl... tearing down
tests/conditions.tftest.hcl... pass

Success! 9 passed, 0 failed.
```

Every run uses `command = plan`, so the tests never write files. Two details are worth reading in the test file:

- `expect_failures = [local_file.service_config]` points at the **resource** that owns the precondition, and `[check.certificate_not_expired]` points at a check block.
- `allocated_port_is_reserved` uses `override_resource` with `override_during = plan` (Terraform 1.11+) to pretend the random provider picked port 8080. Without it, `result` is unknown during plan and the postcondition could not be evaluated.

## Break it

Trigger each condition yourself. Run every command from the lab directory after the first apply. Read the full error each time: notice that Terraform prints the values it used, then your `error_message`.

### 1. Single-variable validation

```bash
terraform plan -var='environment=production'
```

```text
Error: Invalid value for variable

  on variables.tf line 11:
  11: variable "environment" {
    ├────────────────
    │ var.environment is "production"

environment must be one of: dev, staging, prod. Got: "production".
```

Try `-var='service_name=Orders_API'` as well.

### 2. Cross-variable validation

```bash
terraform plan -var='environment=prod' -var='enable_tls=true'
```

```text
Error: Invalid value for variable

  on terraform.tfvars line 4:
   4: replicas     = 1
    ├────────────────
    │ var.environment is "prod"
    │ var.replicas is 1

prod needs at least 2 replicas for high availability. Got 1.

This was checked by the validation rule at variables.tf:33,3-13.
```

Terraform points at the line in `terraform.tfvars` that set the rejected value. The rule lives on `var.replicas` but reads `var.environment`. Before Terraform 1.9 that was an error, and teams had to move rules like this into preconditions. Now run `terraform plan -var='environment=prod' -var='replicas=2'` and predict which variable fails next.

### 3. Precondition

```bash
terraform plan -var='replicas=10'
```

```text
Error: Resource precondition failed

  on main.tf line 60, in resource "local_file" "service_config":
  60:       condition     = var.replicas <= local.platform.max_replicas
    ├────────────────
    │ local.platform.max_replicas is 5
    │ var.replicas is 10

replicas (10) exceeds the platform limit of 5 set in config/platform.json.
```

A validation block could not do this job well: the limit comes from a file (in real life, an SSM parameter or remote state) that another team owns. Edit `config/platform.json`, set `"max_replicas": 10`, and the same plan succeeds. Put it back to `5` afterwards.

### 4. Postcondition on a data source

```bash
terraform plan -var='platform_config_file=tests/fixtures/broken-platform.json'
```

```text
Error: Resource postcondition failed

  on main.tf line 10, in data "local_file" "platform":
  10:       condition     = try(jsondecode(self.content).max_replicas >= 1, false)
    ├────────────────
    │ self.content is "{\n  \"owner\": \"platform-team\"\n}\n"

tests/fixtures/broken-platform.json must be valid JSON with "max_replicas" set
to 1 or more.
```

Without this postcondition, the failure would be a confusing "Unsupported attribute" error deep inside a `locals` block.

### 5. Postcondition on a resource

Mark the allocated port as reserved:

```bash
terraform plan -var='reserved_ports=[8080, 8930]'
```

```text
Error: Resource postcondition failed

  on main.tf line 34, in resource "random_integer" "port":
  34:       condition     = !contains(var.reserved_ports, self.result)
    ├────────────────
    │ self.result is 8930
    │ var.reserved_ports is list of number with 2 elements

Allocated port 8930 is in reserved_ports. Change port_range or the seed
inputs.
```

This failed during **plan** because the port already exists in state, so `self.result` is known. Now see the apply-time behavior:

```bash
terraform destroy -auto-approve
terraform apply -var='reserved_ports=[8930]'
terraform state list
```

The port is created, then the postcondition fails and `local_file.service_config` is **skipped**. `terraform state list` still shows `random_integer.port`: a postcondition does not roll back the object it checks, it only stops everything that depends on it. Run `terraform apply` without the override to finish (`1 to add`).

### 6. Check block

```bash
terraform plan -var='certificate_status_file=tests/fixtures/expired-certificate.json'
```

```text
Plan: 0 to add, 0 to change, 0 to destroy.

Warning: Check block assertion failed

  on main.tf line 78, in check "certificate_not_expired":
  78:     condition     = timecmp(jsondecode(data.local_file.certificate.content).expires_at, plantimestamp()) > 0
...
The TLS certificate in tests/fixtures/expired-certificate.json has expired.
Renew it before the next release.
```

It is a **warning**, and the plan still succeeds. Now point the check at a file that does not exist:

```bash
terraform plan -var='certificate_status_file=config/missing.json'
```

Even the data source read error is downgraded to a warning, because the data source is scoped to the check block. A normal data source would fail the whole plan.

### 7. Make a test fail

In `tests/conditions.tftest.hcl`, change `result = 8080` to `result = 8081` in the `allocated_port_is_reserved` run and run `terraform test`. You get `Missing expected failure`, which proves the test really checks the postcondition. Change it back.

## Cleanup

```bash
terraform destroy
terraform state list   # should print nothing
rm -rf out terraform.tfvars
```

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| A validation that reads another variable fails with an invalid reference error | Your Terraform is older than 1.9. Cross-variable validation needs 1.9+; the course requires 1.11+ |
| `Unsupported argument; override_during` | Upgrade to Terraform 1.11+ |
| Test fails with `Unknown condition value` | The assertion reads a value that is only known after apply. Assert on known values, or add an override with `override_during = plan` |
| Postcondition passed in plan but failed in apply | The checked attribute was `(known after apply)` during plan, so Terraform deferred the check to apply |
| `variable "service_name" is not set` | Copy `terraform.tfvars.example` to `terraform.tfvars`, or pass `-var='service_name=orders'` |
| The port is not `8930` | You changed `service_name` or `environment`; the seed depends on both |

## Next

Continue to [Lesson 2: Refactoring at Scale](../../06-advanced-language-ops/02-refactoring-at-scale/README.md) and the [m06-refactor-at-scale](../m06-refactor-at-scale/README.md) lab.
