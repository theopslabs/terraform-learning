# Module 7: Professional AWS with Terraform

**Duration:** ~9-11 hours | **Level:** Advanced | **Prerequisites:** Modules 1-6 completed

## 1. Overview and Learning Objectives

Modules 1-6 taught the language, the workflow, and the operating discipline. This module applies all of it to the AWS patterns that separate a personal project from a professional platform: **separate accounts, deliberate IAM, serverless and container workloads, the edge, observability, and private networking that does not quietly cost a fortune.**

The emphasis is not on learning more AWS services for their own sake. It is on the Terraform decisions around them: where the account boundary sits, who can assume which role, what belongs in one stack, what will page someone at 3 a.m., and which network path is both safer and cheaper.

### Visual Workflow Connection

This module makes the Plan and Apply stages **account-aware, permission-aware, and cost-aware**:

- **Multi-account providers** put the same Write → Plan → Apply loop behind an explicit role assumption and an account guard rail
- **IAM deep dives** decide whether the plan's API calls are allowed, and why an SCP can veto a policy that looks correct
- **Serverless, containers, and edge services** grow the dependency graph without growing the operational team
- **Observability and private networking** feed Plan and Apply back into cost and reliability decisions

See the [Visual Workflow Guide](../resources/visual-workflow-guide.md#module-7-professional-aws) for how the seven lessons extend the base diagram.

### Learning Objectives

By the end of this module, you will be able to:

- Design an account and state layout that isolates environments and blocks the wrong-account apply
- Write and troubleshoot identity, resource, and trust policies, including boundaries and condition keys
- Build a serverless API with correctly packaged code, a least-privilege execution role, and managed logs
- Choose between Lambda, ECS on Fargate, ECS on EC2, and EKS, and wire a container service to an ALB
- Manage DNS, ACM certificates, and CloudFront with private origins in Terraform
- Define logs, metric filters, alarms, and dashboards as code with deliberate retention and routing
- Reduce NAT Gateway spend with gateway and interface endpoints, and evaluate PrivateLink and Transit Gateway

## 2. Core Concepts and Architecture

**An account is the strongest boundary.** Tags organise resources inside an account; separate accounts isolate blast radius, quotas, billing, and compliance scope. Terraform crosses that boundary by **role chaining**: a trust policy in the target account plus `sts:AssumeRole` in the source. One `provider "aws"` block with an alias per account, one state per stack per environment, and a `precondition` on the resolved account ID turn "please be careful" into a failed plan. See [Lesson 1: Multi-Account AWS](./01-multi-account/README.md#the-account-guard-rail).

**IAM is one veto, then several gates.** An explicit deny always wins; an SCP sets a ceiling and never grants; a permission boundary caps identity policies; and a resource policy may grant access on its own. Most IAM surprises come from confusing a trust policy (which needs a `Principal`) with a permissions policy (which must not have one), or from condition operators such as `ForAllValues` matching an empty request. See [Lesson 2: IAM Deep Dive](./02-iam-deep-dive/README.md#how-a-request-is-decided).

**Serverless is a workload shape, not a default.** Lambda fits bursty, event-driven, and low-traffic work; it is a poor fit for sustained high throughput, jobs over 15 minutes, or workloads needing more than 10 GB of memory. Terraform owns the packaging (`archive_file` and `source_code_hash`), the execution role, the log group with retention, and the event source. See [Lesson 3: Serverless with Terraform](./03-serverless/README.md#packaging-code-with-archive_file).

**Containers without a control plane.** ECS is four objects — cluster, task definition, task, and service — and Fargate removes host management without an EKS control-plane bill. The execution role pulls images and writes logs; the task role is what application code assumes, and the two must stay separate. Never configure the Kubernetes or Helm provider from a cluster created in the same apply. See [Lesson 4: Containers on AWS](./04-containers/README.md#choosing-a-compute-platform).

**The edge is the part users experience.** Route 53, ACM, and CloudFront are the resources most often "fixed" in the console during an outage, which is exactly why they belong in code. Keep the origin private, sign CloudFront requests with OAC, and remember that CloudFront certificates must live in `us-east-1` regardless of where the rest of the stack runs. See [Lesson 5: Edge, DNS and Certificates](./05-edge-and-dns/README.md#cloudfront-in-front-of-a-private-s3-bucket).

**Observability created with the resource is observability that survives.** AWS creates log groups with retention set to never expire; Terraform should create them first, with a retention and a lifecycle. Metric filters, alarms, composites, and dashboards are code, so thresholds are reviewed and dimensions stay real references. Every alarm needs an owner, a runbook, and a deliberate `treat_missing_data`. See [Lesson 6: Observability as Code](./06-observability/README.md#log-groups-and-the-retention-cost-trap).

**Private traffic should not pay the NAT tax.** A NAT Gateway bills hourly per gateway and per GB processed, including traffic to AWS services in the same region. Gateway endpoints for S3 and DynamoDB are free; interface endpoints bill per endpoint per AZ but often pay for themselves for ECR and CloudWatch Logs. Measure with flow logs and Cost Explorer before assuming an endpoint is worth it. See [Lesson 7: Private Networking and Cost Control](./07-private-networking/README.md#the-nat-gateway-problem).

## 3. Architecture Diagrams

A multi-account Terraform run. The engineer authenticates once, CI assumes a per-account OIDC role, and each provider alias assumes a deploy role and checks the resolved account before planning:

```mermaid
flowchart LR
    U["Engineer or CI"] --> O["OIDC / SSO identity"]
    O --> S["Shared services account<br/>state, KMS, logging"]
    O --> P["Prod account<br/>deploy role + boundary"]
    O --> D["Dev account<br/>deploy role + boundary"]
    S --> B["S3 state bucket<br/>one key per stack"]
    P --> PR["Production stack<br/>precondition on account ID"]
    D --> DR["Dev stack<br/>precondition on account ID"]
    PR --> A["AWS resources"]
    DR --> A
```

The serverless request path. Terraform creates every box, including the log group that Lambda would otherwise create with infinite retention:

```mermaid
sequenceDiagram
    participant C as Client
    participant API as API Gateway HTTP API
    participant L as Lambda
    participant D as DynamoDB
    participant CW as CloudWatch Logs
    C->>API: POST /items
    API->>L: Invoke with JSON event
    L->>D: PutItem using task-scoped role
    L->>CW: Write logs, retention set by Terraform
    D-->>L: Success
    L-->>API: 201 response
    API-->>C: JSON result
```

The private-subnet cost decision. Read top to bottom and stop at the first matching path:

```mermaid
flowchart TD
    A["Private subnet needs an AWS service"] --> B{"S3 or DynamoDB?"}
    B -- Yes --> C["Free gateway endpoint"]
    B -- No --> D{"High volume or security requirement?"}
    D -- No --> E["NAT Gateway, then measure"]
    D -- Yes --> F{"Service supports PrivateLink?"}
    F -- Yes --> G["Interface endpoint per AZ"]
    F -- No --> H["NAT Gateway or VPC peering/TGW"]
    G --> I["Check hourly cost, flow logs, and DNS"]
```

## 4. Real-World Engineering Scenarios

### The CI token that could reach production and dev

- **Situation:** A single long-lived AWS access key is stored in GitHub Actions and has administrator access in every account.
- **What goes wrong:** A compromised workflow or a misconfigured branch can destroy any environment, and rotating the key breaks every pipeline at once.
- **Terraform answer:** Use GitHub OIDC with one role per account per environment, pin the trust policy `:sub` to a repository and ref, separate plan and apply roles, and add an account-ID precondition to every root. See [Lesson 1: Per-Account OIDC Roles for CI](./01-multi-account/README.md#per-account-oidc-roles-for-ci).

### The Lambda that kept its infinite logs

- **Situation:** A function is deployed by Terraform, and CloudWatch quietly creates its log group with retention set to never expire.
- **What goes wrong:** Debug logs accumulate for years, and the next `terraform destroy` cannot delete a log group Terraform never managed.
- **Terraform answer:** Create the `aws_cloudwatch_log_group` first with `retention_in_days`, reference it from the function, and let the dependency graph order creation and deletion correctly. See [Lesson 3: The CloudWatch Log Group Trap](./03-serverless/README.md#the-cloudwatch-log-group-trap).

### The EKS add-ons that could not plan

- **Situation:** One stack creates an EKS cluster and then configures the Kubernetes and Helm providers from that cluster's outputs.
- **What goes wrong:** The provider configuration depends on values unknown at plan time, so the first plan fails; on destroy, the providers are needed after the cluster is already gone.
- **Terraform answer:** Split platform and add-ons into separate stacks. Use `data "aws_eks_cluster"` and `data "aws_eks_cluster_auth"` in the add-on stack, or pass values from remote state. See [Lesson 4: EKS: An Overview](./04-containers/README.md#eks-an-overview).

### The NAT Gateway larger than the compute bill

- **Situation:** A private application pulls images from ECR, writes logs, and reads S3 through a NAT Gateway in three AZs.
- **What goes wrong:** The hourly charge is paid three times, and every gigabyte to an AWS service in the same region pays NAT processing on top of data transfer.
- **Terraform answer:** Add the free S3 and DynamoDB gateway endpoints to every private route table, add interface endpoints for ECR and CloudWatch Logs, and alarm on `BytesOutToDestination` so a change is visible the same day. See [Lesson 7: Which Endpoints Pay for Themselves](./07-private-networking/README.md#which-endpoints-pay-for-themselves).

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|
| Environment isolation | Tags in one account | One account per environment | You are learning or the workload is small and low-risk | Blast radius, quotas, billing, or compliance must be isolated |
| Cross-account access | Role chaining with `assume_role` | Long-lived access keys per account | Almost always: credentials are short-lived and auditable | Never for new designs; only as a migration fallback |
| Compute platform | Lambda | ECS on Fargate | Work is event-driven, spiky, or idle most of the day | Work runs longer than 15 minutes or needs steady throughput |
| Container orchestrator | ECS on Fargate | EKS | You need containers without a control-plane bill or Kubernetes skills | You already run Kubernetes or need its ecosystem |
| Origin access | CloudFront with OAC | Public S3 website endpoint | The bucket should never be directly readable | You accept a public bucket for a throwaway demo |
| Observability ownership | Alarms and dashboards in Terraform | Console-created monitoring | The resource and its monitoring share a lifecycle | Never for production; console alarms become orphans |
| NAT layout | One NAT Gateway per AZ | One shared NAT Gateway | Production needs AZ isolation | Dev can accept lower resilience for lower cost |
| Private AWS access | Gateway/interface endpoints | NAT Gateway for everything | Traffic is high-volume, predictable, or security-sensitive | The service has no endpoint and volume is low |

## 6. Technology Comparisons

### Compute platforms

| Dimension | Lambda | ECS on Fargate | ECS on EC2 | EKS |
|-----------|--------|----------------|------------|-----|
| Operational burden | Lowest | Low | Medium | Highest |
| Fixed monthly cost | $0 | $0 plus task usage | Instance cost | ~$73/month control plane plus nodes |
| Maximum execution time | 15 minutes | Unlimited | Unlimited | Unlimited |
| Scale to zero | Yes | Yes, with application autoscaling | Possible but slower | Possible but slower |
| Best fit | Events, cron, spiky APIs | Long-running services and workers | Spot, GPU, or host control | Teams already fluent in Kubernetes |

### IAM policy types

| Type | Attached to | Needs `Principal` | Grants | Typical Terraform |
|------|-------------|-------------------|--------|-------------------|
| Identity policy | User, group, or role | No | What the principal may do | `aws_iam_policy` plus attachment |
| Resource policy | S3, SQS, KMS, Lambda, and others | Yes | Who may use the resource | `aws_s3_bucket_policy`, `aws_kms_key.policy` |
| Trust policy | An IAM role | Yes | Who may assume the role | `assume_role_policy` |
| Permission boundary | An IAM user or role | No | The maximum identity permissions | `permissions_boundary` on the role |
| SCP | Organization, OU, or account | No | The maximum permissions in an account | `aws_organizations_policy` |

### Edge and origin options

| Option | Public origin? | Custom domain | Certificate region | Best for |
|--------|----------------|---------------|--------------------|----------|
| CloudFront plus OAC plus private S3 | No | Optional | `us-east-1` | Static sites and private assets |
| CloudFront plus ALB origin | No, if the ALB is locked down | Yes | `us-east-1` for CloudFront, regional for the ALB | Dynamic applications |
| S3 website endpoint | Yes | Optional | None | Throwaway demos only |
| API Gateway custom domain | Not applicable | Yes | Regional | APIs with their own DNS name |

### Private access options

| Option | Hourly cost | Per-GB cost | Works for | Terraform resource |
|--------|-------------|-------------|-----------|--------------------|
| Gateway endpoint | None | None | S3 and DynamoDB only | `aws_vpc_endpoint` with `vpc_endpoint_type = "Gateway"` |
| Interface endpoint | Per endpoint per AZ | Yes | Most AWS APIs and PrivateLink services | `aws_vpc_endpoint` with `vpc_endpoint_type = "Interface"` |
| NAT Gateway | Per gateway per AZ | Yes, plus data transfer | Any internet or AWS destination | `aws_nat_gateway` |
| Transit Gateway | Per attachment | Yes | Many VPCs and on-premises networks | `aws_ec2_transit_gateway` |

## 7. Best Practices and Anti-patterns

### Best Practices

- Put an account-ID precondition in every root module and set `expected_account_id` per environment
- Never put long-lived target-account keys in CI; assume roles from one trusted identity
- Keep provider configurations free of resource references, and bootstrap roles in a separate stack
- Give every Lambda and ECS service its own narrow task role and a Terraform-managed log group
- Build `container_definitions` with `jsonencode`, use immutable image tags, and enable the deployment circuit breaker
- Keep CloudFront origins private and use OAC with a bucket policy scoped to the distribution ARN
- Create alarms with an owner, a runbook URL, and a deliberate `treat_missing_data` setting
- Add free S3 and DynamoDB gateway endpoints to every private route table
- Measure endpoint and NAT usage with flow logs and Cost Explorer before changing the design
- Destroy every paid lab; the Module 7 runnable labs are designed to cost approximately nothing

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|
| One administrator role for every account | A single compromise or mistake reaches production and dev | One deploy role per account with a permission boundary |
| Using workspaces to separate accounts | Workspaces share one backend and one set of credentials; the boundary is imaginary | Separate root modules, state keys, and provider configurations |
| A `Principal` in a permissions policy | The policy is rejected or misunderstood as a trust policy | Put `Principal` only in trust and resource policies |
| Lambda deployed without a managed log group | Logs never expire and `destroy` leaves an orphan | Create the log group in Terraform with retention |
| `latest` image tags in task definitions | Terraform cannot tell when the image changed, and rollbacks are ambiguous | Pass an immutable tag or digest as a variable |
| Configuring Kubernetes providers in the cluster stack | Unknown values break the first plan; destroy order breaks the last apply | Separate platform and add-on stacks |
| CloudFront with a public S3 website origin | The bucket is reachable directly, bypassing the CDN and its controls | Private bucket plus OAC plus a distribution-scoped policy |
| Alarms without an owner or runbook | The page is ignored, or the alarm stays in `INSUFFICIENT_DATA` forever | Encode ownership and runbook links in the alarm |
| Sending all AWS traffic through NAT | You pay processing charges for traffic that never leaves AWS | Gateway endpoints for S3 and DynamoDB; interface endpoints where justified |

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|
| 1 | [Multi-Account AWS](./01-multi-account/README.md) | Organizations, role chaining, provider aliases, shared state, OIDC, account guard rails | 90 min |
| 2 | [IAM Deep Dive](./02-iam-deep-dive/README.md) | Policy evaluation, trust policies, boundaries, condition keys, Access Analyzer, testing | 90 min |
| 3 | [Serverless with Terraform](./03-serverless/README.md) | `archive_file`, Lambda, HTTP API, DynamoDB, execution roles, logs, concurrency | 90 min |
| 4 | [Containers on AWS](./04-containers/README.md) | ECS, task definitions, Fargate, ECR, ALB integration, autoscaling, EKS overview | 90 min |
| 5 | [Edge, DNS and Certificates](./05-edge-and-dns/README.md) | Route 53, ACM validation, CloudFront, OAC, cache policies, invalidations | 90 min |
| 6 | [Observability as Code](./06-observability/README.md) | Log retention, metric filters, alarms, composites, SNS, dashboards, X-Ray | 60 min |
| 7 | [Private Networking and Cost Control](./07-private-networking/README.md) | NAT costs, gateway and interface endpoints, endpoint policies, PrivateLink, TGW | 60 min |

### Labs

| Lab | Lessons | What you practise | Cost |
|-----|---------|-------------------|------|
| [m07-multi-account](../labs/m07-multi-account/README.md) | 1-2 | Cross-account deploy role, external ID, permission boundary, provider assumption, account precondition | $0 |
| [m07-serverless-api](../labs/m07-serverless-api/README.md) | 3 | HTTP API, Lambda packaging, DynamoDB, least-privilege role, managed logs | ~$0 in the Free Tier; destroy it |
| [m07-static-site-cdn](../labs/m07-static-site-cdn/README.md) | 5 | Private S3 origin, CloudFront with OAC, bucket policy scoped to the distribution | Effectively $0; destroy it |

Lesson 4 has a design exercise rather than a paid ECS lab. Lessons 6 and 7 reuse the [m04-alb-asg](../labs/m04-alb-asg/README.md), [m04-rds](../labs/m04-rds/README.md), [m04-vpc](../labs/m04-vpc/README.md), and [m05-terraform-test](../labs/m05-terraform-test/README.md) labs, or can be practised entirely offline with `mock_provider`.

### Quick Example

A second provider configuration that assumes a role in another account, plus the guard rail that refuses to run against the wrong one:

```hcl
data "aws_caller_identity" "current" {}

variable "expected_account_id" {
  type = string
}

provider "aws" {
  alias = "target"

  assume_role {
    role_arn     = "arn:aws:iam::${var.target_account_id}:role/terraform-deploy"
    session_name = "terraform-${var.environment}"
    external_id  = var.external_id
  }
}

resource "aws_s3_bucket" "artifacts" {
  provider = aws.target
  bucket   = "acme-artifacts-${var.environment}"

  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.expected_account_id
      error_message = "Refusing to plan: credentials are for ${data.aws_caller_identity.current.account_id}, expected ${var.expected_account_id}."
    }
  }
}
```

The provider block contains no resource references, so it is known before the plan starts. The precondition is the last line of defence: if the credentials resolve to the wrong account, nothing is created.

## 9. Practical Exercises

Work through the [Module 7 Exercises](./exercises.md). They build on the three Module 7 labs and lead into these scenario challenges:

1. **Two-account promotion:** Design dev and prod account layouts with one state bucket in a shared-services account, per-account OIDC roles, and a promotion workflow that plans in dev before applying to prod.
2. **Policy review:** Take an `AdministratorAccess` role from an early lab, add a permission boundary and an SCP, and explain which actions survive each layer. Prove it with `aws iam simulate-principal-policy` or a `terraform test`.
3. **Serverless hardening:** Add a DynamoDB condition that limits writes to the caller's own items, move the table name into an environment variable, and add an alarm on Lambda errors and throttles.
4. **Cost investigation:** Export a week of Cost Explorer data for `NatGateway` usage types, split the hourly and per-GB lines, and write the endpoint plan that would remove the largest line.
5. **Observability review:** Inventory every alarm in a stack, assign an owner, add a runbook URL, and delete or fix any alarm that never fires or is permanently in `INSUFFICIENT_DATA`.

## 10. System Design Interview Questions

<details>
<summary><strong>Q1. Why use multiple AWS accounts instead of tags in one account, and how does Terraform cross the boundary?</strong></summary>

An account is an API-level isolation boundary: quotas, billing, CloudTrail, GuardDuty, and IAM administrator scope all stop at the account edge. Tags are useful for ownership and cost allocation inside an account, but they depend on every principal tagging correctly forever and cannot enforce a hard boundary. Terraform crosses accounts by role chaining: a trust policy in the target account allows a source principal to call `sts:AssumeRole`, and the source needs an identity policy allowing that call. In practice each stack gets its own provider alias with an `assume_role` block, its own state key in a shared bucket, and a precondition on the resolved account ID. Short-lived OIDC roles replace long-lived keys in CI.

</details>

<details>
<summary><strong>Q2. Walk through how AWS decides whether an IAM request is allowed.</strong></summary>

Start with an explicit deny in any applicable policy: identity, resource, boundary, or SCP — that is final. Then an SCP must allow the action; SCPs only filter and never grant. If a permission boundary is present, both the identity policy and the boundary must allow the action. For same-account requests, the identity policy normally grants access. For cross-account requests, both the source identity policy and the target resource policy (or a role trust policy) must allow it. Session policies can narrow a role further. Strong answers mention that resource policies can grant in some cases without an identity policy, and that condition keys and the `Principal` element behave differently across policy types.

</details>

<details>
<summary><strong>Q3. When would you choose Lambda, Fargate, or EKS?</strong></summary>

Choose Lambda for event-driven, scheduled, spiky, or mostly idle workloads that finish within 15 minutes and fit the memory and runtime limits. Choose ECS on Fargate for long-running services, workers, or steady traffic where you want containers without managing hosts or paying an EKS control-plane fee. Add ECS on EC2 capacity when you need Spot savings beyond Fargate Spot, GPUs, privileged containers, or very large instance sizes. Choose EKS only when the organisation already runs Kubernetes or needs its ecosystem and multi-tenant platform model; the control plane costs about $73 per month per cluster before workloads, and upgrades and add-ons become your responsibility.

</details>

<details>
<summary><strong>Q4. Why does a Lambda deployment sometimes fail to update after the code changes?</strong></summary>

The function's `source_code_hash` is what tells Terraform the package changed. If the `archive_file` output path is reused and the hash argument is missing or computed from the wrong file, Terraform sees no change and leaves the old code in place. The fix is to have `archive_file` produce the zip and set `source_code_hash = filebase64sha256(archive_file.app.output_path)`, with the handler file included in the archive source. For larger builds, produce an immutable artifact in CI and pass its path or S3 key into Terraform, rather than zipping inside Terraform.

</details>

<details>
<summary><strong>Q5. How would you put a private S3 bucket behind CloudFront and prove it is not public?</strong></summary>

Keep all four S3 public-access blocks enabled, disable ACLs, and do not enable website hosting. Create a CloudFront distribution with the bucket's regional domain name as the origin and an Origin Access Control attached. The bucket policy grants `s3:GetObject` only to `cloudfront.amazonaws.com` and only when `AWS:SourceArn` equals the distribution ARN. Use the default CloudFront certificate if there is no custom domain; for a custom domain, the ACM certificate must be in `us-east-1`. Verify by requesting the object directly from the bucket URL and expecting `403`, then requesting it through CloudFront and expecting `200`. For a dynamic ALB origin, also restrict the ALB security group to CloudFront's managed prefix list.

</details>

<details>
<summary><strong>Q6. How do you design alerting so that it is useful rather than noisy?</strong></summary>

Alarm on symptoms users feel — error rate, latency percentiles, availability — and keep cause metrics on dashboards. Every alarm needs an owner, a runbook URL, and a deliberate `treat_missing_data` setting. Use M-of-N evaluation to avoid paging on a single harmless spike. Use composite alarms so one incident produces one page, and suppression during known deployments. Put thresholds and dimensions in Terraform next to the resources so they are reviewed and deleted together. Route by severity, and review the inventory quarterly: an alarm that never fires or is always in `INSUFFICIENT_DATA` is either broken or unnecessary.

</details>

<details>
<summary><strong>Q7. A private workload has a huge NAT Gateway bill. How do you investigate and reduce it?</strong></summary>

Split the bill into the hourly line and the per-GB processing line, grouped by usage type and AZ. Look at flow logs to see destinations. For S3 and DynamoDB, add free gateway endpoints to every private route table — a missed route table silently keeps the cost. For high-volume services such as ECR and CloudWatch Logs, add interface endpoints, but count the hourly charge per endpoint per AZ and confirm the volume justifies it. Reduce the number of NAT Gateways in non-production, cache images, batch logs, and use VPC endpoints for control-plane traffic such as SSM. Alarm on `BytesOutToDestination` so the next change is visible immediately.

</details>

<details>
<summary><strong>Q8. Why is configuring the Kubernetes provider in the same stack as the EKS cluster a trap?</strong></summary>

Provider configurations must be known before Terraform builds the graph. If the provider depends on the cluster's `endpoint`, `certificate_authority`, or authentication token, those values are unknown during the first plan, so Terraform cannot configure the provider and the plan fails. On destroy, the cluster may be removed before the provider can talk to it, causing cleanup failures. The safe design is separate stacks: one creates the cluster, and another configures the Kubernetes and Helm providers from data sources or remote state for a cluster that already exists. The same principle applies to any provider configured from a resource created in the same apply.

</details>

## 11. Official References and Further Reading

- [AWS Organizations](https://docs.aws.amazon.com/organizations/latest/userguide/orgs_introduction.html) - accounts, OUs, and service control policies
- [IAM policy evaluation logic](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_evaluation-logic.html) - deny, SCPs, boundaries, and cross-account rules
- [IAM Access Analyzer](https://docs.aws.amazon.com/IAM/latest/UserGuide/what-is-access-analyzer.html) - finding unintended external and unused access
- [Lambda with Terraform](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_function) - function arguments, packaging, and roles
- [Amazon ECS on Fargate](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/AWS_Fargate.html) - task definitions, services, and capacity providers
- [CloudFront OAC](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-restricting-access-to-s3.html) - private S3 origins and bucket policies
- [ACM DNS validation](https://docs.aws.amazon.com/acm/latest/userguide/dns-validation.html) - certificate validation records
- [CloudWatch alarms](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/AlarmThatSendsEmail.html) - evaluation, missing data, and actions
- [VPC endpoints and PrivateLink](https://docs.aws.amazon.com/vpc/latest/privatelink/what-is-privatelink.html) - gateway and interface endpoints
- [NAT Gateway pricing](https://aws.amazon.com/vpc/pricing/) - hourly and data-processing charges
- [Terraform AWS provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs) - resource and data source reference
- [Supported Versions](../resources/versions.md) - Terraform and provider versions used in this module

## Next Steps

You have completed the course. Keep the loop honest as the stack grows:

- Revisit the [Capstone](../capstone/README.md) and add a second account, OIDC-based CI, and an account-ID precondition
- Complete the [Module 7 Exercises](./exercises.md)
- Review the [Visual Workflow Guide](../resources/visual-workflow-guide.md#module-7-professional-aws) and redraw the loop for a multi-account deployment
- Continue into team-scale Terraform: HCP Terraform, Terraform Stacks, policy as code, Terragrunt, or OpenTofu
