# Lesson 5: Core Terraform Workflow

**Duration:** 90 minutes | **Level:** Beginner

## Table of Contents

- [The Core Workflow](#the-core-workflow)
- [Visual Workflow Diagram](#visual-workflow-diagram)
- [terraform init](#terraform-init)
- [Files Terraform Creates](#files-terraform-creates)
- [terraform plan](#terraform-plan)
- [Plan Exit Codes and Saved Plans](#plan-exit-codes-and-saved-plans)
- [terraform apply](#terraform-apply)
- [terraform destroy](#terraform-destroy)
- [Additional Useful Commands](#additional-useful-commands)
- [Understanding the Workflow in Practice](#understanding-the-workflow-in-practice)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Module 1 Wrap-up](#module-1-wrap-up)
- [Next Steps](#next-steps)

## The Core Workflow

Terraform follows a simple, consistent workflow for managing infrastructure:

```text
1. Write    → Define infrastructure in .tf files
2. Init     → Initialize working directory (terraform init)
3. Plan     → Preview changes (terraform plan)
4. Apply    → Create/update infrastructure (terraform apply)
5. Destroy  → Remove infrastructure when done (terraform destroy)
```

This workflow is safe because you can always preview changes before applying them.

## Visual Workflow Diagram

![Terraform core workflow diagram](../../resources/terraform-workflow.png)

*Top row: the five stages you run. Bottom panel: what Terraform compares during `plan` and how `apply` updates AWS and state.*

Read the diagram from left to right:

1. **Write** — your `.tf` files describe the desired state.
2. **Init** — Terraform installs providers, modules, and backend configuration.
3. **Plan** — Terraform compares desired state, recorded state, and the real cloud, then proposes actions.
4. **Apply** — Terraform walks the dependency graph, calls provider APIs, and records the results.
5. **Destroy** — Terraform removes managed resources in reverse dependency order.

The blue dashed arrow is the important part: **apply updates state, and the next plan reads that state.** Terraform is a loop, not a one-way script.

> **Visual learner?** The [Visual Workflow Guide](../../resources/visual-workflow-guide.md) walks through this diagram module by module and shows how the workflow grows from a single resource to a production CI/CD pipeline.

## terraform init

**Purpose:** Initialize a Terraform working directory.

When you run `terraform init`, Terraform:

- Downloads and installs provider plugins
- Initializes the backend (where state is stored)
- Downloads modules if referenced
- Creates a `.terraform/` directory
- Creates `.terraform.lock.hcl` (dependency lock file)

### Syntax

```bash
terraform init
```

### Example Output (truncated)

```text
Initializing the backend...
Initializing provider plugins...
- Finding hashicorp/aws versions matching "~> 6.0"...
- Installing hashicorp/aws v6.x.x...
- Installed hashicorp/aws v6.x.x

Terraform has been successfully initialized!
```

**Important:** Run `terraform init` whenever you:

- Start a new Terraform project
- Add a new provider
- Add a new module
- Change backend configuration

`terraform init` is safe to run repeatedly. It is also the command that creates the lock file:

```bash
# Upgrade providers within the allowed version constraints
terraform init -upgrade

# Re-read backend settings without migrating state
terraform init -reconfigure
```

`-upgrade` is a deliberate action: it may install a newer provider that is still allowed by `required_providers`, so review the new plan. `-reconfigure` is for changing backend settings; moving existing state to a different backend is a separate operation covered in Module 3.

## Files Terraform Creates

After `init` and `apply`, your working directory contains files with very different jobs:

| Path | Created by | Purpose | Commit to Git? |
|------|------------|---------|----------------|
| `.terraform/` | `init` | Local cache of providers and modules | No |
| `.terraform.lock.hcl` | `init` | Exact provider versions and checksums | Yes |
| `terraform.tfstate` | `apply` | Local mapping from addresses to real objects | No |
| `terraform.tfstate.backup` | `apply` | Previous state, kept automatically | No |
| `.terraform.tfstate.lock.info` | A running operation | Temporary local lock details | No |

The lock file and the state file are not the same thing. The **lock file** pins provider builds so everyone gets the same code. The **state file** records the infrastructure Terraform manages. Commit the lock file; never commit state. Module 2 explains state in depth.

## terraform plan

**Purpose:** Create an execution plan showing what Terraform will do.

`terraform plan` compares:

- Your configuration files (what you want)
- The current state file (what exists)
- The actual infrastructure (if state is out of sync)

It shows a preview without making any changes.

### Syntax

```bash
terraform plan

# Save plan to a file
terraform plan -out=tfplan

# Show plan from saved file
terraform show tfplan
```

### Understanding Plan Output

```hcl
Terraform used the selected providers to generate the following execution plan. Resource actions are indicated with the following symbols:
  + create
  - destroy
  ~ update in-place
-/+ destroy and then create replacement
```

| Symbol | Meaning |
|--------|---------|
| `+` | Create new resource |
| `-` | Destroy resource |
| `~` | Modify resource in place |
| `-/+` | Replace resource: destroy the old one, then create the new one |
| `+/-` | Replace resource: create the new one first, then destroy the old one |
| `<=` | Read a data source |
| `# forces replacement` | The change cannot be made in place, so Terraform must replace the object |
| `(known after apply)` | The value does not exist yet and will be known only after the resource is created |

### Example Plan

```bash
Plan: 1 to add, 0 to change, 0 to destroy.
```

When nothing needs to change, the plan ends with:

```text
No changes. Your infrastructure matches the configuration.
```

A plan is a read-only operation for your infrastructure, but it still calls provider APIs to refresh state and read data sources. That is why a plan can be slow or fail even though it does not create anything.

## Plan Exit Codes and Saved Plans

`terraform plan` returns an exit code that is useful in scripts and CI:

| Exit code | Meaning |
|-----------|---------|
| `0` | Success, no changes |
| `1` | Error |
| `2` | Success, changes are proposed |

Enable the third value with `-detailed-exitcode`:

```bash
terraform plan -detailed-exitcode
```

Preview a destroy without running it:

```bash
terraform plan -destroy
```

Save a plan so the reviewed plan is exactly the plan that gets applied:

```bash
terraform plan -out=tfplan
terraform show tfplan
terraform apply tfplan
```

A saved plan can contain sensitive values and is tied to the configuration and state it was created from. Do not commit it, and regenerate it if the code or state changes.

## terraform apply

**Purpose:** Apply the changes required to reach the desired state.

`terraform apply`:

- Creates a plan (if not already created)
- Asks for confirmation (unless auto-approve is used)
- Executes the plan and provisions infrastructure
- Updates the state file

### Syntax

```bash
# Interactive (asks for confirmation)
terraform apply

# Apply without confirmation (use with caution!)
terraform apply -auto-approve

# Apply a saved plan created with terraform plan -out=tfplan
terraform apply tfplan
```

Applying a saved plan does not ask for confirmation because you already reviewed that exact plan. `-auto-approve` skips the prompt without showing you a reviewed artifact; reserve it for automation where the plan was reviewed in an earlier pipeline step.

If an apply fails partway through, Terraform records the objects that were created successfully in state. Read the error, fix the cause, and run `terraform plan` again before retrying. Do not delete the state file to "start over"; that would make Terraform forget the resources it already created.

### Example Output

```text
aws_s3_bucket.example: Creating...
aws_s3_bucket.example: Creation complete after 2s [id=my-bucket-name]

Apply complete! Resources: 1 added, 0 changed, 0 destroyed.
```

**State File:** After apply, Terraform creates/updates `terraform.tfstate`. This file contains the mapping between your configuration and real infrastructure.

> **⚠️ Important:** Never manually edit `terraform.tfstate`. Terraform manages it.

## terraform destroy

**Purpose:** Destroy all resources managed by the current Terraform configuration.

`terraform destroy`:

- Creates a plan to delete everything in the state
- Asks for confirmation
- Removes all managed resources
- Updates the state file (removes destroyed resources)

### Syntax

```bash
# Interactive
terraform destroy

# Without confirmation
terraform destroy -auto-approve
```

**Use this when:** You're done with an exercise, testing, or want to clean up resources to avoid costs.

`terraform destroy` is effectively `terraform apply -destroy`: it builds a destroy plan first, so you can review the targets before confirming. Preview it with `terraform plan -destroy` when you want to inspect what would be removed.

Terraform destroys resources in reverse dependency order. It only removes objects recorded in state and managed by this configuration. Objects created outside Terraform, or objects it does not know about, are left alone. Destroying resources does not delete the `.terraform/` directory or the lock file; those are local tooling files you can remove yourself when the project is finished.

> **Caution:** `-auto-approve` on destroy removes resources without a prompt. Use it only in controlled automation, never as a convenience on a production stack.

## Additional Useful Commands

| Command | Purpose | Example |
|---------|---------|---------|
| `terraform validate` | Check configuration syntax and internal consistency | `terraform validate` |
| `terraform fmt` | Format code to canonical style | `terraform fmt` |
| `terraform fmt -check` | Check formatting without changing files | `terraform fmt -check -recursive` |
| `terraform show` | Show current state or a saved plan | `terraform show tfplan` |
| `terraform output` | Show output values from state | `terraform output -json` |
| `terraform apply -refresh-only` | Update state from real infrastructure without changing resources | `terraform apply -refresh-only` |
| `terraform state list` | List all resources in state | `terraform state list` |
| `terraform state show` | Show attributes of one resource | `terraform state show aws_s3_bucket.example` |
| `terraform providers` | List providers required by the configuration | `terraform providers` |
| `terraform graph` | Generate a dependency graph (use with graphviz) | `terraform graph \| dot -Tpng > graph.png` |
| `terraform version` | Show Terraform and provider versions | `terraform version` |
| `terraform -help` | List commands, or get help for one command | `terraform plan -help` |

`terraform refresh` still exists, but prefer `terraform apply -refresh-only`: it shows a reviewable plan before writing the refreshed state. Destructive state operations such as `state rm` and `state mv` are covered in Module 2 and Module 6.

## Understanding the Workflow in Practice

Let's walk through a complete cycle to solidify your understanding:

### Scenario: Create and destroy an EC2 instance

Create a new directory and configuration:

```bash
mkdir ~/terraform-learning/workflow-demo
cd ~/terraform-learning/workflow-demo
```

Create `main.tf`:

```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_instance" "web" {
  ami           = data.aws_ami.amazon_linux.id
  instance_type = "t3.micro"

  tags = {
    Name = "Workflow-Demo"
  }
}
```

> **Free Tier Note:** AWS Free Tier terms changed in 2025. New accounts may receive credits and a time-limited free plan rather than the traditional 12-month allowance, so check the [current Free Tier page](https://aws.amazon.com/free/) and set a budget before you apply.

Now run the workflow:

```bash
# 1. Initialize
terraform init

# 2. Validate and format
terraform validate
terraform fmt

# 3. Plan
terraform plan

# 4. Apply
terraform apply
# Type yes

# 5. Verify
terraform state list
terraform show

# 6. Destroy
terraform destroy
# Type yes
```

Notice how Terraform uses the AMI data source to find the latest Amazon Linux 2023 AMI automatically - no hardcoded AMI ID needed!

## Best Practices

- **Always plan before apply** - Review changes carefully; do not type `yes` on autopilot
- **Use version control** - Commit `.tf` files and `.terraform.lock.hcl` to Git, but NOT `terraform.tfstate`, `*.tfplan`, or `.terraform/`
- **Create a `.gitignore`** - Add `*.tfstate`, `*.tfstate.*`, `*.tfplan`, `.terraform/`, `crash.log`, etc.
- **Format regularly** - Use `terraform fmt` to keep code consistent
- **Validate before applying** - Use `terraform validate`
- **Read the plan symbols** - Check for replacements (`-/+` or `+/-`) and `# forces replacement` before confirming
- **Use saved plans for review** - Create `-out=tfplan`, review it, then apply that exact plan
- **Avoid local `-auto-approve`** - Keep the confirmation prompt when a human is at the keyboard
- **Destroy test resources** - Avoid unnecessary costs
- **Use descriptive names** - Resource names should be clear
- **Pin versions** - Pin the Terraform CLI and provider versions, and commit the lock file
- **Store state remotely** - We'll learn this in Module 3 (important for teams)

### Sample .gitignore for Terraform

```gitignore
# Local .terraform directories
**/.terraform/*

# .tfstate files
*.tfstate
*.tfstate.*

# Crash log files
crash.log
crash.*.log

# Exclude all .tfvars files, which may contain sensitive data
*.tfvars
*.tfvars.json

# Ignore override files
override.tf
override.tf.json
*_override.tf
*_override.tf.json

# Ignore CLI configuration files
.terraformrc
terraform.rc
```

## Summary

- **terraform init** - Downloads providers, initializes the backend, and writes `.terraform.lock.hcl`
- **terraform plan** - Previews changes safely and can return exit code `2` with `-detailed-exitcode`
- **terraform apply** - Creates or updates infrastructure; can apply a reviewed saved plan
- **terraform destroy** - Plans and removes all managed resources in reverse dependency order
- **State file** tracks what Terraform manages; the lock file pins provider builds
- **Always plan before apply** to avoid surprises
- **Never commit state files, saved plans, or sensitive data** to Git

## Module 1 Wrap-up

Congratulations! You've completed Module 1: Foundations. You now know:

✅ What is Infrastructure as Code and why use it  
✅ What is Terraform and why it's popular  
✅ How to set up Terraform and AWS CLI  
✅ Terraform basics - HCL, providers, resources, data sources  
✅ The core workflow - init, plan, apply, destroy  

## Next Steps

Ready for more advanced concepts? Move on to [Module 2: Core Concepts](../../02-core-concepts/README.md) where you'll learn about Terraform state, variables, outputs, meta-arguments, and more!

**Before moving on:** Complete the [Module 1 Exercises](../exercises.md) to reinforce what you've learned.
