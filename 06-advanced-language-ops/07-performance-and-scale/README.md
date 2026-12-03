# Lesson 7: Performance & Large Codebases

**Duration:** 60 minutes | **Level:** Advanced

## Table of Contents

- [Why Plans Get Slow](#why-plans-get-slow)
- [CLI Flags That Affect Speed](#cli-flags-that-affect-speed)
- [Splitting State](#splitting-state)
- [Sharing Data Between Stacks](#sharing-data-between-stacks)
- [Provider Plugin Cache](#provider-plugin-cache)
- [Diagnosing Slowness](#diagnosing-slowness)
- [Caching in CI](#caching-in-ci)
- [Repository Layout: Mono-repo vs Multi-repo](#repository-layout-mono-repo-vs-multi-repo)
- [Beyond Plain Terraform: Stacks and Terragrunt](#beyond-plain-terraform-stacks-and-terragrunt)
- [Hands-On: Measuring Plan and Apply Time](#hands-on-measuring-plan-and-apply-time)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why Plans Get Slow

A small configuration plans in seconds. A configuration that has grown for two years can take ten minutes or more. The time almost always goes to the same places:

| Cause | What happens | Symptom |
|-------|--------------|---------|
| **Refreshing many resources** | Every managed resource in state is read from the AWS API on every plan | Plan time grows with resource count |
| **API rate limits** | AWS throttles bursts of `Describe*` and `Get*` calls; the provider backs off and retries | Plans slow down unpredictably, `Throttling` / `Rate exceeded` in debug logs |
| **Many data sources** | Data sources are read on every plan, including with `-refresh=false` | Slow even when nothing changed |
| **One huge state** | Everything is locked, refreshed and planned together | Long locks, merge queues, huge plan output nobody reads |
| **Provider downloads** | `terraform init` downloads large provider binaries (the AWS provider is hundreds of MB) | Slow CI jobs before planning even starts |
| **Slow resources** | Some resources (RDS, CloudFront, EKS) take minutes to create or update | Long applies |

Only the last one is unavoidable. The others are design choices.

## CLI Flags That Affect Speed

### -parallelism=n

Terraform walks the dependency graph and runs up to **10** operations at once by default. Independent resources are refreshed, created and destroyed concurrently.

```bash
terraform plan -parallelism=20    # more concurrency
terraform apply -parallelism=5    # less concurrency
```

| Setting | When it helps | Risk |
|---------|---------------|------|
| Higher (20-30) | Many independent resources, generous API limits | More throttling; the provider spends time retrying |
| Lower (2-5) | You are hitting rate limits, or an API is fragile | Everything takes longer |
| Default (10) | Most configurations | - |

Parallelism cannot speed up a chain of dependent resources. If resource B needs A's ID, B waits no matter how high the setting is.

### -refresh=false

```bash
terraform plan -refresh=false
```

This skips reading managed resources from AWS and plans against the values already in state. It can cut plan time dramatically, but it is **planning against a possibly stale picture**:

- Drift (manual console changes) is not detected, so the plan may be wrong
- A resource deleted outside Terraform still looks present
- Data sources are **still read**, so it does not remove their cost

Use it for fast feedback while iterating on a change in a dev environment. Do not use it for the plan you apply to production. Run `terraform plan -refresh-only` regularly so drift is still detected.

### -target

```bash
terraform plan -target=aws_instance.web
```

`-target` limits the plan to one address and its dependencies. Terraform warns on every targeted run because the result is a **partial view**: anything not targeted is ignored, even if it depends on what you changed.

| Acceptable | Not acceptable |
|------------|----------------|
| Recovering from a broken apply in an emergency | Routine "just plan my part" workflow |
| Creating a resource whose ID another resource needs for `for_each` keys | Working around a slow plan every day |
| One-off bootstrapping steps | CI pipelines |

If people reach for `-target` routinely, the state is too big. Split it.

## Splitting State

The real fix for slow plans is **smaller states**. Split along three lines:

| Split by | Question to ask | Example |
|----------|-----------------|---------|
| **Lifecycle** | How often does it change? | VPC changes yearly; app changes daily |
| **Ownership** | Which team approves changes? | Platform team owns networking; app team owns services |
| **Blast radius** | What breaks if this apply goes wrong? | A bad app apply must not be able to delete the database |

A common layout:

```text
infrastructure/
├── network/          # VPC, subnets, NAT, Transit Gateway   - changes rarely
├── data/             # RDS, S3 data buckets, KMS keys       - protected, few people
├── platform/         # EKS/ECS clusters, shared ALBs        - platform team
└── apps/
    ├── orders/       # one state per service                - changes daily
    └── payments/
```

Each directory has its own backend key, so each has its own lock and its own plan. An app team's plan refreshes dozens of resources instead of thousands.

| Too big | About right | Too small |
|---------|-------------|-----------|
| Plans take many minutes, everyone queues for the lock | Plans in well under a minute, one team per state | Dozens of tiny states, every change needs coordinated applies in a set order |

To move resources into a new state, add `removed` blocks with `lifecycle { destroy = false }` in the old configuration and `import` blocks in the new one. Plan the split as a refactoring project, one layer at a time.

## Sharing Data Between Stacks

Once state is split, the app stack still needs the VPC ID. There are three common approaches.

### Option 1: Data sources (look it up)

```hcl
data "aws_vpc" "main" {
  tags = {
    Name = "platform-vpc"
  }
}

data "aws_subnets" "private" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.main.id]
  }

  tags = {
    Tier = "private"
  }
}
```

### Option 2: SSM parameters (publish and subscribe)

The producing stack writes values to Parameter Store:

```hcl
resource "aws_ssm_parameter" "vpc_id" {
  name  = "/platform/network/vpc_id"
  type  = "String"
  value = aws_vpc.main.id
}
```

The consuming stack reads them:

```hcl
data "aws_ssm_parameter" "vpc_id" {
  name = "/platform/network/vpc_id"
}
```

### Option 3: terraform_remote_state (read the other state)

```hcl
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "my-org-terraform-state"
    key    = "network/terraform.tfstate"
    region = "us-east-1"
  }
}

locals {
  vpc_id = data.terraform_remote_state.network.outputs.vpc_id
}
```

### Comparison

| | Data sources | SSM parameters | `terraform_remote_state` |
|--|--------------|----------------|--------------------------|
| **Coupling** | Loose (tags/filters) | Loose (agreed parameter names) | Tight (backend location and output names) |
| **Consumer permissions** | Read the AWS resources | `ssm:GetParameter` on a path | Read access to the **entire** producer state file |
| **Exposes secrets?** | No | Only what is published | Yes - the consumer can read everything in that state |
| **Works across tools** | Yes | Yes (apps, scripts, CDK, other Terraform) | Terraform only |
| **Explicit contract** | No | Yes (parameter paths) | Yes (outputs) |
| **Cost** | Free | Standard parameters free | Free |

Prefer **SSM parameters** or **data sources**. Use `terraform_remote_state` only when both stacks are owned by the same team, because the consumer needs read access to the whole producer state, including any sensitive values in it.

## Provider Plugin Cache

Without a cache, every working directory downloads its own copy of every provider. With many stacks this wastes minutes and gigabytes.

Enable a shared cache with an environment variable:

```bash
mkdir -p "$HOME/.terraform.d/plugin-cache"
export TF_PLUGIN_CACHE_DIR="$HOME/.terraform.d/plugin-cache"
```

Or permanently in the CLI configuration file (`~/.terraformrc` on Linux and macOS, `%APPDATA%\terraform.rc` on Windows):

```hcl
plugin_cache_dir = "$HOME/.terraform.d/plugin-cache"
```

The directory must already exist. After `terraform init`, providers in `.terraform/providers` are symlinks into the cache.

**The cache and the lock file:** Terraform uses a cached provider only when the working directory's `.terraform.lock.hcl` already records a checksum for it. In a brand-new directory with no lock file, `init` still downloads from the registry (and fills the cache). Once the lock file exists, later `init` runs print `Using ... from the shared cache directory`. This is another reason to commit lock files for root modules.

## Diagnosing Slowness

### Debug logs

```bash
# Everything (Terraform core and providers) to a file
TF_LOG=DEBUG TF_LOG_PATH=./terraform-debug.log terraform plan

# Only provider logs (for example, AWS API calls and retries)
TF_LOG_PROVIDER=DEBUG TF_LOG_PATH=./provider-debug.log terraform plan

# Only Terraform core
TF_LOG_CORE=DEBUG TF_LOG_PATH=./core-debug.log terraform plan
```

| Variable | Purpose |
|----------|---------|
| `TF_LOG` | Log level for core and providers: `TRACE`, `DEBUG`, `INFO`, `WARN`, `ERROR` |
| `TF_LOG_CORE` | Log level for Terraform core only |
| `TF_LOG_PROVIDER` | Log level for providers only |
| `TF_LOG_PATH` | Write logs to a file instead of stderr |

What to look for:

- **Long gaps between timestamps** - something was waiting on an API
- **Throttling** - search for `Throttling`, `Rate exceeded` or `RequestLimitExceeded` together with retry messages
- **The same data source read many times** - often a data source inside a module used with `count` or `for_each`

Debug logs can contain sensitive values. Do not paste them into tickets or chat without reviewing them, and delete them when you are done.

### Dependency graph

```bash
terraform graph > graph.dot
dot -Tsvg graph.dot > graph.svg   # requires Graphviz
```

By default `terraform graph` shows a summary of resource relationships. Use `terraform graph -type=plan` for the full evaluation graph. Look for long dependency chains: they limit how much parallelism can help. A frequent cause is a `depends_on` on a whole module, which makes every resource in it wait for everything the module depends on.

### Time it

The simplest tool is the most useful:

```bash
time terraform plan -input=false -lock=false > /dev/null
```

Measure before and after each change so you know whether it helped.

## Caching in CI

CI runners start empty, so every job downloads providers again. Cache the plugin directory keyed on the lock file:

```yaml
env:
  TF_PLUGIN_CACHE_DIR: ${{ github.workspace }}/.terraform.d/plugin-cache

steps:
  - uses: actions/checkout@v4

  - uses: hashicorp/setup-terraform@v3
    with:
      terraform_version: 1.17.2

  - name: Create plugin cache directory
    run: mkdir -p "$TF_PLUGIN_CACHE_DIR"

  - name: Cache Terraform providers
    uses: actions/cache@v4
    with:
      path: ${{ github.workspace }}/.terraform.d/plugin-cache
      key: terraform-providers-${{ runner.os }}-${{ hashFiles('**/.terraform.lock.hcl') }}

  - run: terraform init -input=false
```

Other CI speed-ups:

- Run plans for changed stacks only (path filters per directory)
- Run independent stacks as parallel jobs
- Keep `fmt`, `validate`, `tflint` and `terraform test` with mocks in a fast job that needs no credentials

See [CI/CD with Terraform](../../05-advanced/03-cicd-with-terraform/README.md) for the full pipeline.

## Repository Layout: Mono-repo vs Multi-repo

| | Mono-repo | Multi-repo |
|--|-----------|------------|
| **Structure** | All stacks and modules in one repository | Modules and/or stacks in separate repositories |
| **Module changes** | Change module and callers in one pull request | Release a module version, then bump callers |
| **Visibility** | Everyone sees everything | Access controlled per repository |
| **CI** | Needs path filters to plan only changed stacks | Each repo has a simple pipeline |
| **Versioning** | Callers often use local paths (always latest) | Callers pin tags, upgrade deliberately |
| **Scales to** | Many stacks with good tooling and CODEOWNERS | Many teams with independent release cycles |
| **Common pitfall** | One change triggers plans everywhere | Version drift: stacks stuck on old module versions |

Many organisations use a hybrid: **reusable modules in their own repositories** (versioned, as in [Module Design for Reuse](../06-module-design/README.md)) and **live stacks in a mono-repo** per team or per business unit.

## Beyond Plain Terraform: Stacks and Terragrunt

When you manage dozens of states with the same shape (per region, per account, per environment), orchestration becomes the problem. Two tools target it:

| Tool | What it adds | Consider it when |
|------|--------------|------------------|
| **Terraform Stacks** (HCP Terraform) | Declares components and deployments together; HCP Terraform orchestrates plans and applies across them, passing outputs between components | You already use HCP Terraform and deploy the same infrastructure to many environments or regions |
| **Terragrunt** (Gruntwork, open source) | A wrapper that generates backend config, keeps stacks DRY and runs commands across many directories in dependency order | You have many directories with repeated backend and provider boilerplate and do not use HCP Terraform |

Neither is required for a well-split codebase. A planned later module will cover both in more detail; until then, see the official documentation for each.

## Hands-On: Measuring Plan and Apply Time

This exercise uses only local providers (`random`, `time` and `external`), so it needs no AWS credentials and costs nothing. It needs `sh` and `sleep`, which are available on Linux, macOS and WSL.

The configuration simulates three things that make real plans slow: many resources in state, resources that are slow to create, and data sources that call a slow API.

### Step 1: Create a working directory and enable the plugin cache

```bash
mkdir -p "$HOME/.terraform.d/plugin-cache"
export TF_PLUGIN_CACHE_DIR="$HOME/.terraform.d/plugin-cache"

mkdir -p ~/terraform-performance-demo
cd ~/terraform-performance-demo
```

### Step 2: Create main.tf

```hcl
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.13"
    }
  }
}

variable "resource_count" {
  description = "How many cheap resources to keep in state"
  type        = number
  default     = 500
}

# Many small resources: simulates a large state file
resource "random_id" "many" {
  count       = var.resource_count
  byte_length = 4
}

# Slow creates: simulates resources that take time to provision
resource "time_sleep" "slow_create" {
  count           = 10
  create_duration = "3s"
}

# Slow reads: simulates data sources that call a slow API on every plan
data "external" "slow_lookup" {
  count   = 5
  program = ["sh", "-c", "sleep 1; echo '{\"status\":\"ok\"}'"]
}
```

### Step 3: Initialize and apply with default parallelism

```bash
terraform init
time terraform apply -auto-approve > /dev/null
```

Record the `real` time. The ten 3-second sleeps run concurrently because the default parallelism is 10.

### Step 4: Compare plan times

Run each command and record the `real` time:

```bash
time terraform plan > /dev/null                    # A: default
time terraform plan -parallelism=1 > /dev/null     # B: one operation at a time
time terraform plan -parallelism=30 > /dev/null    # C: more concurrency
time terraform plan -refresh=false > /dev/null     # D: no refresh
```

What to compare:

| Run | What you should see | Why |
|-----|---------------------|-----|
| A vs B | B is several seconds slower | The five 1-second data source reads, and 500 refreshes, now run one after another |
| A vs C | Little or no difference | Nothing here is limited by concurrency 10; with real APIs, higher values can even be slower because of throttling |
| A vs D | Little or no difference | Local resources refresh instantly, and data sources are still read with `-refresh=false` |

Run D is the surprising one. Against AWS, each of those 500 refreshes would be an API call, and `-refresh=false` would save a lot of time. Here it shows the other lesson: **data sources are not skipped**, so slow data sources stay slow.

Confirm it:

```bash
terraform plan -refresh=false | grep "Reading"
```

You see five `data.external.slow_lookup[...]: Reading...` lines.

### Step 5: Compare apply parallelism

```bash
terraform destroy -auto-approve > /dev/null
time terraform apply -parallelism=2 -auto-approve > /dev/null
```

Compare with Step 3. With only two operations at a time, the ten 3-second sleeps run in five batches, so the apply takes noticeably longer. This is what lowering parallelism costs you when you use it to avoid API throttling.

### Step 6: Try the plan with more resources

```bash
time terraform plan -var="resource_count=1500" > /dev/null
```

The plan now also proposes 1,000 new resources. Plan time grows with resource count even when every resource is local. Imagine each of them as an AWS API call, and you have the case for splitting state.

### Step 7: Look at the debug log and graph

```bash
TF_LOG=DEBUG TF_LOG_PATH=./terraform-debug.log terraform plan > /dev/null
wc -l terraform-debug.log
grep -c "external" terraform-debug.log

terraform graph
```

The debug log has thousands of lines even for this small plan, which is why you write it to a file. The graph output is short: three resource blocks with no dependencies between them, so Terraform can work on all of them in parallel.

### Step 8: Confirm the plugin cache works

```bash
ls "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp"

rm -rf .terraform
terraform init | grep -i "cache"
```

The second `init` prints `Using hashicorp/... from the shared cache directory` for each provider instead of downloading it, because the lock file from Step 3 already records the checksums.

### Step 9: Clean up

```bash
terraform destroy -auto-approve
cd ~
rm -rf ~/terraform-performance-demo
```

Keep the plugin cache directory. Add the `export TF_PLUGIN_CACHE_DIR=...` line to your shell profile, or set `plugin_cache_dir` in `~/.terraformrc`, so every project benefits.

## Best Practices

- **Split state by lifecycle, ownership and blast radius** - this is the fix that actually scales
- **Measure before tuning** - `time terraform plan` before and after each change
- **Leave parallelism at 10 unless you have evidence** - raise it for many independent resources, lower it when throttled
- **Use `-refresh=false` only for fast local iteration** - never for the plan you apply to production
- **Reserve `-target` for emergencies** - routine use is a sign the state is too big
- **Prefer SSM parameters or data sources over `terraform_remote_state`** - they expose less and couple less
- **Keep data sources out of hot paths** - especially inside modules called with `count` or `for_each`
- **Enable the plugin cache locally and in CI** - and commit `.terraform.lock.hcl` for root modules so the cache is used
- **Treat debug logs as sensitive** - review before sharing and delete afterwards

## Summary

- Slow plans come from refreshing many resources, API rate limits, data sources and oversized states
- `-parallelism` changes concurrency, not dependency chains; the default is 10
- `-refresh=false` skips managed resource refresh but still reads data sources and can hide drift
- `-target` is for emergencies, not for daily work
- Split state by lifecycle, ownership and blast radius, then share values through data sources or SSM parameters
- `TF_PLUGIN_CACHE_DIR` or `plugin_cache_dir` avoids repeated provider downloads; CI should cache it keyed on the lock file
- `TF_LOG`, `TF_LOG_PROVIDER`, `TF_LOG_PATH` and `terraform graph` help you find where the time goes
- Terraform Stacks and Terragrunt orchestrate many states; a planned later module covers them in depth

## Next Steps

Complete the [Module 6 Exercises](../exercises.md), then review the [Module 6 overview](../README.md).
