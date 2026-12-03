# Lesson 4: Containers on AWS

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [Choosing a Compute Platform](#choosing-a-compute-platform)
- [ECS Building Blocks](#ecs-building-blocks)
- [The Cluster](#the-cluster)
- [Task Definitions](#task-definitions)
- [Execution Role vs Task Role](#execution-role-vs-task-role)
- [Services and Networking](#services-and-networking)
- [Fargate, EC2, and Capacity Providers](#fargate-ec2-and-capacity-providers)
- [ECR and the Image Chicken-and-Egg](#ecr-and-the-image-chicken-and-egg)
- [Connecting a Service to an ALB](#connecting-a-service-to-an-alb)
- [Service Autoscaling](#service-autoscaling)
- [Logging with the awslogs Driver](#logging-with-the-awslogs-driver)
- [EKS: An Overview](#eks-an-overview)
- [Hands-On: Containerise a Service](#hands-on-containerise-a-service)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Choosing a Compute Platform

You now know three ways to run code on AWS. Here is how they actually compare.

| Dimension | Lambda | ECS on Fargate | ECS on EC2 | EKS | Plain EC2 |
|-----------|--------|----------------|------------|-----|-----------|
| Operational burden | Lowest. No hosts, no orchestrator | Low. No hosts; AWS runs the control plane free | Medium. You patch and scale the instances | **Highest.** Cluster upgrades, add-ons, controllers, CNI | Medium-high. You own everything above the hypervisor |
| Fixed monthly cost | $0 | $0 (pay per task-second) | Cost of the instances | **~$73/mo per cluster** control plane, plus nodes | Cost of the instances |
| Scaling | Automatic, per request, to zero | Target tracking on tasks; can scale to zero | Two layers: tasks and instances | Two layers: pods and nodes (Karpenter or Cluster Autoscaler) | ASG only |
| Cold start / start-up | 50 ms - 2 s | 30-60 s to a healthy task | 10-30 s if a host is warm | 10-30 s if a node is warm | Minutes |
| Max execution time | 15 minutes | Unlimited | Unlimited | Unlimited | Unlimited |
| Max memory | 10 GB | 120 GB | Instance size | Instance size | Instance size |
| Portability of the config | AWS-specific | AWS-specific | AWS-specific | **Portable** (Kubernetes manifests) | AWS-specific |
| Good fit for | Events, cron, spiky APIs | Long-running web services and workers | The same, when you want Spot/GPU/host control | Multi-tenant platforms, teams already fluent in k8s | Legacy, special hardware, stateful appliances |
| Bad fit for | >15 min jobs, sustained high RPS | Workloads needing kernel access or GPUs on Fargate | Teams that do not want to patch hosts | Small teams, one or two services | Anything you would rather not patch |

The honest decision procedure for most teams:

1. **Can it be a Lambda function?** If it is event-driven and finishes inside 15 minutes, do that.
2. **Otherwise, ECS on Fargate.** It gives you containers with roughly Lambda's operational surface, and no control-plane bill.
3. **Add EC2 capacity to ECS** when you need Spot savings beyond FARGATE_SPOT, GPUs, privileged containers, or very large instances.
4. **Choose EKS only when the answer is a person, not a workload**: you already run Kubernetes, you need its ecosystem (operators, service meshes, Helm charts), or you are building a platform other teams deploy onto. "We might need it later" is not a reason to take on a cluster upgrade cycle.

## ECS Building Blocks

ECS has four objects worth knowing, and they nest cleanly:

| Object | Terraform resource | Analogy |
|--------|--------------------|---------|
| Cluster | `aws_ecs_cluster` | A namespace and a capacity boundary. Free, and mostly just a name |
| Task definition | `aws_ecs_task_definition` | The immutable blueprint: image, CPU, memory, ports, env, roles. Like a `docker run` command, versioned |
| Task | (not a resource) | One running instantiation of a task definition |
| Service | `aws_ecs_service` | A controller that keeps N tasks running, replaces unhealthy ones, and registers them with a load balancer |

A scheduled or one-off job uses a task definition plus an EventBridge rule or `RunTask`; a long-running web app uses a service.

## The Cluster

```hcl
resource "aws_ecs_cluster" "main" {
  name = "platform"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = {
    Environment = var.environment
  }
}
```

That is nearly the whole resource. `containerInsights` turns on per-task CPU, memory, and network metrics in CloudWatch; it is not free, but it is the difference between "the service is slow" and "the service is memory-throttled". Capacity is attached separately:

```hcl
resource "aws_ecs_cluster_capacity_providers" "main" {
  cluster_name       = aws_ecs_cluster.main.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
    base              = 1
  }
}
```

## Task Definitions

The task definition is where most of the configuration lives, and the part people find ugly: `container_definitions` is a **JSON string**, because it is passed straight through to the ECS API. Always build it with `jsonencode`, never with a heredoc.

```hcl
resource "aws_ecs_task_definition" "api" {
  family                   = "items-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"

  cpu    = "512"  # 0.5 vCPU - note: strings
  memory = "1024" # 1 GB

  execution_role_arn = aws_iam_role.task_execution.arn
  task_role_arn      = aws_iam_role.task.arn

  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }

  container_definitions = jsonencode([
    {
      name      = "api"
      image     = "${aws_ecr_repository.api.repository_url}:${var.image_tag}"
      essential = true

      portMappings = [
        {
          containerPort = 8080
          protocol      = "tcp"
        }
      ]

      environment = [
        { name = "TABLE_NAME", value = aws_dynamodb_table.items.name },
        { name = "LOG_LEVEL", value = "INFO" },
      ]

      secrets = [
        { name = "DB_PASSWORD", valueFrom = aws_secretsmanager_secret.db.arn },
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.api.name
          "awslogs-region"        = var.region
          "awslogs-stream-prefix" = "api"
        }
      }

      healthCheck = {
        command     = ["CMD-SHELL", "curl -f http://localhost:8080/healthz || exit 1"]
        interval    = 30
        timeout     = 5
        retries     = 3
        startPeriod = 10
      }
    }
  ])
}
```

Things to internalise:

- **`jsonencode` keys are camelCase.** The ECS API is not Terraform; `containerPort`, `logConfiguration`, `valueFrom`. A snake_case key is silently ignored, which is how you end up with a container that has no logs.
- **`cpu` and `memory` are strings at the task level** and must be a valid Fargate combination (256 CPU pairs with 512/1024/2048 MB, 512 with 1024-4096, and so on). An invalid pair fails at apply, not at plan.
- **`network_mode = "awsvpc"`** is mandatory for Fargate and strongly recommended on EC2. Each task gets its own ENI and its own security group, so `localhost` inside the task means the task, and container ports do not collide across tasks.
- **`secrets` is not `environment`.** Values under `secrets` are resolved by the ECS agent from Secrets Manager or SSM at task start and never appear in the task definition, the console, or Terraform state. This is strictly better than Lambda's environment variables, so use it.
- **Task definitions are immutable and versioned.** Every change creates a new revision. `aws_ecs_task_definition` reflects that: a change to `container_definitions` produces a new `revision`, and the old one stays around. That is a feature - rollback is pointing the service at revision N-1.

## Execution Role vs Task Role

This is the distinction learners get wrong more than any other in ECS, and the symptom is always confusing: the task fails to *start* and the logs you would use to debug it do not exist.

| | `execution_role_arn` | `task_role_arn` |
|---|---|---|
| Who assumes it | The **ECS agent / Fargate infrastructure**, before your container starts | **Your application code**, inside the container |
| When it is used | At task launch | At runtime, for every AWS SDK call |
| What it needs | Pull the image from ECR, create log streams, read `secrets` from Secrets Manager/SSM | Whatever your app does: read a DynamoDB table, write to S3, publish to SNS |
| Typical policy | The managed `AmazonECSTaskExecutionRolePolicy` | A narrow customer-managed policy you write |
| Symptom when missing or wrong | Task never reaches RUNNING: `CannotPullContainerError`, or `ResourceInitializationError` fetching a secret | App runs, then gets `AccessDeniedException` from an SDK call |
| How many you need | Usually one shared across all tasks in an account | One **per service**, scoped to that service's resources |

```hcl
data "aws_iam_policy_document" "ecs_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "task_execution" {
  name               = "ecs-task-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

resource "aws_iam_role_policy_attachment" "task_execution" {
  role       = aws_iam_role.task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role" "task" {
  name               = "items-api-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

resource "aws_iam_role_policy" "task" {
  name   = "items-table-access"
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.task_dynamodb.json
}
```

Both roles use the **same trust policy** (`ecs-tasks.amazonaws.com`), which is part of why they get confused. The difference is entirely in what you attach to them and who holds them at runtime.

One extra wrinkle: if a container's `secrets` block reads from Secrets Manager, the permission goes on the **execution** role, because the agent fetches it before your code exists. If your code calls `GetSecretValue` itself, it goes on the **task** role.

## Services and Networking

```hcl
resource "aws_ecs_service" "api" {
  name            = "items-api"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.api.arn
  desired_count   = 2

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.service.id]
    assign_public_ip = false
  }

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  enable_execute_command = true

  lifecycle {
    ignore_changes = [desired_count]
  }
}
```

| Argument | Why it matters |
|----------|----------------|
| `network_configuration` | Required with `awsvpc`. Put tasks in **private** subnets and reach the internet through NAT, or through VPC endpoints for ECR, S3, Logs, and Secrets Manager |
| `assign_public_ip` | Must be `true` if a Fargate task sits in a public subnet and needs to pull from ECR without a NAT gateway or VPC endpoints. In a private subnet it must be `false` |
| `deployment_minimum_healthy_percent` / `_maximum_percent` | `100`/`200` is a rolling deployment that never dips below capacity. `50`/`100` is cheaper but drops capacity during deploys |
| `deployment_circuit_breaker` | Aborts a deployment whose tasks keep failing and rolls back to the last good revision. Turn it on; without it a bad image leaves you looping forever |
| `enable_execute_command` | Enables ECS Exec, a shell into a running task via SSM. Invaluable for debugging; requires `ssmmessages:*` on the **task** role |
| `ignore_changes = [desired_count]` | Essential once autoscaling owns the count, or every `terraform apply` will reset your service to the static number in code |

## Fargate, EC2, and Capacity Providers

There are two ways to say "where do these tasks run".

**`launch_type`** is the simple, exclusive form:

```hcl
launch_type = "FARGATE" # or "EC2"
```

**`capacity_provider_strategy`** is the flexible form, and the two are mutually exclusive - setting both is an error:

```hcl
capacity_provider_strategy {
  capacity_provider = "FARGATE"
  weight            = 1
  base              = 2 # always keep at least 2 tasks on on-demand
}

capacity_provider_strategy {
  capacity_provider = "FARGATE_SPOT"
  weight            = 4 # 4 of every 5 tasks above the base go to Spot
}
```

How `base` and `weight` interact:

- **`base`** is an absolute number of tasks placed on that provider first. Only one provider in the strategy may have a non-zero base.
- **`weight`** splits everything *above* the base proportionally. With weights 1 and 4, a service of 12 tasks and a base of 2 puts 2 + 2 on FARGATE and 8 on FARGATE_SPOT.

**FARGATE_SPOT** is roughly 70% cheaper and can be reclaimed with a two-minute SIGTERM warning. It is excellent for stateless web tasks behind a load balancer, batch work, and anything that can restart. It is wrong for a singleton, for a task holding a long-lived connection, or for the last copy of anything - hence the `base` on on-demand.

| Choice | Pick it when |
|--------|--------------|
| `launch_type = "FARGATE"` | One provider, simplest config, no Spot |
| FARGATE + FARGATE_SPOT strategy | Stateless services where you want the discount with an on-demand floor |
| EC2 capacity provider | You need GPUs, very large instances, host-level control, or deeper Spot savings via an ASG |

Switching an existing service between `launch_type` and `capacity_provider_strategy` forces a new deployment and, in some versions, a replacement of the service. Read the plan.

## ECR and the Image Chicken-and-Egg

```hcl
resource "aws_ecr_repository" "api" {
  name                 = "items-api"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "api" {
  repository = aws_ecr_repository.api.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep the last 20 tagged images"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["v"]
          countType     = "imageCountMoreThan"
          countNumber   = 20
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Expire untagged images after 7 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = { type = "expire" }
      },
    ]
  })
}
```

- **`image_tag_mutability = "IMMUTABLE"`** stops anyone from re-pushing `v1.4.2` with different bits. Combined with a lifecycle policy it makes "which code is running?" an answerable question.
- **`scan_on_push`** gives you basic CVE findings for free. Enhanced scanning via Amazon Inspector is configured at the registry level, not here.
- **A lifecycle policy is not optional** in practice. Untagged layers from a CI pipeline accumulate forever and ECR charges per GB-month.

### Terraform does not build images

This is the part that trips up every first containerisation. Your `aws_ecs_task_definition` references an image URI. If that image does not exist in ECR, `terraform apply` succeeds - Terraform happily registers a task definition pointing at nothing - and then the service's tasks fail with `CannotPullContainerError` forever.

Terraform is not a build tool. It has no `docker build`. The options are:

| Approach | Verdict |
|----------|---------|
| CI builds and pushes, Terraform consumes a tag or digest variable | **Do this.** Clear ownership, reproducible, works on every machine |
| `null_resource` + `local-exec` running `docker build && docker push` | Tempting, fragile. Needs Docker and credentials on every machine that plans, breaks in CI runners without a daemon, and the dependency ordering is implicit |
| Terraform creates the ECR repo in a separate earlier apply | Fine and common: a "bootstrap" stack owns the repo, the app stack owns the service |

The clean pattern is a tag or digest variable:

```hcl
variable "image_tag" {
  description = "Container image tag built and pushed by CI, e.g. a git SHA"
  type        = string

  validation {
    condition     = var.image_tag != "latest"
    error_message = "Use an immutable tag (a git SHA or a version), never 'latest'."
  }
}
```

CI does `docker build -t $REPO:$GIT_SHA . && docker push $REPO:$GIT_SHA`, then `terraform apply -var="image_tag=$GIT_SHA"`. Terraform plans a new task definition revision and a new deployment, and the plan shows exactly which image is going live.

**Never use `latest`.** The task definition would not change, so Terraform would plan nothing, so no deployment would happen - the container version of the `source_code_hash` bug from the previous lesson. If you want maximum rigour, pass an image **digest** (`sha256:...`) instead of a tag; it is the only identifier AWS cannot resolve to different bits later.

On the very first apply of a brand-new repository, the sequence is: apply the ECR repository, let CI build and push, then apply the service. Splitting those into two stacks (or two targeted applies) is normal and not a sign that you have done something wrong.

## Connecting a Service to an ALB

In [Module 4, Lesson 5](../../04-aws-deep-dive/05-load-balancing-autoscaling/README.md) you built an ALB with a target group pointing at EC2 instances through an Auto Scaling group. An ECS service attaches to the *same* kind of target group, with one critical difference.

```hcl
resource "aws_lb_target_group" "api" {
  name        = "items-api-tg"
  port        = 8080
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip" # <- awsvpc tasks register by IP, not instance ID

  health_check {
    enabled             = true
    path                = "/healthz"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  deregistration_delay = 30
}

resource "aws_ecs_service" "api" {
  # ...

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"   # must match a name in container_definitions
    container_port   = 8080    # must match its containerPort
  }

  health_check_grace_period_seconds = 60

  depends_on = [aws_lb_listener.https]
}
```

The five things that go wrong:

1. **`target_type` must be `"ip"`** for `awsvpc` tasks. The default is `"instance"`, which works for EC2 bridge-mode tasks and silently never registers a Fargate task.
2. **`container_name` is the name inside `container_definitions`**, not the service or family name. A typo produces a service that never stabilises.
3. **`depends_on` the listener.** A target group with no listener cannot pass health checks in some configurations, and the ordering is not inferred from the ECS service.
4. **`health_check_grace_period_seconds`** gives a slow-starting app time to boot before the ALB can mark it unhealthy and ECS kills it. Without it, a container that takes 45 seconds to warm up enters a kill-restart loop.
5. **The service security group must allow the ALB's security group** on the container port - reference the ALB's SG as the source, not a CIDR.

ECS registers and deregisters task IPs with the target group automatically as tasks come and go. You never manage `aws_lb_target_group_attachment` for an ECS service.

## Service Autoscaling

ECS services scale through **Application Auto Scaling**, the same generic service that scales DynamoDB and others. Two resources: a target (what can scale, and between which bounds) and one or more policies (when).

```hcl
resource "aws_appautoscaling_target" "api" {
  service_namespace  = "ecs"
  scalable_dimension = "ecs:service:DesiredCount"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.api.name}"

  min_capacity = 2
  max_capacity = 20
}

resource "aws_appautoscaling_policy" "cpu" {
  name               = "items-api-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.api.service_namespace
  scalable_dimension = aws_appautoscaling_target.api.scalable_dimension
  resource_id        = aws_appautoscaling_target.api.resource_id

  target_tracking_scaling_policy_configuration {
    target_value = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }

    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}
```

Notes:

- **`resource_id` has an exact format**: `service/<cluster-name>/<service-name>`. Build it from references so a rename cannot break it.
- **Useful predefined metrics**: `ECSServiceAverageCPUUtilization`, `ECSServiceAverageMemoryUtilization`, and `ALBRequestCountPerTarget` (which also needs a `resource_label` identifying the ALB and target group). Request count per target is usually the best signal for a web service, because it scales on the thing that actually causes load.
- **Asymmetric cooldowns**: scale out fast (60 s), scale in slowly (300 s). Scaling in too eagerly causes flapping, and the cost of one extra task for five minutes is trivial compared with an outage.
- **Pair it with `ignore_changes = [desired_count]`** on the service, as shown earlier. Otherwise autoscaling and Terraform fight over the same field on every apply.

## Logging with the awslogs Driver

Same trap as Lambda, different service: create the log group yourself.

```hcl
resource "aws_cloudwatch_log_group" "api" {
  name              = "/ecs/items-api"
  retention_in_days = 14
}
```

And reference it from `logConfiguration` as shown in the task definition. Specifics:

- **The log group must exist before the task starts.** Unlike Lambda, ECS will **not** create it for you unless you set `"awslogs-create-group" = "true"` in the options - and a group created that way has no retention and is not in your state. Create it as a resource.
- **`awslogs-stream-prefix` is effectively required** for Fargate. The resulting stream is `<prefix>/<container-name>/<task-id>`, which is what lets you find one task's output.
- **A missing or misspelled group is a start-up failure**, not a silent degradation: the task stops with `ResourceInitializationError`. That is a mercy compared with silently losing logs.
- For higher volume or multi-destination routing, `awsfirelens` with FluentBit replaces `awslogs`. Start with `awslogs`; move when you have a reason.

## EKS: An Overview

Everything above is ECS. EKS deserves a lesson of its own, and this course does not have a lab for it on purpose - a cluster costs real money per hour whether you use it or not. Here is what you need to know to make a decision and to recognise the shape of the Terraform.

### What it costs

The control plane is **about $0.10 per hour per cluster, roughly $73 a month**, before a single workload runs. Clusters left on an EKS version past its standard support window move to *extended support*, which is billed at a substantially higher hourly rate - so an abandoned cluster gets more expensive, not less. On top of the control plane you pay for nodes (EC2 or Fargate), the load balancers the AWS Load Balancer Controller creates, NAT gateways, and CloudWatch. A realistic small production cluster is several hundred dollars a month. ECS has no equivalent fixed cost.

### Use the community module

Writing EKS from raw resources means a cluster, node groups or Karpenter, an OIDC provider, IRSA roles, a CNI configuration, add-on versions, and security groups - several hundred lines before anything useful runs. The practical path is the community module:

```hcl
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = "platform"
  kubernetes_version = "1.34"

  vpc_id     = var.vpc_id
  subnet_ids = var.private_subnet_ids

  endpoint_public_access = false

  eks_managed_node_groups = {
    general = {
      instance_types = ["m7g.large"]
      ami_type       = "AL2023_ARM_64_STANDARD"
      min_size       = 2
      max_size       = 6
      desired_size   = 2
    }
  }
}
```

Pin the module version, read its upgrade guide before every major bump, and treat it as the de facto standard it has become. Hand-rolling EKS is a legitimate choice only if you need something the module cannot express.

> **Version note:** module input names and defaults change between major versions (v21 renamed several inputs from v20). Check the registry documentation for the exact version you pin rather than copying snippets, including this one, verbatim.

### Access entries replaced the aws-auth ConfigMap

For years, granting an IAM principal access to an EKS cluster meant editing a Kubernetes ConfigMap named `aws-auth` - inside the cluster, with a Kubernetes client, after the cluster existed. It was the worst part of EKS: unversioned, easy to corrupt, and locking yourself out was a one-typo mistake.

The modern replacement is **access entries**, which are plain AWS API objects and therefore ordinary Terraform resources:

```hcl
resource "aws_eks_cluster" "this" {
  name     = "platform"
  role_arn = aws_iam_role.cluster.arn
  version  = "1.34"

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = false
  }

  vpc_config {
    subnet_ids = var.private_subnet_ids
  }
}

resource "aws_eks_access_entry" "platform_admins" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_role.platform_admins.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "platform_admins" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_role.platform_admins.arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [aws_eks_access_entry.platform_admins]
}
```

`authentication_mode` takes `CONFIG_MAP` (legacy only), `API_AND_CONFIG_MAP` (migration), or `API` (access entries only). New clusters should use `API`. Access scope `type` is `cluster` or `namespace` (with a `namespaces` list). AWS publishes a set of managed access policies - cluster admin, admin, edit, view - so you rarely write Kubernetes RBAC for human access any more.

This is a genuine improvement: cluster access is now reviewed in the same pull request as the rest of your infrastructure, and `bootstrap_cluster_creator_admin_permissions = false` means the identity that ran `terraform apply` does not silently become a permanent cluster admin.

### Why mixing Terraform and Kubernetes providers is fragile

Sooner or later someone writes this:

```hcl
provider "kubernetes" {
  host                   = aws_eks_cluster.this.endpoint
  cluster_ca_certificate = base64decode(aws_eks_cluster.this.certificate_authority[0].data)
  # ... plus an exec block for the token
}

resource "kubernetes_namespace" "app" {
  metadata {
    name = "app"
  }
}
```

It works once, on an empty state, and then causes problems forever:

- **Provider configuration cannot depend on resources that do not exist yet.** On the first plan, `aws_eks_cluster.this.endpoint` is unknown, so the Kubernetes provider cannot be configured, and Terraform errors with a message about an invalid provider configuration. Classic chicken-and-egg.
- **`terraform destroy` is worse.** Terraform wants to destroy the cluster and the Kubernetes objects inside it in some order; once the cluster is gone, the Kubernetes provider cannot even refresh, and you are left with a state full of objects that can never be read or removed cleanly.
- **Credentials expire mid-apply.** The `exec` plugin fetches a token with a ~15 minute lifetime. A long apply can outlive it.
- **A cluster upgrade or endpoint change** reconfigures the provider halfway through someone else's plan.

The fix is structural: **separate stacks**.

| Stack | Owns | Provider(s) |
|-------|------|-------------|
| 1. Platform | VPC, EKS cluster, node groups, access entries, IRSA roles | `aws` |
| 2. Cluster add-ons | Controllers, CRDs, Helm releases (load balancer controller, external-dns, cert-manager) | `kubernetes`, `helm`, configured from **data sources or remote state**, not from resources in the same apply |
| 3. Applications | Deployments, services, ingresses | Usually not Terraform at all - Argo CD, Flux, or a CI pipeline |

In stack 2, configure the providers from `data "aws_eks_cluster"` and `data "aws_eks_cluster_auth"` looking up a cluster that already exists. The data sources resolve during plan against a real cluster, so there is no unknown-value problem and no destroy-ordering trap.

The broader principle, worth carrying beyond EKS: **do not let one Terraform apply create a thing and then configure a provider that talks to that thing.** It applies equally to an RDS instance and a `postgresql` provider, or a Vault cluster and a `vault` provider.

## Hands-On: Containerise a Service

There is no lab for this lesson, and that is deliberate: a realistic ECS lab needs a VPC with NAT or VPC endpoints, an ALB at roughly $0.0225 per hour, and an image you have built and pushed. None of that is free, and most of it you have already built piecemeal in Module 4.

Instead, do this as a design exercise against the stack you already have - plan it, read the plan, and destroy immediately if you apply at all:

1. Take the VPC and ALB from [Module 4, Lesson 5](../../04-aws-deep-dive/05-load-balancing-autoscaling/README.md) and add a second target group with `target_type = "ip"`.
2. Write an `aws_ecr_repository` with immutable tags, `scan_on_push`, and a lifecycle policy. Apply just that.
3. Build and push any public image you like under a git-SHA tag (`docker pull public.ecr.aws/nginx/nginx:stable`, retag, push).
4. Write the task definition with `jsonencode`, two roles, and the `awslogs` driver against a log group you created.
5. Write the service with `network_configuration`, the `load_balancer` block, a capacity provider strategy mixing FARGATE and FARGATE_SPOT, and `ignore_changes = [desired_count]`.
6. Add `aws_appautoscaling_target` and a target-tracking policy on `ALBRequestCountPerTarget`.
7. Run `terraform plan` and check: does the task definition reference a tag that exists? Is `container_name` right? Is the target group `ip`?
8. If you apply, `terraform destroy` as soon as you have seen a 200 from the ALB. The ALB is the expensive part.

The serverless lab in [Lesson 3](../03-serverless/README.md) remains the runnable one for this module.

## Best Practices

- **Choose the smallest platform that fits**: Lambda, then Fargate, then EC2 capacity, then EKS - and only move up when something concrete forces you.
- **Build `container_definitions` with `jsonencode`**, never a heredoc, and remember the keys are camelCase.
- **Keep execution role and task role separate**, with the execution role shared and the task role per service and narrow.
- **Put application secrets in the `secrets` block**, resolved from Secrets Manager or SSM, never in `environment`.
- **Pass an immutable image tag or digest as a variable.** Never `latest`. Build in CI, not in Terraform.
- **Make ECR repositories immutable** and give every one a lifecycle policy.
- **Use `target_type = "ip"`** for any `awsvpc` service, and set a health check grace period.
- **Enable the deployment circuit breaker with rollback** on every service.
- **Add `ignore_changes = [desired_count]`** as soon as autoscaling is in play.
- **Create log groups as Terraform resources with a retention**, for ECS exactly as for Lambda.
- **Keep an on-demand `base`** under any FARGATE_SPOT strategy.
- **Never configure the Kubernetes or Helm provider from resources created in the same apply.** Separate stacks, data sources, remote state.

## Summary

- Fargate gives you containers with close to Lambda's operational surface and no control-plane bill; **EKS costs ~$73/month per cluster before any workload**
- ECS is four objects: **cluster, task definition (immutable, versioned), task, service**
- `container_definitions` is a JSON string built with `jsonencode`, with **camelCase** keys
- **Execution role** = the agent pulling images, writing logs, and fetching `secrets`; **task role** = your code's AWS calls. Same trust policy, different jobs, very different failure symptoms
- `awsvpc` gives every task its own ENI and security group, and forces **`target_type = "ip"`** on the ALB target group
- `capacity_provider_strategy` with **`base` on FARGATE and `weight` on FARGATE_SPOT** buys ~70% off with an on-demand floor
- **Terraform does not build images.** CI builds and pushes; Terraform consumes an immutable tag or digest variable
- Autoscaling is `aws_appautoscaling_target` + `_policy`, with `resource_id = "service/<cluster>/<service>"` and `ignore_changes = [desired_count]` on the service
- **Create the `awslogs` log group yourself**, with a retention
- **Access entries** (`aws_eks_access_entry`, `aws_eks_access_policy_association`, `authentication_mode = "API"`) replaced the `aws-auth` ConfigMap and made cluster access reviewable
- **Separate the AWS stack from the Kubernetes stack.** Configuring a provider from a resource in the same apply breaks on first plan and on destroy

## Next Steps

Your containers and functions now need a front door: DNS, TLS certificates, and a CDN. Continue to [Lesson 5: Edge & DNS](../05-edge-and-dns/README.md).
