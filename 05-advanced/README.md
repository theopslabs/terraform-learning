# Module 5: Advanced & Professional

**Duration:** ~6-8 hours | **Level:** Advanced | **Prerequisites:** All previous modules completed

## 1. Overview and Learning Objectives

This final module covers the practices that turn working Terraform into production-grade Terraform: code conventions, automated testing and validation, CI/CD pipelines, secrets management, and multi-environment architecture. Real teams rarely fail because they cannot write a resource block; they fail because an unreviewed apply deletes production, a password leaks through a state file, or dev and prod drift apart. This module is about preventing those failures.

### Visual Workflow Connection

This module automates and governs the workflow. **Best practices** keep desired state clean, **testing** validates the configuration and plan, **CI/CD** automates plan and apply, **secrets management** protects state and plans, and **multi-environment architecture** runs separate loops for dev, staging, and production.

**Diagram focus:** the five-stage loop wrapped in a review-and-approval pipeline, with remote state for each environment.

See the [Visual Workflow Guide](../resources/visual-workflow-guide.md#module-5-advanced) for the diagram-first explanation and the Module 5 walkthrough.

### Learning Objectives

By the end of this module, you will be able to:

- Apply Terraform best practices for code organization and security
- Implement validation, linting, and security scanning
- Write native `terraform test` files with mocked providers
- Set up CI/CD pipelines for Terraform (GitHub Actions basics) using OIDC instead of long-lived keys
- Manage secrets securely with AWS Secrets Manager and SSM Parameter Store
- Keep secrets out of state with ephemeral resources and write-only arguments
- Design scalable multi-environment architectures
- Understand when to use Terragrunt
- Follow production-ready workflows

## 2. Core Concepts and Architecture

**Conventions are a safety feature.** A standard file layout (`main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`), consistent naming, shared tags in `locals`, and a strict `.gitignore` make every configuration reviewable by someone who did not write it. Remote, encrypted, versioned state with locking and restricted IAM access is part of the same baseline. See [Terraform Best Practices](./01-best-practices/README.md).

**Validation is layered.** `terraform fmt` and `terraform validate` catch syntax and consistency errors, `tflint` catches provider-specific mistakes such as invalid instance types, and security scanners such as Checkov catch unencrypted storage or open security groups. Each layer is cheap; together they stop most mistakes before a plan is ever produced. See [Testing & Validation](./02-testing-validation/README.md).

**`terraform test` checks behaviour, not just syntax.** Test files (`*.tftest.hcl`) contain `run` blocks with `assert` conditions. With `mock_provider` and `command = plan`, they run in seconds with no AWS credentials and no cost; with `command = apply` they become integration tests that create and destroy real resources. The [m05-terraform-test lab](../labs/m05-terraform-test/README.md) shows both.

**The plan is the review artifact.** A CI pipeline should run checks and `terraform plan` on every pull request, post the plan for human review, and apply the **saved plan file** after merge and approval. Applying the saved plan guarantees that what was reviewed is what gets applied. See [CI/CD with Terraform](./03-cicd-with-terraform/README.md).

**CI should hold no long-lived cloud keys.** GitHub Actions can request a short-lived OIDC token and exchange it for temporary AWS credentials via `sts:AssumeRoleWithWebIdentity`. The IAM trust policy restricts which repository and branch may assume the role, so a leaked workflow log contains nothing reusable. The [m05-ci lab](../labs/m05-ci/README.md) wires this up end to end.

**State is a secret store whether you want it or not.** Any value a managed resource or data source reads ends up in state in plaintext, even if it is marked `sensitive`. Secrets Manager and SSM Parameter Store centralise secrets, and since Terraform 1.10/1.11 ephemeral resources and write-only arguments (`secret_string_wo`, `value_wo`, `password_wo`) let you pass a secret through Terraform without persisting it. See [Secrets Management](./04-secrets-management/README.md) and the [m05-secrets lab](../labs/m05-secrets/README.md).

**Environments are isolated by state, access, and ideally account.** The recommended layout is one directory per environment that calls shared, versioned modules, with a separate state file per environment. Workspaces suit simple cases; Terragrunt helps keep backend and provider configuration DRY at larger scale. See [Multi-Environment Architecture](./05-multi-env-architecture/README.md).

**Promotion, not rewriting.** The same module version moves from dev to staging to production, with environment differences expressed as variables. If prod needs a different code path, that is a design smell worth discussing in review.

## 3. Architecture Diagrams

Follow a single change from pull request to production apply; notice that credentials are short-lived and that the apply uses the plan that was reviewed.

```mermaid
sequenceDiagram
    autonumber
    actor Dev as Developer
    participant GH as GitHub
    participant CI as CI runner (GitHub Actions)
    participant STS as AWS STS
    participant S3 as S3 state bucket
    actor Rev as Reviewer
    Dev->>GH: Push branch and open pull request
    GH->>CI: Trigger plan job
    CI->>CI: fmt -check, validate, tflint, checkov, terraform test
    CI->>STS: AssumeRoleWithWebIdentity with OIDC token
    STS-->>CI: Temporary credentials
    CI->>S3: Read state and take lock
    CI->>CI: terraform plan -out=tfplan
    CI->>GH: Upload plan artifact and comment plan on PR
    Rev->>GH: Review plan and approve PR
    Dev->>GH: Merge to main
    GH->>CI: Trigger apply job
    CI-->>Rev: Wait on production environment approval
    Rev->>CI: Approve deployment
    CI->>STS: Assume apply role
    CI->>S3: Apply saved plan and write new state
```

Look at what is shared (modules) and what is isolated (state, credentials, and ideally the AWS account) for each environment.

```mermaid
flowchart TB
    subgraph Repo["Git repository"]
        M["modules/ (vpc, compute, data)"]
        D["environments/dev"]
        S["environments/staging"]
        P["environments/prod"]
    end
    D -->|uses| M
    S -->|uses| M
    P -->|uses| M
    subgraph DevAcct["AWS account: dev"]
        DS[("state: dev/terraform.tfstate")]
        DR["dev resources"]
    end
    subgraph StgAcct["AWS account: staging"]
        SS[("state: staging/terraform.tfstate")]
        SR["staging resources"]
    end
    subgraph PrdAcct["AWS account: prod"]
        PS[("state: prod/terraform.tfstate")]
        PR["prod resources"]
    end
    D --> DS --> DR
    S --> SS --> SR
    P --> PS --> PR
```

Compare where the password travels: in the old pattern it lands in state in plaintext; with an ephemeral value and a write-only argument it never does.

```mermaid
flowchart LR
    subgraph Old["Old pattern"]
        V["variable or random_password"] --> R1["aws_db_instance.password"]
        R1 --> ST1[("terraform.tfstate: plaintext password")]
    end
    subgraph New["Terraform 1.11+ pattern"]
        SM["Secrets Manager or SSM SecureString"] --> E["ephemeral resource (not persisted)"]
        E --> WO["password_wo (write-only argument)"]
        WO --> RDS["RDS instance"]
        WO -.->|value never written| ST2[("terraform.tfstate: no secret")]
    end
```

## 4. Real-World Engineering Scenarios

### Scenario 1: A database password is found in git and in state

- **Situation:** A team stores the RDS master password in `terraform.tfvars` and passes it to `aws_db_instance.password`.
- **What goes wrong:** The tfvars file is committed once by accident, and a security review later finds the same password in plaintext in the state bucket, readable by everyone with state access. Rotating it means touching git history, state, and the database.
- **Terraform answer:** Ignore `*.tfvars` that hold secrets, store the value in Secrets Manager or SSM, read it with an ephemeral resource, and pass it through a write-only argument; or let RDS manage the password with `manage_master_user_password = true`. Restrict and encrypt the state bucket regardless. See [Secrets Management](./04-secrets-management/README.md) and the [m05-secrets lab](../labs/m05-secrets/README.md).

### Scenario 2: An unreviewed apply deletes production

- **Situation:** An engineer renames a resource and runs `terraform apply -auto-approve` from a laptop against the prod directory.
- **What goes wrong:** Terraform plans a destroy-and-create of the database. Nobody saw the plan, and the data is gone.
- **Terraform answer:** All production applies go through CI: plan on the PR, human review, protected `production` environment with required reviewers, and apply of the saved plan. Use `moved` blocks for renames and `lifecycle { prevent_destroy = true }` on stateful resources so a destroy fails loudly. See [CI/CD with Terraform](./03-cicd-with-terraform/README.md).

### Scenario 3: Long-lived AWS keys in CI

- **Situation:** The pipeline uses an IAM user's access keys stored as GitHub secrets.
- **What goes wrong:** The keys never expire, are shared across repositories, and a misconfigured workflow prints them to a log. Rotation is manual and usually forgotten.
- **Terraform answer:** Create a GitHub OIDC identity provider in AWS and an IAM role whose trust policy limits `token.actions.githubusercontent.com:sub` to your repository and branch. The workflow requests `id-token: write` and assumes the role per run. See the [m05-ci lab](../labs/m05-ci/README.md).

### Scenario 4: A shared module change breaks every consumer

- **Situation:** A platform team changes a bucket module so `restrict_public_buckets` depends on a new variable.
- **What goes wrong:** The default is wrong, and the next plan in ten consuming repositories would make buckets less private. Nobody notices until a scanner alert fires.
- **Terraform answer:** Add `terraform test` files with `mock_provider "aws" {}` and `command = plan` that assert the security-relevant attributes and test validation rules with `expect_failures`. They run in CI on every PR in seconds. See the [m05-terraform-test lab](../labs/m05-terraform-test/README.md).

### Scenario 5: Promoting a change from dev to production

- **Situation:** A new ALB listener rule must reach prod safely.
- **What goes wrong:** The change is hand-edited separately in each environment directory, the copies drift, and prod ends up with a variant nobody tested.
- **Terraform answer:** Put the change in a shared module, release a version, and bump the module reference in `environments/dev`, then staging, then prod, each through its own PR, plan, and approval. Differences live only in each environment's variables. See [Multi-Environment Architecture](./05-multi-env-architecture/README.md).

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|
| Pipeline platform | Self-managed GitHub Actions | HCP Terraform (remote runs) | You want full control, already use GitHub, and can own state, locking, and approvals yourself | You want managed state, run history, policy checks, and a UI without building them |
| Secret store | Secrets Manager | SSM Parameter Store (SecureString) | You need built-in rotation (for example RDS credentials) or cross-account secret sharing | You need cheap or free storage for config and simple secrets with infrequent rotation |
| Secret store (multi-cloud) | AWS-native stores | HashiCorp Vault | You are AWS-only and want minimal operations | You need dynamic credentials across clouds and databases and can run or buy Vault |
| Environment separation | Directory per environment | Workspaces | Environments differ, need separate backends or accounts, and you want explicit, hard-to-mix-up targets | Environments are near-identical, short-lived, or for learning and feature branches |
| DRY at scale | Plain Terraform + modules | Terragrunt | You have a handful of environments and stacks | You have many stacks per environment, repeated backend/provider config, and cross-stack dependencies |
| Test level | Unit tests (`mock_provider`, `command = plan`) | Integration tests (`command = apply`) | You need fast, free checks on every PR for logic, defaults, and validation | You must prove the provider and AWS accept the configuration, accepting cost and minutes per run |
| Integration tool | `terraform test` | Terratest (Go) | Your team writes HCL and wants tests next to the module | You need rich assertions such as HTTP calls or SSH checks and the team writes Go |
| Apply mode | Auto-apply on merge | Manual approval gate | Low-risk environments such as dev, where speed matters | Staging and production, where a human must confirm the plan |

## 6. Technology Comparisons

### Validation and scanning tools

| Tool | What it checks | Needs provider/credentials | Typical stage |
|------|----------------|----------------------------|---------------|
| `terraform fmt` | Canonical formatting | No | Pre-commit and CI |
| `terraform validate` | Syntax, types, references, required arguments | Providers installed, no credentials | Pre-commit and CI |
| tflint | Provider-aware lint rules: invalid instance types, deprecated syntax, naming | No | Pre-commit and CI |
| Checkov | Security and compliance policies (CIS and others), on HCL or plan JSON | No | CI, before plan approval |
| Trivy (tfsec merged into it) | Misconfiguration scanning for Terraform plus containers and dependencies | No | CI, often already used for images |
| `terraform test` | Your own assertions about planned or applied values | Mocked: no. Integration: yes | CI on every PR |

### CI/CD platforms for Terraform

| Platform | State and locking | Approvals | Policy as code | Best fit |
|----------|-------------------|-----------|----------------|----------|
| GitHub Actions | You provide (S3 backend with `use_lockfile`) | Environments with required reviewers | Add Checkov, Trivy, or OPA steps yourself | Teams already on GitHub wanting full control |
| GitLab CI | You provide, or GitLab-managed Terraform state | Protected environments and manual jobs | Add scanners yourself | Teams on GitLab |
| HCP Terraform | Managed | Run approvals in the UI | Sentinel and OPA built in | Organisations wanting a managed workflow and governance |
| Atlantis | You provide | PR comments (`atlantis apply`) after approval | Conftest integration | Self-hosted, PR-comment-driven workflow |

### Secret stores

| Store | Rotation | Cost | Terraform pattern |
|-------|----------|------|-------------------|
| Secrets Manager | Built-in, Lambda-based rotation; native for RDS | ≈ $0.40/secret/month plus API calls | `secret_string_wo` to write, ephemeral `aws_secretsmanager_secret_version` to read |
| SSM Parameter Store | Manual or custom | Standard tier free, advanced tier paid | `value_wo` on SecureString parameters |
| HashiCorp Vault | Dynamic, short-lived credentials | Self-hosted or HCP Vault pricing | Vault provider ephemeral resources |
| RDS-managed password | Automatic, handled by RDS | Uses Secrets Manager pricing | `manage_master_user_password = true`; Terraform never sees the value |

## 7. Best Practices and Anti-patterns

### Best Practices

- Use a standard file layout and shared `locals` for tags, because consistency makes reviews faster and mistakes visible.
- Keep state remote, encrypted, versioned, locked, and separated per environment, because state is both critical and sensitive.
- Pin Terraform and provider versions and commit `.terraform.lock.hcl`, so local runs and CI behave identically.
- Run `fmt`, `validate`, tflint, a security scanner, and `terraform test` on every pull request, and block merge on failure.
- Apply only saved plans from CI, because a re-plan at apply time can differ from what was reviewed.
- Authenticate CI with OIDC and least-privilege roles, ideally separate read-only plan and write apply roles.
- Use ephemeral resources and write-only arguments for secrets, and never output secrets, even marked `sensitive`.
- Protect stateful resources with `prevent_destroy` and require approval for production.
- Promote the same module version through environments instead of editing each environment by hand.

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|
| Running `apply` from laptops against prod | No review, no audit trail, credentials on personal machines | Apply only from CI with approvals |
| Static AWS keys stored as CI secrets | Long-lived, shareable, easy to leak | GitHub OIDC with a scoped trust policy |
| Secrets in `.tfvars` or `default` values | Ends up in git and in state | Secrets Manager or SSM plus write-only arguments |
| Relying on `sensitive = true` to protect secrets | Only hides values in CLI output; state still has plaintext | Keep secrets out of state with ephemeral values |
| One state file for all environments | Blast radius covers everything, locks block every team | Separate state (and ideally account) per environment |
| Branch per environment | Branches drift and merges become risky | Directory per environment with shared modules |
| `-auto-approve` on production | Removes the last human check | Protected environment with required reviewers |
| Skipping tests because "plan looks fine" | Plans do not catch wrong defaults in shared modules | `terraform test` with mocks on every PR |

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|
| 1 | [Terraform Best Practices](./01-best-practices/README.md) | Code structure, naming conventions, state management, security, DRY principles | 90 min |
| 2 | [Testing & Validation](./02-testing-validation/README.md) | terraform validate, fmt, tflint, checkov, plan review, testing strategies | 60 min |
| 3 | [CI/CD with Terraform](./03-cicd-with-terraform/README.md) | Git workflows, GitHub Actions, plan/apply automation, approvals | 90 min |
| 4 | [Secrets Management](./04-secrets-management/README.md) | AWS Secrets Manager, SSM Parameter Store, avoiding hardcoded secrets | 60 min |
| 5 | [Multi-Environment Architecture](./05-multi-env-architecture/README.md) | dev/stage/prod patterns, directory structure, Terragrunt intro | 90 min |

### Labs

| Lab | Supports | What you build | AWS cost |
|-----|----------|----------------|----------|
| [m05-terraform-test](../labs/m05-terraform-test/README.md) | Lesson 2 | Native `terraform test` with mocked providers | $0 |
| [m05-secrets](../labs/m05-secrets/README.md) | Lesson 4 | Secrets Manager, SSM, write-only arguments | ≈ $0.40/secret/month |
| [m05-ci](../labs/m05-ci/README.md) | Lesson 3 | GitHub Actions plan/apply with OIDC | $0 until apply |
| [Capstone](../capstone/README.md) | All modules | Three-tier VPC, ALB/ASG, RDS stack with remote state and CI | ≈ $3–5/day while running |

Start with the free `m05-terraform-test` lab. See [Labs: Costs and cleanup](../labs/README.md#costs-and-cleanup) before running the paid ones.

### Quick Example

Read an existing secret ephemerally and pass it to RDS through a write-only argument, so the password never appears in plan or state (Terraform 1.11+, AWS provider 6.x):

```hcl
ephemeral "aws_secretsmanager_secret_version" "db" {
  secret_id = "app/db/password"
}

resource "aws_db_instance" "main" {
  identifier          = "app-db"
  engine              = "mysql"
  instance_class      = "db.t3.micro"
  allocated_storage   = 20
  username            = "admin"
  skip_final_snapshot = true

  # Write-only: sent to AWS, never stored in state.
  password_wo         = ephemeral.aws_secretsmanager_secret_version.db.secret_string
  password_wo_version = 1 # bump to rotate

  lifecycle {
    prevent_destroy = true
  }
}
```

The [m05-secrets lab](../labs/m05-secrets/README.md) shows how to verify that no plaintext password reaches state.

## 9. Practical Exercises

Work through the [Module 5 Exercises](./exercises.md), including the final capstone challenge. Then try these scenario challenges:

1. **Pipeline hardening:** Extend the `m05-ci` workflow with tflint, Checkov or Trivy, and `terraform test` steps before plan. Make the job fail on a deliberately public bucket.
2. **Split roles:** Create a read-only plan role trusted for `pull_request` and a write apply role trusted only for `ref:refs/heads/main`. Prove a PR cannot assume the apply role.
3. **Secret audit:** Take the RDS lab from Module 4, search its state for the password, then refactor to `manage_master_user_password` or `password_wo` and show the value is gone.
4. **Promotion drill:** Build `environments/dev` and `environments/prod` that call one versioned module. Change the module, promote it to dev, and write down exactly which files change for prod.
5. **Failure recovery:** Interrupt an apply (for example by revoking a permission mid-run), then recover: release the lock safely, re-plan, and explain why state now reflects the partially applied resources.

## 10. System Design Interview Questions

<details>
<summary><strong>Q1. What checks would you run on a Terraform pull request, and in what order?</strong></summary>

Cheapest and fastest first, so feedback is quick: `terraform fmt -check`, `terraform init -backend=false` plus `terraform validate`, tflint, a security scanner (Checkov or Trivy), and `terraform test` with mocked providers. Only then initialise the real backend and run `terraform plan -out=tfplan`, post the plan to the PR, and upload the plan as an artifact. A strong answer mentions blocking merge on failure via branch protection, pinning tool versions, and running a policy check against the plan JSON, because some issues only appear once values are known.

</details>

<details>
<summary><strong>Q2. How do you keep secrets out of Terraform state?</strong></summary>

First, avoid giving Terraform the secret at all: RDS `manage_master_user_password = true` lets AWS generate and rotate it in Secrets Manager. When Terraform must handle it, use an ephemeral resource (for example `ephemeral "random_password"` or `ephemeral "aws_secretsmanager_secret_version"`) and pass it to a write-only argument such as `password_wo`, `secret_string_wo`, or `value_wo`, which are never persisted. Rotation is triggered by bumping the matching `_version` argument because Terraform cannot diff write-only values. Mention that `sensitive = true` only redacts CLI output, and that state must still be encrypted, access-controlled, and versioned because other sensitive data lands there.

</details>

<details>
<summary><strong>Q3. How would you test a Terraform module?</strong></summary>

Use a test pyramid. At the base, static checks (`validate`, tflint, scanners). Next, `terraform test` unit tests with `mock_provider` and `command = plan` that assert defaults, tag merging, security attributes, and validation rules via `expect_failures`; these are free and run on every PR. Above that, integration tests with `command = apply` against a sandbox account, run nightly or before release, which Terraform destroys at the end. Terratest is an option when you need Go-based checks such as HTTP requests. Trade-off: mocks are fast but cannot catch API-side rejections; integration tests catch them but cost money and time.

</details>

<details>
<summary><strong>Q4. How should CI authenticate to AWS?</strong></summary>

With OIDC federation, not stored access keys. GitHub issues a signed token per job, AWS validates it against the registered identity provider, and `sts:AssumeRoleWithWebIdentity` returns credentials that expire within the hour. The trust policy must pin `aud` to `sts.amazonaws.com` and `sub` to specific repositories and refs, for example `repo:ORG/REPO:ref:refs/heads/main`. A senior answer separates plan and apply roles, scopes permissions per environment or account, and notes that a wildcard `sub` lets any repository assume the role.

</details>

<details>
<summary><strong>Q5. How do you structure Terraform for dev, staging, and prod across multiple AWS accounts?</strong></summary>

One directory per environment calling shared, versioned modules, a separate state file per environment, and ideally a separate AWS account per environment under AWS Organizations. CI assumes a different role per account, so a dev pipeline physically cannot touch prod. Large estates further split state by layer (network, data, app) to reduce blast radius and lock contention, exchanging values through outputs or SSM parameters. Workspaces are fine for ephemeral or near-identical environments but make it easy to apply to the wrong one; Terragrunt removes repeated backend and provider blocks once there are many stacks.

</details>

<details>
<summary><strong>Q6. An apply fails halfway through. What do you do?</strong></summary>

Do not panic or edit state by hand. Terraform records every resource that was successfully created or changed, so state reflects partial progress. Read the error, check whether the lock was released (use `terraform force-unlock` only when you are certain no run is active), fix the cause, and run a fresh `terraform plan`; it will show only the remaining work. If the failure left a tainted or half-created resource, the plan will propose replacing it. If something was created outside state (rare), use `import`. A strong answer mentions state versioning on the bucket as a recovery path and post-incident steps such as adding a test or policy so it cannot recur.

</details>

<details>
<summary><strong>Q7. How do you prevent a Terraform change from deleting production data?</strong></summary>

Layer controls: `prevent_destroy` on stateful resources, `moved` blocks for refactors so renames are not destroy/create, deletion protection on the AWS side (for example RDS `deletion_protection`), mandatory plan review, a policy check that fails if a plan deletes or replaces resources of certain types in prod, and a protected environment with required reviewers. Apply the saved plan so nothing changes between review and apply. Backups and S3 state versioning cover the cases where everything else fails.

</details>

<details>
<summary><strong>Q8. What is policy as code and where does it fit in a Terraform pipeline?</strong></summary>

Rules expressed as code and evaluated automatically: for example "no public S3 buckets", "all resources tagged with Owner", or "no instance types larger than X in dev". Static scanners (Checkov, Trivy) evaluate HCL before plan; OPA/Conftest or Sentinel evaluate the plan JSON after plan, where computed values are known. Policies should be versioned, reviewed like code, and have a documented exception process. Distinguish advisory from mandatory policies so teams can adopt them gradually.

</details>

<details>
<summary><strong>Q9. Design a Terraform CI/CD platform for 20 product teams.</strong></summary>

Key elements: a shared, versioned module registry owned by a platform team, with `terraform test` and release tags; a reusable pipeline template (GitHub Actions reusable workflow or HCP Terraform) so every team gets the same checks; one AWS account per team per environment, with OIDC roles per repository and per environment; separate state per stack with native S3 locking; mandatory policy checks and production approvals; cost estimation on PRs; and drift detection via scheduled plans. Trade-offs to discuss: self-managed Actions is cheaper and flexible but you own state, auditing, and policy plumbing; HCP Terraform or a similar platform gives these out of the box at a licence cost. Mention concurrency (per-stack locks, `concurrency` groups), and how module version bumps are rolled out to consumers.

</details>

## 11. Official References and Further Reading

- [Terraform tests](https://developer.hashicorp.com/terraform/language/tests) - `terraform test`, `run` blocks, assertions
- [Mocks in tests](https://developer.hashicorp.com/terraform/language/tests/mocking) - `mock_provider`, `override_resource`, `override_data`
- [Ephemeral resources](https://developer.hashicorp.com/terraform/language/resources/ephemeral) - values that are never persisted
- [Manage sensitive data](https://developer.hashicorp.com/terraform/language/manage-sensitive-data) - sensitive values, write-only arguments, and state
- [Automate Terraform with GitHub Actions](https://developer.hashicorp.com/terraform/tutorials/automation/github-actions) - official automation tutorial
- [Running Terraform in automation](https://developer.hashicorp.com/terraform/tutorials/automation/automate-terraform) - `TF_IN_AUTOMATION`, saved plans, non-interactive runs
- [Configuring OpenID Connect in Amazon Web Services](https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/configuring-openid-connect-in-amazon-web-services) - GitHub OIDC with AWS
- [AWS Secrets Manager User Guide](https://docs.aws.amazon.com/secretsmanager/latest/userguide/intro.html) - secrets, rotation, pricing
- [AWS Systems Manager Parameter Store](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-parameter-store.html) - SecureString parameters and tiers
- [TFLint](https://github.com/terraform-linters/tflint) - linter and AWS ruleset
- [Checkov](https://www.checkov.io/) - policy-as-code scanner for IaC
- [Trivy](https://trivy.dev/) - misconfiguration scanner that absorbed tfsec
- [Terragrunt documentation](https://terragrunt.gruntwork.io/docs/) - DRY backends, providers, and dependencies

## Next Steps

Congratulations on reaching the end of the core course. You have gone from your first resource to production-grade workflows: tested modules, secure pipelines, secrets kept out of state, and isolated environments.

Put it all together in the [Capstone: Three-Tier AWS Application](../capstone/README.md), which combines the VPC, ALB/ASG, RDS, remote state, and OIDC pipeline patterns into one stack (≈ $3–5/day while running, so destroy it after each session).

Then continue to [Module 6: Advanced Language & Operations](../06-advanced-language-ops/README.md), which covers custom conditions, large refactors, state recovery, drift detection, ephemeral values, reusable module design, and performance at scale.

Along the way:

- Practice regularly and build real projects in a sandbox account with a budget alarm
- Consider the HashiCorp Terraform Associate certification
- Follow the Terraform changelog and [Supported Versions](../resources/versions.md) as features evolve
- Always destroy resources after learning, and never commit secrets or state files
