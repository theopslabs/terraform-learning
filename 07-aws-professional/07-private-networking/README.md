# Lesson 7: Private Networking and Cost Control

**Duration:** 60 minutes | **Level:** Advanced

## Table of Contents

- [The NAT Gateway Problem](#the-nat-gateway-problem)
- [Gateway Endpoints for S3 and DynamoDB](#gateway-endpoints-for-s3-and-dynamodb)
- [Interface Endpoints and PrivateLink](#interface-endpoints-and-privatelink)
- [Which Endpoints Pay for Themselves](#which-endpoints-pay-for-themselves)
- [Endpoint Policies](#endpoint-policies)
- [A Worked Cost Comparison](#a-worked-cost-comparison)
- [Connecting VPCs](#connecting-vpcs)
- [Exposing Your Own Service with PrivateLink](#exposing-your-own-service-with-privatelink)
- [DNS Resolution Across VPCs](#dns-resolution-across-vpcs)
- [Hands-On: Endpoints for a Private Workload](#hands-on-endpoints-for-a-private-workload)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## The NAT Gateway Problem

The VPC you built in [Module 4](../../04-aws-deep-dive/01-networking-vpc/README.md) has a NAT Gateway so private instances can reach the internet. It is the single most common surprise on a small AWS bill, for two reasons that compound:

1. **An hourly charge per NAT Gateway.** It is billed whether or not a single byte flows, and a highly available design has one per Availability Zone — so a three-AZ VPC pays it three times.
2. **A per-GB data processing charge on everything that passes through.** This is charged *in addition to* the normal data transfer charge, and it applies to traffic going to AWS services in the same region too.

That second point is what catches people. An application in a private subnet that pulls container images from ECR, writes logs to CloudWatch, reads objects from S3 and fetches secrets from Secrets Manager is sending all of that through the NAT Gateway, paying a per-GB processing fee for traffic that never leaves AWS. A CI fleet pulling a 1 GB image a few hundred times a day can make the NAT Gateway the largest line on the bill — larger than the compute doing the work.

> **Check the numbers yourself.** Per-GB and per-hour rates differ by region and change over time, so this lesson deliberately uses relative magnitudes rather than dollar figures. Get the current rates from the [VPC pricing page](https://aws.amazon.com/vpc/pricing/) (NAT Gateway and PrivateLink sections) and your own [Cost Explorer](https://aws.amazon.com/aws-cost-management/aws-cost-explorer/), filtered to the `NatGateway` usage types.

There are three ways to reduce it, in order of how much they usually save:

- **Keep AWS-bound traffic off the NAT Gateway entirely** with VPC endpoints. This lesson.
- **Reduce the number of NAT Gateways.** One shared gateway instead of one per AZ is cheaper but gives up AZ isolation; acceptable in dev, rarely in production.
- **Reduce the traffic.** Cache container images, batch log shipping, compress.

Alarm on `BytesOutToDestination` for each NAT Gateway (see [Lesson 6](../06-observability/README.md)) so a sudden change is visible the same day rather than at the end of the month.

## Gateway Endpoints for S3 and DynamoDB

A **gateway endpoint** is not a device. It is a route-table entry pointing at a prefix list of the service's IP ranges. Traffic to S3 or DynamoDB leaves the subnet toward AWS directly, never touching the NAT Gateway.

There are exactly two gateway endpoints: **S3** and **DynamoDB**. They are **free** — no hourly charge, no per-GB charge.

```hcl
data "aws_region" "current" {}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"

  # Every route table whose subnets should use the endpoint.
  route_table_ids = concat(
    aws_route_table.private[*].id,
    [aws_route_table.public.id],
  )

  tags = {
    Name = "${var.project_name}-s3-gateway"
  }
}

resource "aws_vpc_endpoint" "dynamodb" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.dynamodb"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private[*].id
}
```

Things to know:

- **`route_table_ids` is the whole configuration.** Forget a route table and those subnets keep using the NAT Gateway, silently and expensively. The symptom is "it works, but the bill did not change".
- **Terraform may fight with the route tables.** If you also manage routes with `aws_route` resources, the endpoint's injected route can cause perpetual diffs. Keep route tables managed as `aws_route_table` with inline routes, or use `aws_vpc_endpoint_route_table_association` to attach the endpoint to tables one at a time.
- **They are regional.** An endpoint for `us-east-1` S3 does nothing for a bucket in `eu-west-1`; cross-region traffic still goes out through the NAT Gateway.
- **They do not work across VPC peering, Transit Gateway, VPN or Direct Connect.** A gateway endpoint only serves the VPC it is in. This is the main reason large organisations end up with interface endpoints for S3 as well.
- **Source IPs change.** Requests arrive at S3 from the instance's private IP via the endpoint, so a bucket policy restricting `aws:SourceIp` to your NAT Gateway's public IP will start denying. Use `aws:SourceVpce` or `aws:SourceVpc` instead.

```hcl
# Bucket policy condition that survives the switch to an endpoint.
condition {
  test     = "StringEquals"
  variable = "aws:SourceVpce"
  values   = [aws_vpc_endpoint.s3.id]
}
```

If nothing else in this lesson applies to your account, the S3 gateway endpoint still does. It is free, it takes four lines, and for most workloads it is the single largest NAT Gateway saving available.

## Interface Endpoints and PrivateLink

An **interface endpoint** is real infrastructure: an elastic network interface with a private IP in each subnet you choose, fronted by PrivateLink. Most AWS services support one — and unlike gateway endpoints, they are **not free**.

```hcl
resource "aws_security_group" "endpoints" {
  name        = "${var.project_name}-vpc-endpoints"
  description = "Allow HTTPS from the VPC to interface endpoints"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTPS from inside the VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [aws_vpc.main.cidr_block]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

locals {
  interface_endpoints = [
    "ecr.api",
    "ecr.dkr",
    "logs",
    "ssm",
    "ssmmessages",
    "ec2messages",
    "secretsmanager",
    "sts",
  ]
}

resource "aws_vpc_endpoint" "interface" {
  for_each = toset(local.interface_endpoints)

  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.${each.value}"
  vpc_endpoint_type = "Interface"

  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true

  tags = {
    Name = "${var.project_name}-${replace(each.value, ".", "-")}"
  }
}
```

| | Gateway endpoint | Interface endpoint |
|---|---|---|
| **Services** | S3 and DynamoDB only | Most AWS services, plus third-party and your own via PrivateLink |
| **Mechanism** | Route table entry to a prefix list | ENI with a private IP in each chosen subnet |
| **Cost** | Free | Hourly charge **per endpoint per AZ**, plus a per-GB data processing charge |
| **Security group** | Not applicable | Required — it is an ENI |
| **Works over peering / TGW / VPN / DX** | No | Yes |
| **DNS** | Uses the service's public DNS name, routed via the prefix list | `private_dns_enabled` overrides the service name inside the VPC |
| **Cross-region** | No | No |

### private_dns_enabled

This is what makes the endpoint transparent. With it on, `secretsmanager.eu-west-1.amazonaws.com` resolves inside the VPC to the endpoint's private IPs, so the AWS SDK needs no configuration change at all. With it off, you must use the endpoint-specific DNS name from the `dns_entry` attribute, which almost nothing does by default.

Two caveats:

- The VPC needs `enable_dns_support` and `enable_dns_hostnames` set to `true`, or enabling private DNS fails.
- Only one endpoint per service per VPC can own the private DNS name. A second one errors.

### Multiply by AZ, not by endpoint

The hourly charge is **per endpoint, per Availability Zone**. Eight services across three AZs is 24 hourly charges, not 8. This is the arithmetic that decides whether endpoints save money, and it is why "just add endpoints for everything" is bad advice.

For a low-traffic dev VPC, placing interface endpoints in a single AZ is a legitimate trade: a third of the hourly cost, at the price of losing the service if that AZ fails. Pass the subnet list in as a variable so dev and production can differ.

## Which Endpoints Pay for Themselves

The decision is arithmetic, per endpoint, per environment:

```text
Interface endpoint is cheaper when:

  (NAT per-GB processing rate x GB through this endpoint per month)
      >
  (endpoint hourly rate x 730 x number of AZs)
      + (endpoint per-GB rate x GB per month)
```

Since the endpoint's own per-GB rate is lower than the NAT Gateway's processing rate, the saving per GB is the difference between the two, and you need enough traffic to cover the fixed hourly cost.

In practice that gives a short list:

| Service | Verdict | Why |
|---------|---------|-----|
| **S3** (gateway) | **Always** | Free, and usually the largest volume |
| **DynamoDB** (gateway) | **Always** | Free |
| **ecr.api** + **ecr.dkr** | **Almost always**, if you run containers | Image layers are large and pulled constantly. Note ECR needs the **S3 gateway endpoint too** — layers are served from S3 |
| **logs** (CloudWatch Logs) | **Usually** | Continuous, grows with the fleet |
| **ssm**, **ssmmessages**, **ec2messages** | **Usually, for a different reason** | Session Manager replaces bastion hosts and inbound SSH. Low traffic, but it buys a security posture, not just savings. All three are needed |
| **secretsmanager** | **Often** | Low volume, but it keeps credential fetches off the public internet entirely |
| **sts** | **Often** | Tiny volume; the case is latency and blast radius, not cost |
| **kms** | Situational | Only if you encrypt or decrypt frequently from private subnets |
| **monitoring** (CloudWatch metrics), **events**, **sqs**, **sns** | Situational | Measure first. These are usually small |
| Everything else | **Measure first** | An endpoint with no traffic is pure cost |

The security argument matters as much as the cost one. A private subnet with endpoints for everything it uses and **no NAT Gateway at all** cannot reach the internet, which removes a whole class of exfiltration and supply-chain risk. That is a defensible reason to pay for an endpoint that does not pay for itself.

**How to measure before you decide:** enable [VPC flow logs](../../04-aws-deep-dive/01-networking-vpc/README.md) on the private subnets, then query them in Logs Insights for traffic to the service's prefix list, or use Cost Explorer grouped by usage type to see the `NatGateway-Bytes` line. Decide with data, not with a blog post.

## Endpoint Policies

Both kinds of endpoint accept a resource policy that limits what can be reached *through* them. The default policy allows everything, which means your S3 gateway endpoint can currently reach every bucket in AWS — including an attacker's.

```hcl
data "aws_iam_policy_document" "s3_endpoint" {
  statement {
    sid       = "AllowOwnBucketsOnly"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:ListBucket"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private[*].id
  policy            = data.aws_iam_policy_document.s3_endpoint.json
}
```

`aws:ResourceAccount` (or `aws:PrincipalOrgID` for an organisation) is the condition that turns an endpoint into a data-exfiltration control. Three things to remember:

- **An endpoint policy only narrows.** It cannot grant anything the caller's IAM policy does not already allow.
- **ECR, and any service that serves content from S3**, needs the S3 endpoint policy to allow the AWS-owned buckets it reads layers from. An over-tight `aws:ResourceAccount` policy breaks image pulls with a confusing error.
- **`aws_vpc_endpoint_policy`** is a separate resource for attaching a policy to an endpoint you did not create in the same configuration.

## A Worked Cost Comparison

Take a realistic private workload: an ECS service across three AZs, pulling container images from ECR on every deploy, writing logs to CloudWatch, reading and writing S3, fetching secrets at start-up, and making occasional calls to a third-party API.

Monthly egress from the private subnets, say:

| Destination | Volume |
|-------------|--------|
| S3 | 500 GB |
| ECR image layers | 300 GB |
| CloudWatch Logs | 100 GB |
| Secrets Manager, STS, SSM | under 1 GB |
| Third-party API on the internet | 20 GB |

### Option A: NAT only

Three NAT Gateways (one per AZ). You pay:

- 3 x hourly NAT charge, every hour of the month.
- The per-GB NAT processing charge on **920 GB** — all of it, including the 900 GB that never leaves AWS.

This is the default VPC design, and it is the most expensive of the three by a wide margin at this volume.

### Option B: NAT plus endpoints

Add the S3 and DynamoDB gateway endpoints (free) and interface endpoints for `ecr.api`, `ecr.dkr`, `logs`, `secretsmanager`, `sts`, `ssm`, `ssmmessages`, `ec2messages`.

- The 500 GB of S3 traffic now costs **nothing** to route — gateway endpoints are free.
- The 400 GB of ECR and Logs traffic moves to interface endpoints, paying the lower endpoint per-GB rate instead of the NAT processing rate.
- You still pay 3 x hourly NAT (needed for the third-party API), **plus** 8 endpoints x 3 AZs = 24 hourly endpoint charges.
- Only 20 GB now goes through the NAT Gateway's per-GB meter.

At this volume the per-GB saving on 900 GB comfortably exceeds the 24 added hourly charges, so Option B wins — but notice how much of the win comes from the free S3 endpoint alone.

### Option C: Endpoints only, no NAT

Remove the NAT Gateways entirely. The 20 GB to the third-party API now has to go somewhere: an egress proxy in a public subnet, or the dependency moves behind PrivateLink.

- 3 x hourly NAT charge disappears completely.
- 24 hourly endpoint charges remain.
- Nothing in the private subnets can reach the internet. That is the security win.

This is the cheapest option **and** the most secure one, if and only if you can eliminate the general internet dependency. Most teams cannot, immediately — which is why Option B is where most production VPCs land, with a plan to get to C.

### Where the arithmetic flips

Now run the same comparison for a **dev VPC** that does 5 GB a month across all services:

- Option A costs 1 NAT hourly charge (dev does not need three) plus pennies of processing.
- Option B adds 8 endpoints x however many AZs — which at 5 GB of traffic cannot possibly be recovered.

**Endpoints are not automatically cheaper.** Below a few tens of GB per endpoint per month, an interface endpoint costs more than the NAT traffic it replaces. The honest pattern is:

| Environment | Recommendation |
|-------------|----------------|
| Production, high volume | Gateway endpoints always; interface endpoints for ECR, Logs, and anything you measured |
| Production, security-driven | Interface endpoints regardless of volume; no NAT at all if possible |
| Staging | Gateway endpoints; interface endpoints only in one AZ |
| Dev / sandbox | Gateway endpoints (free). One shared NAT Gateway. Skip interface endpoints except `ssm`/`ssmmessages`/`ec2messages` if you use Session Manager |

Make this a module variable rather than a copy-paste decision:

```hcl
variable "interface_endpoints" {
  description = "AWS service names to create interface endpoints for. Empty in dev."
  type        = list(string)
  default     = []
}

variable "endpoint_subnet_ids" {
  description = "Subnets for interface endpoint ENIs. One subnet in dev, one per AZ in production."
  type        = list(string)
}
```

## Connecting VPCs

Endpoints solve "reach an AWS service". Connecting VPCs to each other is a different question with three answers.

| | VPC Peering | Transit Gateway | Cloud WAN |
|---|---|---|---|
| **Topology** | Point to point, one connection per pair | Hub and spoke | Managed global network with policy-defined segments |
| **Connections for N VPCs (full mesh)** | N(N-1)/2 — 45 for 10 VPCs | N attachments | N attachments, centrally policed |
| **Transitive routing** | **No** — A↔B and B↔C does not give A↔C | Yes | Yes |
| **Cost shape** | No hourly charge; only data transfer | Hourly per attachment **and** per-GB through the TGW | TGW-style charges plus a core network edge charge per region |
| **Cross-region** | Yes | Yes, via TGW peering | Yes, natively |
| **Routing control** | Route tables in each VPC | TGW route tables, per attachment | Declarative policy document, segments and sharing rules |
| **Overlapping CIDRs** | Not supported | Not supported | Not supported |
| **Good for** | Two or three VPCs, a shared-services VPC | 4+ VPCs, hybrid with VPN/Direct Connect, centralised egress | Many accounts and regions, a network team that wants policy as code |

The decision in one line: **peering up to about three VPCs, Transit Gateway beyond that, Cloud WAN when you have multiple regions and a network team to run it.**

```hcl
resource "aws_vpc_peering_connection" "shared" {
  vpc_id      = aws_vpc.app.id
  peer_vpc_id = aws_vpc.shared.id
  auto_accept = true

  tags = {
    Name = "app-to-shared"
  }
}

# Peering creates no routes. You must add them on both sides.
resource "aws_route" "app_to_shared" {
  count = length(aws_route_table.private)

  route_table_id            = aws_route_table.private[count.index].id
  destination_cidr_block    = aws_vpc.shared.cidr_block
  vpc_peering_connection_id = aws_vpc_peering_connection.shared.id
}
```

```hcl
resource "aws_ec2_transit_gateway" "main" {
  description                     = "Shared transit gateway"
  default_route_table_association = "disable"
  default_route_table_propagation = "disable"
  dns_support                     = "enable"

  tags = {
    Name = "${var.project_name}-tgw"
  }
}

resource "aws_ec2_transit_gateway_vpc_attachment" "app" {
  transit_gateway_id = aws_ec2_transit_gateway.main.id
  vpc_id             = aws_vpc.app.id
  subnet_ids         = aws_subnet.tgw[*].id # one small /28 per AZ

  transit_gateway_default_route_table_association = false
  transit_gateway_default_route_table_propagation = false
}

resource "aws_ec2_transit_gateway_route_table" "prod" {
  transit_gateway_id = aws_ec2_transit_gateway.main.id
}

resource "aws_ec2_transit_gateway_route_table_association" "app" {
  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.app.id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.prod.id
}
```

Transit Gateway cost notes, because they surprise people as much as NAT does:

- **Every attachment is billed hourly**, including attachments that carry no traffic. Ten VPCs is ten hourly charges before a single packet.
- **There is a per-GB charge for data processed by the TGW**, on top of any data transfer charge. Traffic that crosses the TGW *and* then a NAT Gateway pays both meters.
- **Disable default route table association and propagation** (as above) and attach explicitly. The defaults silently give every attachment reachability to every other — a flat network with extra steps, and it is very hard to unpick later.
- **Dedicate a small subnet per AZ for the attachment ENIs.** A `/28` is enough and keeps the attachment out of your application address space.

A common pattern is **centralised egress**: one NAT Gateway per AZ in a shared egress VPC, with every spoke routing `0.0.0.0/0` to the TGW. It replaces N sets of NAT Gateways with one — but every byte now pays the TGW per-GB charge as well as the NAT processing charge. It wins on the hourly charges with enough spokes, and loses on per-GB. Measure.

## Exposing Your Own Service with PrivateLink

PrivateLink is not only for AWS services. You can put your own service behind a Network Load Balancer (or Gateway Load Balancer) and let other accounts create interface endpoints to it — without peering, without exposing anything to the internet, and with no CIDR coordination at all.

```hcl
# Provider account
resource "aws_vpc_endpoint_service" "api" {
  acceptance_required        = true
  network_load_balancer_arns = [aws_lb.api.arn]
  supported_ip_address_types = ["ipv4"]

  tags = {
    Name = "${var.project_name}-privatelink"
  }
}

resource "aws_vpc_endpoint_service_allowed_principal" "customer" {
  vpc_endpoint_service_id = aws_vpc_endpoint_service.api.id
  principal_arn           = "arn:aws:iam::${var.customer_account_id}:root"
}

output "service_name" {
  description = "Give this to the consumer; they use it as service_name on their endpoint."
  value       = aws_vpc_endpoint_service.api.service_name
}
```

```hcl
# Consumer account
resource "aws_vpc_endpoint" "vendor_api" {
  vpc_id            = aws_vpc.main.id
  service_name      = var.vendor_service_name
  vpc_endpoint_type = "Interface"

  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = false # unless the provider verified a custom private DNS name
}
```

Why this beats peering for a service boundary:

- **Traffic is one-way.** The consumer can reach the service; the service cannot reach into the consumer's VPC. Peering is bidirectional.
- **No CIDR coordination.** Overlapping address space between the two VPCs does not matter, because the consumer only ever talks to the endpoint's ENI in their own subnet.
- **Per-consumer access control.** `acceptance_required = true` plus `aws_vpc_endpoint_service_allowed_principal` gives a per-account allow list. Revoking is one resource.
- **Cost moves to the consumer.** They pay the endpoint hourly and per-GB charges; the provider pays for the NLB.

The usual snag is DNS: by default the consumer gets an ugly endpoint DNS name. A provider can set `private_dns_name` on the endpoint service and prove domain ownership with a TXT record, after which `private_dns_enabled = true` works for consumers as it does for AWS services.

## DNS Resolution Across VPCs

Private hosted zones resolve only in VPCs associated with them, and the Route 53 Resolver's `.2` address is per-VPC. Connecting networks does not connect their DNS. Three mechanisms cover the cases.

### Associate the private zone with more VPCs

The simplest answer when everything is in AWS and you own both zones. Same account:

```hcl
resource "aws_route53_zone_association" "app" {
  zone_id = aws_route53_zone.internal.zone_id
  vpc_id  = aws_vpc.app.id
}
```

Cross-account needs a handshake: `aws_route53_vpc_association_authorization` in the zone's account, then `aws_route53_zone_association` in the VPC's account, with a `provider` alias for each.

### Resolver endpoints for hybrid DNS

To resolve names that live outside AWS (or to let on-premises resolve AWS private zones), you need Route 53 Resolver endpoints — ENIs that accept or forward DNS queries.

```hcl
resource "aws_route53_resolver_endpoint" "outbound" {
  name               = "${var.project_name}-outbound"
  direction          = "OUTBOUND"
  security_group_ids = [aws_security_group.resolver.id]
  protocols          = ["Do53", "DoH"]

  dynamic "ip_address" {
    for_each = aws_subnet.private
    content {
      subnet_id = ip_address.value.id
    }
  }
}

# Send corp.example.com queries to the on-premises DNS servers.
resource "aws_route53_resolver_rule" "corp" {
  name                 = "corp-forward"
  domain_name          = "corp.example.com"
  rule_type            = "FORWARD"
  resolver_endpoint_id = aws_route53_resolver_endpoint.outbound.id

  target_ip {
    ip   = "10.100.0.10"
    port = 53
  }

  target_ip {
    ip   = "10.100.1.10"
    port = 53
  }
}

resource "aws_route53_resolver_rule_association" "corp" {
  resolver_rule_id = aws_route53_resolver_rule.corp.id
  vpc_id           = aws_vpc.main.id
}
```

- **OUTBOUND** endpoints forward queries from the VPC to your DNS servers, selected by forwarding rules.
- **INBOUND** endpoints give on-premises resolvers an address inside the VPC to query, so they can resolve AWS private zones.
- **Resolver endpoints are billed per ENI per hour**, plus per query. Two ENIs is the minimum for availability, so this is not free — share one pair in a central networking VPC and distribute the rules with AWS RAM (`aws_ram_resource_share`) rather than building a set per VPC.

| Requirement | Mechanism |
|-------------|-----------|
| Several of my VPCs must resolve one private zone | Zone associations |
| My VPC must resolve on-premises names | OUTBOUND endpoint plus a FORWARD rule |
| On-premises must resolve my AWS private zone | INBOUND endpoint |
| Many accounts share one set of rules | Resolver rules shared with AWS RAM |
| Block known-bad domains from the VPC | Route 53 Resolver DNS Firewall (`aws_route53_resolver_firewall_rule_group`) |

## Hands-On: Endpoints for a Private Workload

There is no paid networking lab in this module — a NAT Gateway, a Transit Gateway and a set of interface endpoints all bill by the hour, and leaving one running by accident is exactly the mistake this lesson is about.

Practise on what you already have instead:

- Take the [m04-vpc](../../labs/m04-vpc/README.md) lab and add the S3 gateway endpoint to the private route tables. It is free, and `terraform plan` shows exactly which route tables are affected. Then query the VPC's flow logs for traffic that still goes to the NAT Gateway.
- Write the interface-endpoint `for_each` from this lesson against a `mock_provider "aws" {}` test (see [m05-terraform-test](../../labs/m05-terraform-test/README.md)) and assert that `private_dns_enabled` is true and that the security group allows 443 from the VPC CIDR only. The whole configuration is checkable offline.
- Open Cost Explorer for your own account, filter to the `NatGateway` usage types, and group by usage type. The split between the hourly and per-GB lines tells you immediately which of the three options above applies to you.

## Best Practices

- **Add the S3 and DynamoDB gateway endpoints to every VPC.** They are free and they cover the largest volumes.
- **Attach gateway endpoints to every relevant route table**, not just the first one, or the saving silently does not happen.
- **Use `aws:SourceVpce` or `aws:SourceVpc` in bucket policies**, never a NAT Gateway public IP.
- **Measure before adding interface endpoints.** Flow logs and Cost Explorer, not guesswork — the hourly charge is per endpoint **per AZ**.
- **Make the endpoint list and the endpoint subnets module variables**, so dev can run one AZ or none.
- **Add `ssm`, `ssmmessages` and `ec2messages` even when they do not pay for themselves** if it lets you delete bastion hosts.
- **Put an endpoint policy with `aws:ResourceAccount` or `aws:PrincipalOrgID` on the S3 endpoint**, and remember to allow the AWS-owned buckets ECR reads from.
- **Disable the Transit Gateway default route table association and propagation**, then attach explicitly.
- **Budget for TGW attachments as a fixed cost**, and remember TGW per-GB stacks on top of NAT per-GB.
- **Prefer PrivateLink to peering for service boundaries**: one-way, no CIDR coordination, per-account allow list.
- **Alarm on NAT Gateway `BytesOutToDestination`** so a change in traffic shape is visible within the day.
- **Aim for no NAT Gateway at all in private subnets.** It is the cheapest and the most secure end state, even if it takes a while to get there.

## Summary

- NAT Gateways bill hourly per gateway **and** per GB processed, including traffic to AWS services that never leaves the region — usually the largest avoidable line on a small bill
- Gateway endpoints exist only for S3 and DynamoDB, are configured purely through `route_table_ids`, and are free; forgetting a route table silently costs you the saving
- Interface endpoints are ENIs fronted by PrivateLink: a security group is required, `private_dns_enabled` makes them transparent to SDKs, and they bill hourly **per endpoint per AZ** plus per GB
- The endpoints that normally pay for themselves are ECR (api and dkr, with the S3 gateway endpoint alongside), CloudWatch Logs, and — for security rather than cost — ssm, ssmmessages, ec2messages, secretsmanager and sts
- Endpoints are not automatically cheaper: below a few tens of GB per month per endpoint, the hourly charge exceeds the NAT traffic it replaces, so dev VPCs should usually stop at the free gateway endpoints
- Endpoint policies with `aws:ResourceAccount` or `aws:PrincipalOrgID` turn an endpoint into an exfiltration control, but can break ECR if they are too tight
- VPC peering is non-transitive and suits two or three VPCs; Transit Gateway suits four or more and hybrid connectivity, at an hourly cost per attachment plus per GB; Cloud WAN adds policy-driven multi-region segmentation
- PrivateLink (`aws_vpc_endpoint_service`) exposes your own NLB-backed service to other accounts one-way, with no CIDR coordination and a per-principal allow list
- DNS does not follow connectivity: use zone associations within AWS, Route 53 Resolver OUTBOUND and INBOUND endpoints for hybrid, and share resolver rules with AWS RAM rather than duplicating them

## Next Steps

Complete the [Module 7 Exercises](../exercises.md), then review the [Module 7 overview](../README.md).
