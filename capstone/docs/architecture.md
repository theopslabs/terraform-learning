# Capstone Architecture

Design notes for the three-tier stack in [`capstone/`](../README.md). This page explains what the modules build, why each trade-off was made, and what the stack deliberately leaves out. Read it before you change the modules; read the [runbook](runbook.md) before you operate them.

## Overview

The stack is one Terraform root module (`environments/dev`) that composes three local modules:

| Layer | Module | Resources |
|-------|--------|-----------|
| Network | [`modules/network`](../modules/network/README.md) | VPC, two public and two private subnets, internet gateway, single NAT Gateway and EIP, public and private route tables, three security groups |
| Compute | [`modules/compute`](../modules/compute/README.md) | Launch template (Amazon Linux 2023, IMDSv2 required), Application Load Balancer, HTTP listener, target group, Auto Scaling Group, target-tracking CPU policy |
| Data | [`modules/data`](../modules/data/README.md) | DB subnet group, private MySQL RDS instance with encrypted gp3 storage and an RDS-managed master password |

State lives in the S3 bucket created by [`bootstrap/`](../bootstrap), with native locking (`use_lockfile`) rather than a DynamoDB table.

Traffic is public only at the load balancer. Instances sit in private subnets and reach the internet outbound through the NAT Gateway; the database accepts connections only from the application security group.

### Address plan

The network module derives every subnet from `vpc_cidr` with `cidrsubnet(var.vpc_cidr, 8, …)`, so the defaults below follow from `10.0.0.0/16` and `az_count = 2`:

| Subnet | Index expression | Default CIDR |
|--------|------------------|--------------|
| Public A | `cidrsubnet(cidr, 8, 0)` | `10.0.0.0/24` |
| Public B | `cidrsubnet(cidr, 8, 1)` | `10.0.1.0/24` |
| Private A | `cidrsubnet(cidr, 8, 10)` | `10.0.10.0/24` |
| Private B | `cidrsubnet(cidr, 8, 11)` | `10.0.11.0/24` |

There is one private tier, not separate app and database tiers. The Auto Scaling Group and the DB subnet group both use `private_subnet_ids`. Isolation between the tiers comes from security groups, not from subnets or NACLs.

## Network diagram

```mermaid
flowchart TB
    NET(["Internet"])
    IGW["Internet Gateway"]

    subgraph VPC["VPC 10.0.0.0/16"]
        direction TB
        RTPUB["Public route table<br>0.0.0.0/0 via IGW"]
        RTPRI["Private route table<br>0.0.0.0/0 via NAT"]

        subgraph AZA["Availability Zone A"]
            direction TB
            subgraph PUBA["Public subnet 10.0.0.0/24"]
                ALBA["ALB node"]
                NAT["NAT Gateway + Elastic IP"]
            end
            subgraph PRIA["Private subnet 10.0.10.0/24"]
                APPA["ASG instance"]
                RDS["RDS MySQL primary"]
            end
        end

        subgraph AZB["Availability Zone B"]
            direction TB
            subgraph PUBB["Public subnet 10.0.1.0/24"]
                ALBB["ALB node"]
            end
            subgraph PRIB["Private subnet 10.0.11.0/24"]
                APPB["ASG instance"]
            end
        end
    end

    NET <--> IGW
    IGW --- RTPUB
    RTPUB --- PUBA
    RTPUB --- PUBB
    RTPRI --- PRIA
    RTPRI --- PRIB
    NAT --> IGW
    ALBA --> APPA
    ALBB --> APPB
    APPA --> RDS
    APPB --> RDS
    APPA -.->|"egress"| NAT
    APPB -.->|"egress"| NAT
```

The DB subnet group spans both private subnets, which RDS requires, but with `multi_az = false` only one instance exists at a time. Both private subnets share a single route table, so all outbound traffic from both AZs crosses the one NAT Gateway in AZ A.

## Request path and security groups

```mermaid
flowchart LR
    USER(["Client"])
    ALBSG["alb-sg<br>ingress tcp/80 from 0.0.0.0/0<br>egress all"]
    APPSG["app-sg<br>ingress tcp/80 from alb-sg<br>egress all"]
    DBSG["db-sg<br>ingress tcp/3306 from app-sg<br>no egress rules"]
    TG["Target group<br>HTTP 80, health check GET /"]

    USER -->|"HTTP 80"| ALBSG
    ALBSG --> TG
    TG -->|"HTTP 80"| APPSG
    APPSG -->|"MySQL 3306"| DBSG
```

Each rule references the security group one tier up rather than a CIDR, so nothing has to be rewritten when subnets change. Note that `db-sg` declares no `egress` block: with `aws_security_group` that removes the default allow-all egress rule, leaving the database with inbound MySQL from the app tier and no outbound rules at all. That is fine for a database that only answers queries.

