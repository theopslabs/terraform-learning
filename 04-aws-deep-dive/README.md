# Module 4: AWS-Specific Deep Dive

**Duration:** ~8-10 hours | **Level:** Intermediate-Advanced | **Prerequisites:** Modules 1, 2 & 3 completed

## 1. Overview and Learning Objectives

This module applies everything from Modules 1–3 to real AWS infrastructure. You build the classic production shape on AWS: a multi-AZ VPC, EC2 compute behind an Application Load Balancer with Auto Scaling, S3 storage, and a private RDS database. The goal is not to memorise every argument, but to understand how these services fit together, what they cost, and which design choices make an environment safe to change with Terraform.

> **Cost warning:** Most lesson resources are Free Tier eligible where possible, but NAT Gateways, ALBs, and RDS instances bill hourly. Set an AWS Budget, use `us-east-1` (or adjust the region), and run `terraform destroy` after every session. Never hardcode credentials, and avoid `0.0.0.0/0` except on the public load balancer.

### Visual Workflow Connection

This module applies the workflow to a real AWS architecture. Each service adds nodes and dependencies to the graph: **VPC → subnets → security groups → EC2**, plus S3, RDS, load balancers, and Auto Scaling Groups.

**Diagram focus:** a large dependency graph. Terraform creates independent branches in parallel and destroys them in reverse order.

