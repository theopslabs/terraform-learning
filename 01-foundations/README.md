# Module 1: Foundations

**Duration:** ~5-7 hours | **Level:** Beginner | **Prerequisites:** None

## 1. Overview and Learning Objectives

This module lays the groundwork for your Terraform journey. You will learn what Infrastructure as Code (IaC) is, why Terraform exists, how to set up Terraform and the AWS CLI, and how to run the core workflow against a real AWS resource. Every later module builds on the habits you form here: write code instead of clicking, preview before you change, and clean up what you create.

### Visual Workflow Connection

This module teaches the complete loop: **Write → Init → Plan → Apply → Destroy**. By the end, you will have run every stage against a real AWS resource.

**Diagram focus:** all five workflow cards, plus the state box that remembers what was created.

See the [Visual Workflow Guide](../resources/visual-workflow-guide.md#module-1-foundations) for the diagram-first explanation and the Module 1 walkthrough.

### Learning Objectives

By the end of this module, you will be able to:

- Explain Infrastructure as Code (IaC) and its benefits
- Describe what Terraform is and when to use it
- Compare Terraform with CloudFormation, AWS CDK, Pulumi, and Ansible
- Set up Terraform and AWS CLI on your local machine
- Configure AWS credentials securely
- Write basic Terraform configurations using HCL blocks, arguments, expressions, and references
- Understand and use the core Terraform workflow (init, plan, apply, destroy)
- Read plan output, save a plan, and explain plan exit codes
- Explain what the state file and the dependency lock file are for, and which generated files belong in Git

## 2. Core Concepts and Architecture

**Infrastructure as Code.** IaC means describing infrastructure in machine-readable files instead of clicking through a console ("ClickOps"). Those files can be versioned, reviewed, and re-run, which fixes the human error, inconsistency, and missing audit trail of manual work. See [Lesson 1](./01-intro-to-iac/README.md).

**Declarative, not imperative.** In Terraform you describe the *desired end state* ("one S3 bucket with these tags"), and Terraform works out the steps. An imperative script lists the steps itself, so running it twice may create duplicates. Declarative tools are idempotent by design. See [Declarative vs Imperative Approaches](./01-intro-to-iac/README.md#declarative-vs-imperative-approaches).

**Terraform core and providers.** The `terraform` binary (core) reads your configuration, builds a dependency graph, and computes a plan. It does not know anything about AWS itself. A **provider** plugin, such as `hashicorp/aws`, translates resources into AWS API calls. See [Key Terraform Concepts](./02-intro-to-terraform/README.md#key-terraform-concepts).

**Resources and data sources.** A `resource` block is something Terraform creates and manages. A `data` block only *reads* something that already exists, such as the latest Amazon Linux AMI or your account ID. See [Resources](./04-terraform-basics/README.md#resources) and [Data Sources](./04-terraform-basics/README.md#data-sources).

**State.** Terraform records what it created in a state file (`terraform.tfstate`). State maps each resource address in your code to a real object in AWS, so the next plan knows what already exists. In this module state is local; Module 2 explains it in depth and Module 3 moves it to S3. See [Lesson 5](./05-core-workflow/README.md#the-core-workflow).

**The core workflow.** `init` installs providers and sets up the backend, `plan` compares desired state, recorded state, and the real cloud, `apply` makes the changes and updates state, and `destroy` removes managed resources in reverse dependency order. See [Lesson 5](./05-core-workflow/README.md).

**Credentials live outside the code.** Terraform's AWS provider uses the same credential chain as the AWS CLI: environment variables, shared config/credentials files, and profiles. Nothing secret belongs in a `.tf` file. See [Configuring AWS Credentials](./03-setting-up-your-environment/README.md#configuring-aws-credentials).

**Version pinning.** `required_version` pins the Terraform CLI and `required_providers` pins provider versions. `terraform init` records the exact provider versions and checksums in `.terraform.lock.hcl`, which you commit so everyone uses the same build. The course versions are listed in [Supported Versions](../resources/versions.md).

### How the pieces fit together

| Piece | What it is | Where it lives | Created by |
|-------|------------|----------------|------------|
| Configuration | Your `.tf` files describing desired state | Project directory, in Git | You |
| Terraform core | The `terraform` CLI binary | Your machine or CI runner | Installed in Lesson 3 |
| Provider plugin | `hashicorp/aws` binary that calls AWS APIs | `.terraform/providers/` | `terraform init` |
| Lock file | Exact provider versions and checksums | `.terraform.lock.hcl`, in Git | `terraform init` |
| State | Map from code addresses to real AWS objects | `terraform.tfstate` (local in this module) | `terraform apply` |
| Credentials | Who Terraform acts as in AWS | `~/.aws/` or environment variables | `aws configure` |

## 3. Architecture Diagrams

The first diagram shows the workflow as a loop: look for the dashed arrow from state back to plan, because every plan starts from what the last apply recorded.

```mermaid
flowchart LR
    W["Write .tf files"] --> I["terraform init"]
    I --> P["terraform plan"]
    P --> A["terraform apply"]
    A --> S[("terraform.tfstate")]
    A --> C["AWS resources"]
    S -.->|"read by next plan"| P
    C -.->|"refreshed during plan"| P
    A --> D["terraform destroy"]
    D --> S
```

The second diagram follows one `terraform apply`: notice that Terraform core never calls AWS directly; the provider plugin does.

```mermaid
sequenceDiagram
    participant U as Engineer
    participant T as Terraform core
    participant P as AWS provider plugin
    participant AWS as AWS APIs
    participant S as State file
    U->>T: terraform apply
    T->>S: Read recorded state
    T->>P: Start plugin and configure region and credentials
    P->>AWS: Refresh existing objects
    AWS-->>P: Current attributes
    T->>P: Plan each resource change
    P-->>T: Proposed actions
    T-->>U: Show plan and ask for approval
    U->>T: yes
    T->>P: Apply changes in dependency order
    P->>AWS: Create, update or delete calls
    AWS-->>P: IDs and attributes
    P-->>T: New resource state
    T->>S: Write updated state
    T-->>U: Apply complete and outputs
```

The third diagram shows what a working directory looks like after `terraform init` and `terraform apply`, and which files belong in Git.

```mermaid
flowchart TB
    Dir["my-project/"] --> Code["*.tf files: commit"]
    Dir --> Lock[".terraform.lock.hcl: commit"]
    Dir --> Cache[".terraform/ provider binaries: ignore"]
    Dir --> State["terraform.tfstate: never commit"]
    Dir --> Vars["*.tfvars: ignore if they hold secrets"]
    Code -->|"terraform init"| Cache
    Code -->|"terraform init"| Lock
    Code -->|"terraform apply"| State
```

## 4. Real-World Engineering Scenarios

### Scenario 1: A small team moves from ClickOps to IaC

- **Situation:** A three-person startup built its AWS account by hand. Nobody is sure which security groups are still used, and staging no longer matches production.
- **What goes wrong:** Rebuilding an environment takes days of guesswork, and every change depends on one person's memory.
- **Terraform answer:** Start small: put new resources in Terraform, keep code in Git, and review every `terraform plan` in a pull request. Existing resources can be imported later (Module 2). See [Why Use Infrastructure as Code?](./01-intro-to-iac/README.md#why-use-infrastructure-as-code).

### Scenario 2: Someone fixes production in the console

- **Situation:** During an incident an engineer changes a bucket's tags and an instance type in the console.
- **What goes wrong:** The code and reality now disagree (drift). The next `terraform apply` silently reverts the "fix", or the team stops trusting the code.
- **Terraform answer:** Run `terraform plan` regularly; it refreshes real resources and shows the difference. Then either bring the change into code or let Terraform revert it on purpose. See [terraform plan](./05-core-workflow/README.md#terraform-plan).

### Scenario 3: AWS keys pushed to GitHub

- **Situation:** A learner pastes `access_key` and `secret_key` into the `provider "aws"` block to "make it work" and pushes the repository.
- **What goes wrong:** Automated scanners find public keys within minutes. The account can be used for crypto-mining, and the bill arrives later.
- **Terraform answer:** Keep credentials out of code. Use `aws configure` or a named profile, add a `.gitignore`, and rotate any key that was ever committed. See [Security Best Practices](./03-setting-up-your-environment/README.md#security-best-practices).

### Scenario 4: "Works on my machine" provider versions

- **Situation:** Two engineers run the same code. One gets a clean plan; the other sees unexpected changes and errors.
- **What goes wrong:** No version constraints and no committed lock file, so each machine downloaded a different provider version.
- **Terraform answer:** Set `required_version` and `required_providers`, commit `.terraform.lock.hcl`, and upgrade deliberately with `terraform init -upgrade`. See [Providers](./04-terraform-basics/README.md#providers) and [Supported Versions](../resources/versions.md).

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|
| Approach | Declarative (Terraform HCL) | Imperative (AWS CLI or Bash scripts) | You manage long-lived infrastructure that changes over time and needs safe, repeatable updates | You run a one-off task or a procedural job, such as rotating a file or triggering a deployment step |
| State location | Local `terraform.tfstate` | Remote state in S3 with `use_lockfile` | You are learning alone in a sandbox account and destroy everything after each lab | More than one person or a CI pipeline runs Terraform, or the infrastructure must outlive your laptop (Module 3) |
| AWS credentials | IAM user access keys with `aws configure` | IAM Identity Center (SSO) with `aws configure sso` profiles | You have a personal learning account and follow Lesson 3 exactly; rotate keys and enable MFA | You work in an organisation; short-lived credentials remove long-lived keys that can leak |
| Running commands | Interactive `terraform apply` | `terraform plan -out=tfplan` then `terraform apply tfplan` | You are experimenting and reading the plan on screen | You want the exact reviewed plan to be applied, as in CI pipelines (Module 5) |

## 6. Technology Comparisons

Terraform is not the only IaC tool. The table below compares the tools you will meet most often on AWS teams. [Lesson 2](./02-intro-to-terraform/README.md#terraform-vs-other-iac-tools) has a broader feature table.

| Dimension | Terraform | CloudFormation | AWS CDK | Pulumi | Ansible |
|-----------|-----------|----------------|---------|--------|---------|
| Language | HCL | JSON or YAML | TypeScript, Python, Java, C#, Go | TypeScript, Python, Go, C#, Java, YAML | YAML playbooks |
| Style | Declarative | Declarative | Code that synthesizes CloudFormation | Code describing desired state | Procedural tasks, many modules idempotent |
| State | State file you store (local or remote) | Managed by AWS in the stack | Managed by CloudFormation | Pulumi Cloud or self-managed backend | No state file; inspects targets each run |
| Multi-cloud | Yes, thousands of providers | AWS only | AWS focused | Yes | Yes, but strongest at configuration |
| Drift handling | `plan` refreshes and shows differences | Stack drift detection | Via CloudFormation drift detection | `pulumi refresh` and preview | Re-run the playbook to converge |
| Learning curve | Moderate | Moderate, verbose templates | Steeper, needs a programming language | Moderate to high | Easy to moderate |
| Best fit | Provisioning across AWS and SaaS | AWS-only shops wanting native support | AWS developers who prefer real code | Teams wanting general-purpose languages | Server configuration after provisioning |

**OpenTofu** is an open-source fork of Terraform under the Linux Foundation. It uses the same HCL and workflow; this course targets HashiCorp Terraform.

Many teams combine tools: Terraform provisions the network and instances, and Ansible configures software on them.

## 7. Best Practices and Anti-patterns

### Best Practices

- Always run `terraform plan` before `apply`, because the plan is the only safe preview of what will change.
- Run `terraform fmt` and `terraform validate` before committing, so reviews focus on design instead of style.
- Pin the Terraform and provider versions and commit `.terraform.lock.hcl`, so every machine uses the same build.
- Add a `.gitignore` for `.terraform/`, `*.tfstate*`, and `*.tfvars` before your first commit. Lesson 5 has a [sample .gitignore](./05-core-workflow/README.md#best-practices).
- Keep credentials in the AWS CLI config or environment, never in `.tf` files.
- Tag every resource (`Project`, `Environment`, `ManagedBy = "terraform"`), so you can find and cost it later.
- Set an AWS Budget alarm and run `terraform destroy` after each lab, because forgotten resources cost money.

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|
| Hardcoding access keys in the `provider` block | Keys leak through Git history and logs | Use `aws configure`, profiles, or SSO |
| Committing `terraform.tfstate` | State can contain sensitive values and causes merge conflicts | Ignore it locally; use a remote backend for teams (Module 3) |
| Running `apply -auto-approve` while learning | You skip the review step that catches mistakes | Read every plan and type `yes` yourself |
| Changing Terraform-managed resources in the console | Creates drift that the next apply reverts | Change the code, then plan and apply |
| No version constraints | Different machines get different providers | `required_version`, `required_providers`, and a committed lock file |
| Hardcoding AMI IDs | IDs differ per region and go stale | Look them up with `data "aws_ami"` |

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|
| 1 | [Introduction to Infrastructure as Code](./01-intro-to-iac/README.md) | IaC concepts, declarative vs imperative, benefits and challenges | 45 min |
| 2 | [Introduction to Terraform](./02-intro-to-terraform/README.md) | What is Terraform, HashiCorp ecosystem, Terraform vs other IaC tools | 45 min |
| 3 | [Setting Up Your Environment](./03-setting-up-your-environment/README.md) | Install Terraform, AWS CLI, configure credentials, verify setup | 60 min |
| 4 | [Terraform Basics](./04-terraform-basics/README.md) | HCL syntax, values and references, providers, resource arguments and attributes, data sources, your first resource | 120 min |
| 5 | [Core Workflow](./05-core-workflow/README.md) | terraform init, plan, apply, destroy, generated files, plan exit codes, saved plans | 90 min |

### Labs

| Lab | What you build | AWS cost |
|-----|----------------|----------|
| [m01-first-resource](../labs/m01-first-resource/README.md) | S3 bucket with tags and outputs | ≈ $0 |
| [m01-full-workflow](../labs/m01-full-workflow/README.md) | EC2 instance discovered through a data source | ≈ $0 (credits) |

Read the [labs overview](../labs/README.md) first, set a budget alarm, and finish each lab with its cleanup step.

### Quick Example

This configuration pins versions, creates one tagged S3 bucket, and reads your account ID with a data source. Run it with `terraform init`, `terraform plan`, `terraform apply`, and finish with `terraform destroy`.

```hcl
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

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

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "demo" {
  bucket = "tf-foundations-${data.aws_caller_identity.current.account_id}"

  tags = {
    Project   = "TerraformLearning"
    ManagedBy = "terraform"
  }
}

output "bucket_name" {
  value = aws_s3_bucket.demo.bucket
}
```

## 9. Practical Exercises

[View Module 1 Exercises](./exercises.md) - Practice what you've learned

Then try these scenario challenges:

1. **Predict the plan.** After applying the Quick Example, change one tag value. Write down what you expect `terraform plan` to show (`~` update in-place) before running it.
2. **Create drift on purpose.** Add a tag to the bucket in the AWS Console, then run `terraform plan`. Decide whether to keep the change in code or let Terraform remove it.
3. **Break the lock file.** In a copy of the lab, delete `.terraform.lock.hcl` and `.terraform/`, run `terraform init`, and compare the provider version chosen with your teammate's.
4. **Credential audit.** Run `aws sts get-caller-identity`, then list every place credentials could be stored on your machine. Remove any that you do not need.
5. **Explain it to a teammate.** Write five sentences that explain to a non-Terraform colleague why the team should stop creating resources in the console.

## 10. System Design Interview Questions

<details>
<summary><strong>Q1. Why would a team adopt Infrastructure as Code instead of using the AWS Console?</strong></summary>

IaC makes infrastructure repeatable, reviewable, and auditable. Code in Git gives history (who changed what and why), pull requests give peer review, and the same code can build identical dev, staging, and production environments. It also enables disaster recovery: you can rebuild from code. A strong answer also names the costs: a learning curve, state management, and the discipline to stop making console changes.

</details>

<details>
<summary><strong>Q2. What is the difference between declarative and imperative IaC, and why does it matter?</strong></summary>

Declarative tools (Terraform, CloudFormation) describe the desired end state; the tool computes the steps. Imperative tools (CLI scripts) describe the steps. Declarative configurations are idempotent: running them again with no changes does nothing. Imperative scripts need extra checks to avoid duplicates. The trade-off is control: imperative scripts are better for procedural tasks with strict ordering.

</details>

<details>
<summary><strong>Q3. What is the Terraform state file for?</strong></summary>

State maps resource addresses in code (such as `aws_s3_bucket.demo`) to real object IDs in AWS and stores their last known attributes. Terraform uses it to know which objects it manages, to compute diffs, to order deletes, and to improve performance. Without state, Terraform could not tell "this bucket is mine" from "this bucket happens to exist". Good answers mention that state can contain secrets, must not be committed to Git, and should be stored remotely with locking for teams.

</details>

<details>
<summary><strong>Q4. Walk through what happens during terraform plan.</strong></summary>

Terraform loads the configuration, reads the state, and asks each provider to refresh the real objects. It builds a dependency graph, then compares desired state (code) with current state (refreshed) and asks providers to plan each change. The output lists creates (`+`), updates (`~`), deletes (`-`), and replacements (`-/+`). Plan makes no changes; saving it with `-out` lets you apply exactly what was reviewed.

</details>

<details>
<summary><strong>Q5. What does idempotency mean for Terraform, and when can it break?</strong></summary>

Applying the same configuration twice should produce no changes the second time. It breaks when something outside Terraform changes resources (drift), when values are generated at apply time without being stored, when two tools manage the same resource, or when a provider normalises a value differently from what you wrote, causing a permanent diff. Strong candidates explain how to diagnose a plan that never settles.

</details>

<details>
<summary><strong>Q6. How do Terraform core and providers work together?</strong></summary>

Core parses HCL, manages state, builds the graph, and decides the order of operations. Providers are separate plugin binaries, installed by `terraform init`, that know a specific API: they define resource schemas and perform the create, read, update, and delete calls. This split lets one workflow manage AWS, GitHub, Datadog, and more. It is also why provider versions must be pinned and locked.

</details>

<details>
<summary><strong>Q7. How should engineers authenticate Terraform to AWS?</strong></summary>

Never with keys in code. Locally, use named profiles; in organisations prefer IAM Identity Center (`aws configure sso`) so credentials are short-lived. In CI, use OIDC federation to assume a role instead of storing long-lived keys. Apply least privilege, enable MFA, and rotate or remove any static keys. A senior answer separates the identity that plans from the identity that applies.

</details>

<details>
<summary><strong>Q8. Terraform, CloudFormation, or CDK for a new AWS-only team?</strong></summary>

There is no single right answer. CloudFormation and CDK give AWS-managed state and same-day support for many new services, but they are AWS-only. Terraform has one workflow for AWS plus SaaS tools (DNS, monitoring, GitHub), a large module ecosystem, and wide hiring demand, but you must manage state yourself. CDK suits teams strong in TypeScript or Python. Good answers ask about team skills, other platforms in use, and existing code.

</details>

<details>
<summary><strong>Q9. How would you onboard a team that has only used the console to Terraform?</strong></summary>

Start with a sandbox account and a shared starter repository that already has version pins, a `.gitignore`, a committed lock file, and remote state with locking. Teach the workflow on low-risk resources first, require plans in pull requests, and add `fmt` and `validate` checks in CI. Import existing resources gradually rather than in one big bang. Agree on a rule that Terraform-managed resources are not edited in the console, and run scheduled plans to detect drift.

</details>

<details>
<summary><strong>Q10. A plan shows -/+ (replace) on a production resource you only meant to update. What do you do?</strong></summary>

Stop and do not apply. Replacement means some changed argument cannot be updated in place (for example a bucket name or an instance's AMI), so the resource will be destroyed and recreated, which can mean data loss or downtime. Read the plan line marked "forces replacement", then decide: revert the change, find an in-place alternative, or plan a controlled migration. Later modules cover tools such as `lifecycle` blocks (`create_before_destroy`, `prevent_destroy`) and `moved` blocks for renames. A senior answer also mentions reviewing saved plans in CI so a replace is never applied by surprise.

</details>

## 11. Official References and Further Reading

- [What is Terraform?](https://developer.hashicorp.com/terraform/intro) - official introduction and use cases
- [Terraform CLI documentation](https://developer.hashicorp.com/terraform/cli) - `init`, `plan`, `apply`, `destroy`, and other commands
- [Terraform language documentation](https://developer.hashicorp.com/terraform/language) - HCL syntax, resources, data sources, and providers
- [Dependency lock file](https://developer.hashicorp.com/terraform/language/files/dependency-lock) - what `.terraform.lock.hcl` records and why to commit it
- [Install Terraform](https://developer.hashicorp.com/terraform/install) - official downloads
- [AWS provider documentation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs) - every AWS resource and data source, plus authentication options
- [Configuring the AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/cli-chap-configure.html) - profiles, credentials files, and environment variables
- [Configuring IAM Identity Center authentication](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html) - `aws configure sso` setup
- [Supported Versions](../resources/versions.md) - the versions this course is tested against

## Next Steps

Once you've completed all lessons and exercises in this module, move on to [Module 2: Core Concepts](../02-core-concepts/README.md).