The ALB health check is `GET /` with a 200 matcher, a 15-second interval and a healthy threshold of 2, and the ASG uses `health_check_type = "ELB"` with a 300-second grace period. An instance that fails to serve `/` is therefore replaced by the ASG, not just removed from the target group.

## Design decisions

| Decision | Alternative | Why this stack chose it |
|----------|-------------|-------------------------|
| Single NAT Gateway in AZ A (`enable_nat_gateway = true`, one gateway) | One NAT Gateway per AZ | A NAT Gateway is one of the two or three largest line items here. One gateway halves that cost and is enough for a learning stack; the trade-off is a single-AZ failure domain for all outbound traffic and cross-AZ data charges from AZ B. Production: one per AZ (README extension idea). |
| ASG and RDS in private subnets, ALB alone in public subnets | Instances in public subnets with public IPs | Only the load balancer is reachable from the internet, so a mistake in the app security group cannot expose an instance directly. Cost: instances need the NAT Gateway to install packages at boot, and you cannot SSH to them from your laptop. |
| One private tier shared by app and database | Separate private app subnets and private DB subnets | Separate subnets add routing and NACL surface without changing the actual access control, which is already enforced by `app-sg` and `db-sg`. Keeping one tier keeps the address plan readable. If you later need NACLs or per-tier routing, split here first. |
| `multi_az = false` by default | Multi-AZ standby | A standby roughly doubles the RDS bill for a stack that is destroyed at the end of each session. The trade-off is real: a single-AZ RDS has no automatic failover and patching causes downtime. Production: `multi_az = true`. |
| RDS-managed password (`manage_master_user_password = true`) | A `password_wo` write-only argument, or a `random_password` resource | RDS generates the password, stores it in Secrets Manager and can rotate it; Terraform never receives the value, so it is absent from state and from plan output. A write-only argument also keeps the value out of state, but you still have to source and rotate the secret yourself. The cost is one more Secrets Manager secret and an extra lookup step to connect. |
| Three modules (network, compute, data) in one state | Three separate root modules and state files | The split exists so each module has one clear interface and can be reviewed and tested alone. They stay in one state because the dependencies run strictly one way (network IDs into compute and data) and a single `terraform apply`/`terraform destroy` is what a learner should be able to run and reverse. Splitting state would mean `terraform_remote_state` lookups, ordering rules and three teardowns — real for a platform team, noise here. |
| Security group referencing instead of CIDR rules | `cidr_blocks = ["10.0.10.0/24"]` on the DB rule | Referencing `app-sg` expresses the intent ("the app tier"), survives re-addressing, and cannot accidentally widen when a subnet grows. |
| `skip_final_snapshot = true`, `deletion_protection = false`, `backup_retention_period = 7` | Snapshot on destroy and protected deletion | Defaults are tuned so `terraform destroy` actually completes and stops billing. They are the wrong defaults for anything you care about: set `skip_final_snapshot = false` and `deletion_protection = true` for real data. Backups are retained for 7 days while the instance exists; they are deleted with the instance when no final snapshot is taken. |
| `t3.micro` instances, `db.t3.micro`, 20 GiB gp3, `desired_capacity = 2` | Larger instances, or a single instance | The smallest sizes that still demonstrate two AZs behind a load balancer. Two instances exist so you can watch one be replaced after a failed health check. Burstable instances will throttle under sustained load — do not benchmark on this stack. |
| S3 native locking (`use_lockfile = true`) | DynamoDB lock table | One fewer resource to create, pay for and destroy. Requires Terraform 1.10+, which the [course version policy](../../resources/versions.md) already mandates. |
| `force_destroy = true` on the state bucket | Explicit, reviewed cleanup | Deliberate convenience for a course: the bootstrap stack can be destroyed without emptying object versions by hand. Never carry this into a bucket holding real state. |

## What this stack deliberately does not do

- **No HTTPS.** The listener is HTTP on port 80, with no ACM certificate and no redirect. Anything real needs TLS at the ALB.
- **No DNS.** There is no Route 53 zone or record; you reach the stack by the ALB's generated DNS name.
- **No CDN or WAF.** No CloudFront distribution and no AWS WAF web ACL in front of the ALB.
- **No application that uses the database.** The launch template serves a static Apache page. RDS is provisioned and reachable from the app tier, but nothing connects to it; the runbook's connectivity check is how you prove the path works.
- **No IAM instance profile.** The launch template attaches no instance profile, so instances are not SSM managed nodes and cannot read Secrets Manager. See the runbook's database connectivity section for what that means in practice.
- **No request-based or queue-based scaling.** There *is* a target-tracking policy on average CPU at 50 percent, but nothing scales on request count, queue depth or a schedule.
- **No observability.** No CloudWatch alarms, no ALB access logs, no VPC flow logs, no Performance Insights or enhanced monitoring (both explicitly disabled in the data module).
- **One environment.** A single `environments/dev` root; there is no staging or production root, no workspace split and no Terragrunt or Stacks layer.