See the [Visual Workflow Guide](../resources/visual-workflow-guide.md#module-4-aws-deep-dive) for the diagram-first explanation and the Module 4 walkthrough.

### Learning Objectives

By the end of this module, you will be able to:

- Design and build a custom VPC with public and private subnets across multiple AZs
- Plan CIDR ranges with `cidrsubnet()` so subnets can grow without overlap
- Configure route tables, NAT Gateways, and Internet Gateways
- Implement Security Groups following least privilege principles
- Deploy EC2 instances with user data and launch templates
- Configure S3 buckets with proper security, versioning, and encryption
- Deploy RDS databases with proper networking and security
- Set up Application Load Balancers (ALB) with target groups
- Implement Auto Scaling Groups for high availability
- Build a complete multi-tier architecture
- Explain the cost and availability trade-offs behind NAT, Multi-AZ, and load balancer choices

## 2. Core Concepts and Architecture

**The VPC is the foundation of the graph.** Every other resource in this module references a VPC, subnet, or security group ID, so the network is created first and destroyed last. Subnets are carved from the VPC CIDR with `cidrsubnet()` and spread across at least two Availability Zones. See [Lesson 1: Networking with Terraform - VPC](./01-networking-vpc/README.md).

**Public vs private is a routing decision, not a subnet flag.** A subnet is public because its route table sends `0.0.0.0/0` to an Internet Gateway. Private subnets route outbound traffic through a NAT Gateway (or not at all), so instances can download packages without being reachable from the internet. See [Lesson 1](./01-networking-vpc/README.md#route-tables).

**Security groups reference each other.** Instead of opening ports to CIDR ranges, the app security group allows traffic only from the ALB security group, and the DB security group only from the app security group. Security groups are stateful; NACLs are stateless and optional. See [Lesson 1](./01-networking-vpc/README.md#security-groups).

**Launch templates describe instances; Auto Scaling Groups run them.** A launch template captures the AMI (looked up with a data source, never hardcoded), instance type, user data, and security groups. An ASG keeps the desired number of instances healthy across subnets. See [Lesson 2: Compute - EC2 and Launch Templates](./02-compute-ec2/README.md) and [Lesson 5](./05-load-balancing-autoscaling/README.md).

**The ALB is the only public entry point.** Listeners receive requests, rules forward them to target groups, and health checks decide which instances receive traffic. With `health_check_type = "ELB"`, the ASG replaces instances the load balancer marks unhealthy. See [Lesson 5: Load Balancing & Auto Scaling](./05-load-balancing-autoscaling/README.md).

**S3 is secure by configuration, not by default habit.** In AWS provider 6.x, versioning, encryption, public access blocks, policies, and lifecycle rules are separate resources attached to the bucket. Missing one of them is a silent gap. See [Lesson 3: Storage - S3](./03-storage-s3/README.md).

**RDS lives in private subnets via a DB subnet group.** RDS picks a subnet from a group that spans two or more AZs; Multi-AZ adds a synchronous standby in a second AZ. Backups, final snapshots, deletion protection, and credentials are all arguments you must choose deliberately. See [Lesson 4: Databases - RDS](./04-databases-rds/README.md).

**Cost is part of the design.** NAT Gateways, load balancers, and databases bill by the hour whether or not traffic flows. Making paid resources optional with `count` or a boolean variable keeps dev environments cheap, as the [m04-vpc lab](../labs/m04-vpc/README.md) does with `enable_nat_gateway`.

## 3. Architecture Diagrams

The three-tier VPC across two AZs. Look at which subnets have a route to the Internet Gateway and which only reach the internet through NAT.

```mermaid
flowchart TB
    Internet(("Internet"))
    IGW["Internet Gateway"]
    Internet --> IGW

    subgraph VPC["VPC 10.0.0.0/16"]
        subgraph AZA["Availability Zone A"]
            PubA["Public subnet 10.0.1.0/24<br/>ALB node + NAT Gateway"]
            AppA["Private app subnet 10.0.10.0/24<br/>ASG instance"]
            DbA["Private DB subnet 10.0.20.0/24<br/>RDS primary"]
        end
        subgraph AZB["Availability Zone B"]
            PubB["Public subnet 10.0.2.0/24<br/>ALB node (+ NAT if per-AZ)"]
            AppB["Private app subnet 10.0.11.0/24<br/>ASG instance"]
            DbB["Private DB subnet 10.0.21.0/24<br/>RDS standby (Multi-AZ)"]
        end
        PubRT["Public route table<br/>0.0.0.0/0 to IGW"]
        PrivRT["Private route table<br/>0.0.0.0/0 to NAT"]
    end

    IGW --> PubA
    IGW --> PubB
    PubRT -.-> PubA
    PubRT -.-> PubB
    PrivRT -.-> AppA
    PrivRT -.-> AppB
    PubA --> AppA
    PubB --> AppB
    AppA --> DbA
    AppB --> DbA
    DbA -. "sync replication" .-> DbB
```

How a single user request flows through the stack. Note that the ALB, not the instance, terminates the client connection.

```mermaid
sequenceDiagram
    participant U as User
    participant ALB as ALB (public subnets)
    participant TG as Target group
    participant EC2 as EC2 in ASG (private subnet)
    participant RDS as RDS primary (DB subnet)

    U->>ALB: HTTP request on port 80/443
    ALB->>TG: Listener rule matches, forward
    TG->>EC2: Route to a healthy target
    EC2->>RDS: SQL query on port 3306
    RDS-->>EC2: Result set
    EC2-->>ALB: HTTP response
    ALB-->>U: HTTP response
    Note over TG,EC2: Health checks run continuously.<br/>Unhealthy targets stop receiving traffic.
```

The security group reference chain. Each tier accepts traffic only from the tier in front of it.

```mermaid
flowchart LR
    Net["0.0.0.0/0"] -- "80/443" --> ALBSG["alb-sg"]
    ALBSG -- "80 from alb-sg" --> APPSG["app-sg"]
    APPSG -- "3306 from app-sg" --> DBSG["db-sg"]
```

## 4. Real-World Engineering Scenarios

### Designing a highly available web app for a launch

- **Situation:** A product launch is in three weeks. The team needs a web tier that survives an AZ failure and absorbs traffic spikes.
- **What goes wrong:** A single EC2 instance with an Elastic IP is built by hand in the console. It is in one AZ, has no health checks, and nobody can reproduce it in staging.
- **Terraform answer:** A VPC module with subnets in two or more AZs, an ALB in public subnets, and an ASG with a launch template in private subnets using `health_check_type = "ELB"` and target tracking on CPU. Staging and production use the same code with different variables. See [Lesson 5](./05-load-balancing-autoscaling/README.md) and the [capstone](../capstone/README.md).

### The NAT Gateway bill surprise

- **Situation:** A dev account's bill doubles. The largest line item is NAT Gateway hours and data processing.
- **What goes wrong:** Every environment created one NAT Gateway per AZ, and instances pull large artifacts from S3 through NAT, paying per-GB processing charges.
- **Terraform answer:** Make NAT optional and sized per environment (none or a single NAT in dev, one per AZ in production), and add an S3 gateway VPC endpoint (`aws_vpc_endpoint` with `vpc_endpoint_type = "Gateway"`) so S3 traffic bypasses NAT. See the [m04-vpc lab](../labs/m04-vpc/README.md) and [Lesson 1](./01-networking-vpc/README.md#nat-gateway).

### The public S3 bucket incident

- **Situation:** A security scan finds customer exports in a bucket that is readable from the internet.
- **What goes wrong:** Someone added a broad bucket policy to "fix" a CORS issue, and nothing in code enforced public access blocking or encryption.
- **Terraform answer:** Every bucket is created through a module that always adds `aws_s3_bucket_public_access_block` (all four flags `true`), server-side encryption, versioning, and a least-privilege bucket policy. Policy checks in CI reject any plan that disables them. See [Lesson 3](./03-storage-s3/README.md#bucket-policies).

### RDS Multi-AZ failover and snapshot on destroy

- **Situation:** A primary database host fails during peak traffic; a week later, an engineer runs `terraform destroy` in the wrong workspace.
- **What goes wrong:** The single-AZ database is down until AWS recovers the host. The destroy succeeds because `skip_final_snapshot = true` and `deletion_protection = false` were copied from a lab.
- **Terraform answer:** Production sets `multi_az = true` for automatic failover, `deletion_protection = true`, `skip_final_snapshot = false` with a `final_snapshot_identifier`, and a meaningful `backup_retention_period`. Lab settings stay in lab variables. See [Lesson 4](./04-databases-rds/README.md#backups-and-maintenance).

### Rolling out a new AMI

- **Situation:** A patched AMI is released and must reach every instance without downtime.
- **What goes wrong:** The launch template changes, but existing ASG instances keep running the old AMI until they happen to be replaced. Someone terminates them all at once and the site goes down.
- **Terraform answer:** Update the launch template (via the AMI data source or a variable) and add an `instance_refresh` block to the ASG with a `min_healthy_percentage`, so AWS replaces instances in batches while the ALB keeps serving traffic. See [Lesson 2](./02-compute-ec2/README.md#launch-templates) and [Lesson 5](./05-load-balancing-autoscaling/README.md#launch-templates-with-asg).

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|
| NAT strategy | Single NAT Gateway | One NAT Gateway per AZ | Dev, labs, or cost matters more than surviving an AZ outage | Production; private subnets must keep internet egress if one AZ fails |
| NAT alternative | NAT instance | VPC endpoints (S3/DynamoDB gateway, interface endpoints) | Very low traffic and you accept patching and HA work yourself | Most egress goes to AWS services; endpoints cut NAT data charges and keep traffic private |
| RDS availability | Single-AZ | Multi-AZ | Learning, dev, or data you can restore from snapshot | Production; you need automatic failover (roughly double the cost) |
| App tier placement | Public subnets with public IPs | Private subnets behind the ALB | Throwaway demos with no NAT budget | Any real workload; instances should not be directly reachable |
| Network filtering | Security groups only | Security groups plus NACLs | Default choice; stateful rules and SG references cover most needs | Compliance requires subnet-level deny rules or a second layer |
| Relational engine | RDS (MySQL/PostgreSQL) | Aurora | Predictable workloads, lowest cost, simplest operations | Need faster failover, up to 15 read replicas, or storage that grows automatically |
| AMI rollout | ASG instance refresh | Blue/green (new ASG or target group) | Routine patches; rolling replacement is acceptable | Risky changes; you need instant rollback by switching traffic |

## 6. Technology Comparisons

### Elastic Load Balancing

| Dimension | Application LB | Network LB | Gateway LB |
|-----------|----------------|------------|------------|
| OSI layer | 7 (HTTP/HTTPS) | 4 (TCP/UDP/TLS) | 3 (IP, GENEVE) |
| Routing | Host, path, header rules | Port-based, static IPs per AZ | Sends traffic to appliance fleets |
| Typical use | Web apps and APIs | Very high throughput, non-HTTP, static IPs | Firewalls and inspection appliances |
| Security groups | Yes | Yes (optional) | No |
| Terraform | `aws_lb` with `load_balancer_type = "application"` | `load_balancer_type = "network"` | `load_balancer_type = "gateway"` |

### Data stores

| Dimension | RDS | Aurora | DynamoDB |
|-----------|-----|--------|----------|
| Model | Relational | Relational (MySQL/PostgreSQL compatible) | Key-value / document |
| Scaling | Vertical, read replicas | Read replicas, Serverless v2 | Horizontal, on-demand capacity |
| Network | In your VPC via subnet group | In your VPC via subnet group | Regional endpoint; VPC endpoint optional |
| Terraform | `aws_db_instance` | `aws_rds_cluster` + `aws_rds_cluster_instance` | `aws_dynamodb_table` |
| Choose when | Standard relational app, lowest ops | Relational at higher scale or availability | Simple access patterns at any scale |

### S3 storage classes

| Class | Use for | Notes |
|-------|---------|-------|
| `STANDARD` | Frequently accessed data | Default |
| `INTELLIGENT_TIERING` | Unknown or changing access patterns | Small monitoring fee per object |
| `STANDARD_IA` | Infrequent access, fast retrieval | Retrieval fee, 30-day minimum |
| `GLACIER_IR` / `GLACIER` / `DEEP_ARCHIVE` | Archives and backups | Cheaper storage, slower and costlier retrieval |

In Terraform, transitions between classes are set with `aws_s3_bucket_lifecycle_configuration`, as shown in [Lesson 3](./03-storage-s3/README.md#lifecycle-rules).

### EC2 purchase options

| Option | Discount | Interruption | Terraform angle |
|--------|----------|--------------|-----------------|
| On-Demand | None | No | Default for `aws_instance` and launch templates |
| Spot | Up to ~90% | Yes, 2-minute notice | `mixed_instances_policy` on the ASG, or `instance_market_options` in the launch template |
| Savings Plans / Reserved Instances | Up to ~72% | No | Billing commitment, not a resource; your Terraform code does not change |

## 7. Best Practices and Anti-patterns

### Best Practices

- Spread subnets across at least two AZs and compute CIDRs with `cidrsubnet()`, because hand-typed ranges overlap and are hard to extend.
- Keep app and database tiers in private subnets, because the ALB should be the only public entry point.
- Chain security groups by reference (`alb-sg` → `app-sg` → `db-sg`), because CIDR-based rules drift as subnets change.
- Look up AMIs with a data source and roll them out with a launch template plus instance refresh, because hardcoded AMI IDs go stale and differ per region.
- Require IMDSv2 and use SSM Session Manager instead of SSH keys where possible, because both reduce credential exposure.
- Always attach public access block, encryption, and versioning to S3 buckets, because a bucket resource alone is not secure.
- Use `manage_master_user_password` or Secrets Manager for RDS credentials, because generated passwords still land in state.
- Enable `deletion_protection` and final snapshots for production databases and load balancers, because `terraform destroy` does exactly what it says.
- Make paid resources optional with variables and tag everything with `Project` and `Environment`, because untagged NAT Gateways are hard to trace on a bill.

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|
| Hardcoded AMI ID | Breaks in other regions; misses patches | `data "aws_ami"` with filters |
| Database in a public subnet or `publicly_accessible = true` | Exposes the database to the internet | Private DB subnets and a DB subnet group |
| Security group ingress from `0.0.0.0/0` on app or DB ports | Anyone can reach the instance directly | Reference the upstream security group |
| Copying lab settings (`skip_final_snapshot = true`) to production | One destroy loses all data | Environment-specific variables with safe production defaults |
| One NAT Gateway per AZ in every dev environment | Hourly charges multiply with little benefit | Single or no NAT in dev; VPC endpoints for S3 |
| Inline `ingress` blocks mixed with separate rule resources | Terraform fights itself and rules flap | Pick one style; prefer `aws_vpc_security_group_ingress_rule` |
| Terminating all ASG instances to pick up a new AMI | Downtime | Instance refresh with `min_healthy_percentage` |

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|
| 1 | [Networking with Terraform - VPC](./01-networking-vpc/README.md) | VPC, CIDR blocks, subnets, IGW, NAT Gateway, route tables, Security Groups | 120 min |
| 2 | [Compute - EC2 and Launch Templates](./02-compute-ec2/README.md) | EC2 instances, AMIs, user data, key pairs, Launch Templates, placement | 90 min |
| 3 | [Storage - S3](./03-storage-s3/README.md) | S3 buckets, bucket policies, versioning, encryption, lifecycle rules, static website hosting | 60 min |
| 4 | [Databases - RDS](./04-databases-rds/README.md) | RDS basics, subnet groups, parameter groups, security, MySQL/Postgres, backups | 90 min |
| 5 | [Load Balancing & Auto Scaling](./05-load-balancing-autoscaling/README.md) | ALB, target groups, listeners, health checks, ASG, scaling policies | 120 min |

### Labs

| Lab | What you build | AWS cost |
|-----|----------------|----------|
| [m04-vpc](../labs/m04-vpc/README.md) | VPC, public/private subnets, IGW, optional NAT | $0 without NAT |
| [m04-alb-asg](../labs/m04-alb-asg/README.md) | ALB, launch template, Auto Scaling Group | ≈ $0.05/hour |
| [m04-rds](../labs/m04-rds/README.md) | RDS MySQL with generated credentials | ≈ $0.03/hour |

The [capstone](../capstone/README.md) combines these building blocks into a full three-tier stack (~$3–5/day). Finish the free labs first, set a budget alarm, and destroy everything at the end of each session. See [Labs: Costs and cleanup](../labs/README.md#costs-and-cleanup).

### Quick Example

The security group chain from section 3, using separate rule resources so each tier only accepts traffic from the one in front of it:

```hcl
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  description                  = "HTTP from the ALB only"
}

resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  description                  = "MySQL from the app tier only"
}
```

## 9. Practical Exercises

[View Module 4 Exercises](./exercises.md) - Practice what you've learned

Scenario challenges that go beyond the lessons:

1. **NAT per environment:** Extend your VPC so a `nat_mode` variable accepts `"none"`, `"single"`, or `"per_az"`, and add an S3 gateway endpoint. Compare the plans for each mode.
2. **Zero-downtime AMI rollout:** Add an `instance_refresh` block to the ASG from Lesson 5, change the AMI filter, and watch instances replace in batches while you `curl` the ALB in a loop.
3. **Production-safe RDS:** Parameterise `multi_az`, `deletion_protection`, and `skip_final_snapshot` so dev and prod differ only in a `.tfvars` file. Prove that `terraform destroy` fails against the prod settings.
4. **Secure-by-default bucket module:** Wrap Lesson 3's resources in a module that cannot create an unencrypted or public bucket, and add a `terraform test` that asserts it.

## 10. System Design Interview Questions

<details>
<summary><strong>Q1. What makes a subnet "public" in AWS, and how do you express that in Terraform?</strong></summary>

A subnet is public when its route table has a `0.0.0.0/0` route to an Internet Gateway; instances also need public IPs (`map_public_ip_on_launch` or an Elastic IP). In Terraform that is `aws_internet_gateway`, an `aws_route_table` with the default route, and an `aws_route_table_association`. Private subnets route `0.0.0.0/0` to a NAT Gateway or have no default route. A strong answer notes that "public" is a routing property, not a checkbox.

</details>

<details>
<summary><strong>Q2. How would you size CIDR blocks for a VPC that must grow?</strong></summary>

Start with a large VPC (for example `/16`) that does not overlap with other VPCs or on-premises networks you may peer with. Derive subnets with `cidrsubnet(var.vpc_cidr, 8, index)` and reserve offset ranges per tier (for example 1–9 public, 10–19 app, 20–29 DB) so adding an AZ does not renumber existing subnets. Leave unused space for future tiers, and remember AWS reserves five addresses per subnet. Changing a subnet CIDR forces replacement, so get the plan right early.

</details>

<details>
<summary><strong>Q3. Security groups vs NACLs: which do you use and why?</strong></summary>

Security groups are stateful, attach to network interfaces, support only allow rules, and can reference other security groups, which makes tier-to-tier rules simple and stable. NACLs are stateless, apply to whole subnets, and support deny rules, but you must allow return traffic on ephemeral ports. Default to security groups; add NACLs only for subnet-wide deny rules or compliance requirements.

</details>

<details>
<summary><strong>Q4. How would you secure S3 buckets by default across an organisation?</strong></summary>

Enable S3 Block Public Access at the account level, and in Terraform create buckets only through a module that always adds a public access block, server-side encryption (SSE-S3 or SSE-KMS with a bucket key), versioning, `BucketOwnerEnforced` object ownership, and a policy that denies non-TLS requests. Enforce it with policy checks in CI and detect drift with AWS Config. Mention that ACLs are legacy and bucket policies plus IAM should control access.

</details>

<details>
<summary><strong>Q5. How do you reduce NAT Gateway costs without losing functionality?</strong></summary>

First measure: NAT charges are per hour per gateway plus per GB processed. Add gateway VPC endpoints for S3 and DynamoDB (free) and interface endpoints for heavily used services like ECR or STS where the per-GB savings beat the endpoint hourly cost. Use a single NAT in non-production, keep one per AZ in production for resilience (to avoid cross-AZ charges and AZ-failure blast radius), and make NAT optional via variables so ephemeral environments can skip it.

</details>

<details>
<summary><strong>Q6. How would you roll out a new AMI to an Auto Scaling Group safely?</strong></summary>

Update the launch template (new version via the AMI data source or a pinned variable) and let the ASG reference it. Use an `instance_refresh` block with a `min_healthy_percentage` and warm-up so AWS replaces instances in batches, relying on ELB health checks to stop if new instances fail. For high-risk changes, use blue/green: create a second ASG or target group and shift ALB traffic with weighted forwarding, keeping the old fleet for instant rollback. Bake and test AMIs in a pipeline before Terraform ever sees them.

</details>

<details>
<summary><strong>Q7. How do you make an RDS change without downtime?</strong></summary>

Check the plan first: some arguments modify in place, others force replacement (for example changing the engine or certain identifiers), which would delete the database. Use Multi-AZ so instance class changes and patching fail over to the standby with only a brief interruption. Set `apply_immediately = false` to defer changes to the maintenance window, and use `lifecycle { prevent_destroy = true }` plus `deletion_protection = true` as guard rails. For major version upgrades, consider blue/green deployments or a snapshot restore into a new instance and a cutover.

</details>

<details>
<summary><strong>Q8. Design a highly available three-tier web application on AWS with Terraform.</strong></summary>

Network: a VPC with public, private app, and private DB subnets in at least two AZs, an Internet Gateway, NAT per AZ, and an S3 gateway endpoint. Compute: an internet-facing ALB with HTTPS (ACM certificate) in public subnets, an ASG with a launch template in private subnets, ELB health checks, target tracking scaling, and IMDSv2. Data: RDS or Aurora Multi-AZ in DB subnets with encryption, managed credentials, backups, and deletion protection. Security: SG reference chain `alb-sg` → `app-sg` → `db-sg`. Terraform: split into network, compute, and data modules with remote state, separate environments, and outputs wired between modules. Strong candidates discuss failure modes (AZ loss, bad deploy), cost (NAT, Multi-AZ), and how changes are rolled out.

</details>

<details>
<summary><strong>Q9. When would you choose Aurora over RDS, and what changes in Terraform?</strong></summary>

Aurora suits workloads that need faster failover, many read replicas, shared storage that grows automatically, or Serverless v2 scaling. RDS is simpler and usually cheaper for steady, modest workloads. In Terraform, Aurora is a cluster (`aws_rds_cluster`) plus one or more `aws_rds_cluster_instance` resources, rather than a single `aws_db_instance`, so migration is a data move, not an in-place change.

</details>

## 11. Official References and Further Reading

- [Terraform AWS Provider documentation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs) - every resource and argument used in this module
- [terraform-aws-modules/vpc](https://registry.terraform.io/modules/terraform-aws-modules/vpc/aws/latest) - widely used community VPC module, useful for comparing with your own
- [Amazon VPC User Guide](https://docs.aws.amazon.com/vpc/latest/userguide/what-is-amazon-vpc.html) - subnets, route tables, NAT Gateways, endpoints
- [Amazon EC2 Auto Scaling User Guide](https://docs.aws.amazon.com/autoscaling/ec2/userguide/what-is-amazon-ec2-auto-scaling.html) - launch templates, scaling policies, instance refresh
- [Elastic Load Balancing documentation](https://docs.aws.amazon.com/elasticloadbalancing/) - ALB, NLB, and Gateway Load Balancer
- [Amazon RDS User Guide](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Welcome.html) - Multi-AZ, backups, snapshots, maintenance
- [Amazon S3 User Guide](https://docs.aws.amazon.com/AmazonS3/latest/userguide/Welcome.html) - Block Public Access, encryption, storage classes, lifecycle
- [AWS Well-Architected Framework](https://docs.aws.amazon.com/wellarchitected/latest/framework/welcome.html) - reliability, security, and cost pillars behind the trade-offs above
- [Supported Versions](../resources/versions.md) - Terraform and AWS provider versions this course is tested against

## Next Steps

Once you've completed all lessons and exercises in this module, move on to [Module 5: Advanced & Professional](../05-advanced/README.md).