Each of these maps to an item in the [capstone extension ideas](../README.md#extension-ideas). Picking two or three of them is the intended way to take this stack further.

## Cost model

The capstone README budgets roughly $3–5 per day while the stack is running. Figures below are relative magnitudes, not quotes; prices vary by region and change over time, so check the linked pricing pages for your region before you leave anything running.

| Component | Bills when idle | Relative share of the daily cost | Notes |
|-----------|-----------------|----------------------------------|-------|
| [NAT Gateway](https://aws.amazon.com/vpc/pricing/) | Yes, hourly from creation | Largest or joint-largest | Hourly charge plus a per-GB data processing charge on everything the instances pull. The single biggest reason not to leave the stack up overnight. |
| [RDS `db.t3.micro`](https://aws.amazon.com/rds/mysql/pricing/) | Yes, hourly while the instance exists | Large | Instance hours plus 20 GiB of gp3 storage plus backup storage. Doubles if you set `multi_az = true`. |
| [Application Load Balancer](https://aws.amazon.com/elasticloadbalancing/pricing/) | Yes, hourly from creation | Moderate | Hourly charge plus LCU-hours; on an idle learning stack the LCU component is negligible next to the hourly charge. |
| [EC2 instances](https://aws.amazon.com/ec2/pricing/on-demand/) | Yes, per instance-hour | Moderate | Two `t3.micro` instances by default; halve it with `desired_capacity = 1`, though you then lose the two-AZ demonstration. |
| [Elastic IP](https://aws.amazon.com/vpc/pricing/) | Yes | Small | All public IPv4 addresses are charged hourly, attached or not. |
| [Secrets Manager secret](https://aws.amazon.com/secrets-manager/pricing/) | Yes | Small | One RDS-managed secret, charged per secret-month plus API calls. |
| [EBS volumes](https://aws.amazon.com/ebs/pricing/) | Yes | Small | Root volumes of the running instances. |
| [S3 state bucket](https://aws.amazon.com/s3/pricing/) | Effectively free | Negligible | Kilobytes of state objects and a handful of requests per apply. |
| VPC, subnets, route tables, IGW, security groups | No | None | Not charged. The internet gateway itself is free; the data crossing it is not. |
| [Data transfer](https://aws.amazon.com/ec2/pricing/on-demand/#Data_Transfer) | No | Varies | Cross-AZ traffic to the single NAT Gateway and egress to the internet. Small for a demo, non-zero. |

Practical consequences:

- Three resources carry nearly all of the cost: NAT Gateway, RDS and ALB. Destroying those three stops almost all billing even if you leave the VPC in place.
- `enable_nat_gateway = false` removes the NAT Gateway, but instances then cannot install Apache at boot and will never pass health checks. It is a teardown lever, not a running configuration.
- Set the $10 budget alarm from the [capstone README](../README.md#cost-warning) before your first apply, not after.

## How it maps to the course

| Layer or concern | Lesson that taught it |
|------------------|-----------------------|
| VPC, subnets, route tables, NAT, security groups | [04 / 01 Networking and VPC](../../04-aws-deep-dive/01-networking-vpc/README.md) |
| Launch template, AMI data source, IMDSv2 | [04 / 02 Compute and EC2](../../04-aws-deep-dive/02-compute-ec2/README.md) |
| ALB, target groups, Auto Scaling Group, health checks | [04 / 05 Load balancing and autoscaling](../../04-aws-deep-dive/05-load-balancing-autoscaling/README.md) |
| RDS, subnet groups, encryption, snapshots | [04 / 04 Databases and RDS](../../04-aws-deep-dive/04-databases-rds/README.md) |
| Module interfaces, inputs and outputs | [03 / 01 Modules](../../03-intermediate/01-modules/README.md) and [06 / 06 Module design](../../06-advanced-language-ops/06-module-design/README.md) |
| S3 backend, partial configuration, native locking | [03 / 05 Remote state and backends](../../03-intermediate/05-remote-state-and-backends/README.md) |
| RDS-managed credentials, keeping secrets out of state | [05 / 04 Secrets management](../../05-advanced/04-secrets-management/README.md) |
| Variable validation on `project_name`, `vpc_cidr`, `az_count` | [06 / 01 Custom conditions](../../06-advanced-language-ops/01-custom-conditions/README.md) |
| `terraform test` for the network module | [05 / 02 Testing and validation](../../05-advanced/02-testing-validation/README.md) |
| OIDC plan/apply pipeline | [05 / 03 CI/CD with Terraform](../../05-advanced/03-cicd-with-terraform/README.md) |

## Related

- [Capstone README](../README.md)
- [Runbook](runbook.md)
- [Network module](../modules/network/README.md), [compute module](../modules/compute/README.md), [data module](../modules/data/README.md)
- [Course version policy](../../resources/versions.md)
