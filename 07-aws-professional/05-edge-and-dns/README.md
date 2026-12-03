# Lesson 5: Edge, DNS and Certificates

**Duration:** 90 minutes | **Level:** Advanced

## Table of Contents

- [Why Edge and DNS Belong in Terraform](#why-edge-and-dns-belong-in-terraform)
- [Route 53 Hosted Zones](#route-53-hosted-zones)
- [Record Types in Terraform](#record-types-in-terraform)
- [Alias Records and the Zone Apex](#alias-records-and-the-zone-apex)
- [Delegation When the Domain Is Registered Elsewhere](#delegation-when-the-domain-is-registered-elsewhere)
- [ACM Certificates with DNS Validation](#acm-certificates-with-dns-validation)
- [Certificates for CloudFront and the us-east-1 Rule](#certificates-for-cloudfront-and-the-us-east-1-rule)
- [HTTPS on an Application Load Balancer](#https-on-an-application-load-balancer)
- [CloudFront in Front of a Private S3 Bucket](#cloudfront-in-front-of-a-private-s3-bucket)
- [Cache Policies and Legacy forwarded_values](#cache-policies-and-legacy-forwarded_values)
- [Invalidations and Why Terraform Does Not Do Them](#invalidations-and-why-terraform-does-not-do-them)
- [If You Do Not Have a Domain](#if-you-do-not-have-a-domain)
- [Hands-On: Private Bucket Behind CloudFront](#hands-on-private-bucket-behind-cloudfront)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why Edge and DNS Belong in Terraform

The stack from [Module 4](../../04-aws-deep-dive/README.md) stops at an Application Load Balancer with an ugly `*.elb.amazonaws.com` name on port 80. Everything a user actually experiences lives in the three services this lesson covers:

| Service | What it owns | What goes wrong when it is clicked by hand |
|---------|--------------|--------------------------------------------|
| **Route 53** | The name people type | A record points at a load balancer that was replaced last week |
| **ACM** | The padlock | A certificate expires because nobody owns the renewal validation records |
| **CloudFront** | Latency, TLS termination, caching | Cache behaviour differs between environments and nobody can say why |

These are also the resources people are most tempted to "just fix in the console", because an outage here is visible to everyone. Codifying them is what makes the fix reviewable.

## Route 53 Hosted Zones

A **hosted zone** is a container for the records of one domain. There are two kinds.

```hcl
# Public zone: answers queries from the public internet.
resource "aws_route53_zone" "public" {
  name    = "example.com"
  comment = "Public zone for example.com"

  tags = {
    ManagedBy = "terraform"
  }
}

# Private zone: answers queries only from the VPCs associated with it.
resource "aws_route53_zone" "internal" {
  name    = "internal.example.com"
  comment = "Internal service discovery"

  vpc {
    vpc_id = aws_vpc.main.id
  }
}
```

| | Public zone | Private zone |
|---|---|---|
| **Who can resolve it** | Anyone on the internet | Only associated VPCs |
| **Needs delegation** | Yes — NS records at the registrar | No |
| **Billed per zone** | Yes | Yes |
| **Typical use** | `example.com`, `api.example.com` | `db.internal`, service discovery |
| **Requirement** | — | The VPC needs `enable_dns_support` and `enable_dns_hostnames` |

Two details that cost people hours:

- **A private zone can shadow a public one.** If you create a private zone for `example.com` and associate it with a VPC, instances in that VPC can no longer resolve *any* `example.com` name that is not in the private zone — including `www.example.com`. Prefer a dedicated subdomain such as `internal.example.com`.
- **Associating a VPC from another account** cannot be done with the `vpc` block alone. Use `aws_route53_vpc_association_authorization` in the zone's account and `aws_route53_zone_association` in the VPC's account.

```hcl
# Attach a second VPC to an existing private zone (same account).
resource "aws_route53_zone_association" "secondary" {
  zone_id = aws_route53_zone.internal.zone_id
  vpc_id  = aws_vpc.secondary.id
}
```

> **Warning:** Do not mix the `vpc` block and `aws_route53_zone_association` for the same VPC — Terraform will fight with itself on every plan. Pick one.

## Record Types in Terraform

Every record is an `aws_route53_record`. Simple records carry `records` and a `ttl`:

```hcl
resource "aws_route53_record" "mx" {
  zone_id = aws_route53_zone.public.zone_id
  name    = "example.com"
  type    = "MX"
  ttl     = 3600

  records = [
    "10 inbound-smtp.example.net",
    "20 backup-smtp.example.net",
  ]
}

resource "aws_route53_record" "txt_spf" {
  zone_id = aws_route53_zone.public.zone_id
  name    = "example.com"
  type    = "TXT"
  ttl     = 300
  records = ["v=spf1 include:amazonses.com -all"]
}
```

| Type | Use it for | Notes |
|------|-----------|-------|
| `A` / `AAAA` | IPv4 / IPv6 addresses | Also the type used for alias records |
| `CNAME` | One name pointing at another | **Not allowed at the zone apex** |
| `MX`, `TXT`, `SRV` | Mail, verification, service discovery | Quote carefully — Terraform passes the string through |
| `NS` | Delegation of a subdomain | The apex `NS` record is created with the zone |
| Alias (`A` with `alias`) | ALB, NLB, CloudFront, S3 website, API Gateway, another Route 53 record | AWS-specific, no `ttl`, no `records` |

A record resource replaces whatever is at that name and type. By default Terraform refuses to overwrite a record it did not create; `allow_overwrite = true` opts in, which you need when importing records AWS created for you.

## Alias Records and the Zone Apex

DNS forbids a `CNAME` at the apex of a zone (`example.com` itself), because the apex must also hold `SOA` and `NS` records and a `CNAME` cannot coexist with other records. That is a problem when your origin is an ALB or a CloudFront distribution, which only give you a name, never a stable IP.

Route 53 solves this with **alias records**: an `A` record that Route 53 resolves internally to the target's current addresses.

```hcl
resource "aws_route53_record" "apex" {
  zone_id = aws_route53_zone.public.zone_id
  name    = "example.com"
  type    = "A"

  alias {
    name                   = aws_lb.app.dns_name
    zone_id                = aws_lb.app.zone_id
    evaluate_target_health = true
  }
}

resource "aws_route53_record" "cdn" {
  zone_id = aws_route53_zone.public.zone_id
  name    = "www.example.com"
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.site.domain_name
    zone_id                = aws_cloudfront_distribution.site.hosted_zone_id
    evaluate_target_health = false
  }
}
```

Why alias beats `CNAME` even where a `CNAME` is legal:

| | Alias | CNAME |
|---|---|---|
| **Allowed at the apex** | Yes | No |
| **Query cost** | Free when the target is an AWS resource | Billed as a standard query |
| **Extra lookup for the client** | No — Route 53 returns the addresses directly | Yes — the resolver must follow the chain |
| **Follows target changes** | Automatically, because it tracks the resource | Only as fast as the TTL you set |
| **Health checks** | `evaluate_target_health` can fail traffic away | Needs a separate health check |

The `alias.zone_id` is **not** your hosted zone's ID. It is the target's hosted zone ID: `aws_lb.app.zone_id`, `aws_cloudfront_distribution.site.hosted_zone_id`, or the constant `Z2FDTNDATAQYW2` for CloudFront. Mixing these up is the single most common Route 53 error. Set `evaluate_target_health = false` for CloudFront; it is not supported there.

## Delegation When the Domain Is Registered Elsewhere

Creating a hosted zone does **not** make the internet use it. The registrar still points at whatever name servers it was given. Delegation is a manual, one-time step unless your registrar has a Terraform provider.

```hcl
resource "aws_route53_zone" "public" {
  name = "example.com"
}

output "name_servers" {
  description = "Set these four name servers at your registrar, then wait for propagation."
  value       = aws_route53_zone.public.name_servers
}
```

```bash
terraform output -json name_servers
```

Copy those four values into the registrar's "custom name servers" field. Verify from outside AWS:

```bash
dig +short NS example.com @1.1.1.1
```

Until that returns the AWS name servers, **nothing in the zone resolves publicly** — and ACM DNS validation will never complete.

Two variants worth knowing:

- **Subdomain delegation.** If the parent zone stays elsewhere, you only delegate a subdomain: create an `NS` record for `aws.example.com` in the parent zone pointing at the four name servers of the AWS zone for `aws.example.com`. That is a normal `aws_route53_record` with `type = "NS"` if the parent is also in Route 53.
- **Domains registered in Route 53.** `aws_route53domains_registered_domain` lets Terraform manage the registrar side (name servers, contacts, transfer lock) for domains registered through Route 53 — but registration itself is a paid, non-reversible action, so the course does not use it.

## ACM Certificates with DNS Validation

This is the trickiest pattern in the lesson, and the one that most tutorials get wrong. Read it twice.

Requesting a certificate and getting a *usable* certificate are two different things. `aws_acm_certificate` creates a request in `PENDING_VALIDATION`. AWS then tells you, per domain name on the certificate, one `CNAME` record it wants to see in DNS. Only once every one of those records resolves does the certificate move to `ISSUED`.

```hcl
resource "aws_acm_certificate" "app" {
  domain_name       = "example.com"
  validation_method = "DNS"

  subject_alternative_names = [
    "www.example.com",
    "*.api.example.com",
  ]

  options {
    certificate_transparency_logging_preference = "ENABLED"
  }

  # ACM cannot change a certificate in place. Create the new one, let the
  # listener switch to it, then destroy the old one.
  lifecycle {
    create_before_destroy = true
  }

  tags = {
    ManagedBy = "terraform"
  }
}

# One validation record per distinct domain on the certificate.
resource "aws_route53_record" "app_validation" {
  for_each = {
    for option in aws_acm_certificate.app.domain_validation_options :
    option.domain_name => {
      name   = option.resource_record_name
      record = option.resource_record_value
      type   = option.resource_record_type
    }
  }

  zone_id         = aws_route53_zone.public.zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 60
  allow_overwrite = true
}

# Blocks until ACM reports ISSUED. Nothing downstream gets a half-ready cert.
resource "aws_acm_certificate_validation" "app" {
  certificate_arn         = aws_acm_certificate.app.arn
  validation_record_fqdns = [for record in aws_route53_record.app_validation : record.fqdn]
}
```

### Why the for_each is needed

`domain_validation_options` is a **set of objects**, one per distinct name on the certificate — three names here (`example.com`, `www.example.com`, `*.api.example.com`), so three objects. Four things force the `for_each`:

1. **You do not know how many there will be from the configuration alone.** The count comes from `domain_name` plus `subject_alternative_names`, and users of a module pass those in. One record resource cannot hold three different `CNAME` names.
2. **It is a set, not a list.** You cannot write `aws_acm_certificate.app.domain_validation_options[0]`. Sets have no index. The `for` expression projects the set into a map keyed by `domain_name`, which `for_each` accepts.
3. **`count` would be wrong even if it worked.** With `count`, adding a name to the middle of `subject_alternative_names` shifts every index, and Terraform destroys and recreates records that did not change. A map keyed by domain name keeps each record attached to its own name. This is the [refactoring-at-scale](../../06-advanced-language-ops/02-refactoring-at-scale/README.md) lesson's rule applied to DNS.
4. **Keys must be known at plan time.** `domain_name` comes straight from your configuration, so the map keys are known before apply even though the record *values* are not. Keying on `resource_record_name` instead would make the keys unknown and the plan would fail with `Invalid for_each argument`.

Two more traps:

- **Deduplication.** A certificate for `example.com` and `*.example.com` produces two entries with the *same* validation record. Keying by `domain_name` gives you two map entries that write the identical record — the second apply wins, and `allow_overwrite = true` is what stops it erroring. Some teams key by `resource_record_name` through a `distinct()` pass instead; keying by `domain_name` with `allow_overwrite` is simpler and is what the AWS provider docs show.
- **`allow_overwrite = true` is deliberate.** Renewal reuses the same record names, and so does any re-apply after a certificate is recreated.

### Why aws_acm_certificate_validation exists

It creates nothing in AWS. It is a synchronisation point: it polls ACM until the certificate is `ISSUED`, then exposes `certificate_arn`. Downstream resources should reference **the validation resource**, not the certificate:

```hcl
resource "aws_lb_listener" "https" {
  # Correct: waits for ISSUED.
  certificate_arn = aws_acm_certificate_validation.app.certificate_arn
  # Wrong: aws_acm_certificate.app.arn is available immediately, and the
  # listener creation fails with a certificate-not-found style error.
}
```

If the validation resource hangs for the full timeout, the cause is almost always one of: the zone is not delegated, you put the records in the wrong zone, or the registrar still points elsewhere. Check with `dig` before blaming Terraform.

## Certificates for CloudFront and the us-east-1 Rule

CloudFront is a global service, and it only reads certificates from **us-east-1**. An ALB, in contrast, needs a certificate **in its own region**. A stack with both needs two certificates, and therefore two provider configurations.

```hcl
provider "aws" {
  region = var.aws_region
}

# Alias used only for CloudFront certificates and WAF web ACLs.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

resource "aws_acm_certificate" "cdn" {
  provider = aws.us_east_1

  domain_name       = "www.example.com"
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_acm_certificate_validation" "cdn" {
  provider = aws.us_east_1

  certificate_arn         = aws_acm_certificate.cdn.arn
  validation_record_fqdns = [for record in aws_route53_record.cdn_validation : record.fqdn]
}
```

The Route 53 records themselves stay on the default provider: Route 53 is global, and hosted zones are not regional.

> **Module authors:** do not declare the `us_east_1` provider inside a reusable module. Declare `configuration_aliases` in the module's `required_providers` and let the caller pass it in. See [Module Design](../../06-advanced-language-ops/06-module-design/README.md).

```hcl
terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = "~> 6.0"
      configuration_aliases = [aws.us_east_1]
    }
  }
}
```

AWS provider 6.x also adds a `region` argument to most resources, so for a one-off cross-region resource you can write `region = "us-east-1"` instead of an alias. The alias is still clearer when several resources share the exception.

## HTTPS on an Application Load Balancer

The ALB from [Module 4](../../04-aws-deep-dive/05-load-balancing-autoscaling/README.md) listens on port 80 and forwards. Production wants the opposite: TLS on 443, and port 80 doing nothing but redirecting.

```hcl
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.app.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# Additional certificates on the same listener (SNI).
resource "aws_lb_listener_certificate" "extra" {
  listener_arn    = aws_lb_listener.https.arn
  certificate_arn = aws_acm_certificate_validation.marketing.certificate_arn
}
```

Notes:

- **`ssl_policy` is a named AWS policy, not a cipher list.** `ELBSecurityPolicy-TLS13-1-2-2021-06` is a good modern default. Policies whose names contain `TLS-1-0` or `TLS-1-1` allow protocol versions that fail most compliance baselines. The full list is in the [ELB security policy documentation](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/describe-ssl-policies.html).
- **`port` in the `redirect` block is a string**, and `"#{port}"`, `"#{host}"`, `"#{path}"` placeholders are available if you want to preserve parts of the original request.
- **`HTTP_301` is permanent.** Use `HTTP_302` while testing so browsers do not cache a redirect you may want to undo.
- **The certificate on the listener itself is the default certificate.** Every extra domain served by the same listener is attached with `aws_lb_listener_certificate` and selected by SNI.
- **Security group.** Opening 443 on the listener does nothing if the ALB security group only allows 80.

## CloudFront in Front of a Private S3 Bucket

The old pattern — an S3 bucket with website hosting and a public bucket policy — leaks your origin: anyone who learns the bucket name bypasses CloudFront, your WAF and your logging. The modern pattern keeps the bucket fully private and lets CloudFront sign its origin requests with SigV4 using an **Origin Access Control (OAC)**.

```hcl
resource "aws_cloudfront_origin_access_control" "site" {
  name                              = "site-oac"
  description                       = "OAC for the static site bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  default_root_object = "index.html"
  price_class         = "PriceClass_100"
  aliases             = ["www.example.com"]

  origin {
    origin_id                = "s3-site"
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  default_cache_behavior {
    target_origin_id       = "s3-site"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.cdn.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}
```

The bucket policy is what actually grants the access, and it must be scoped to **this** distribution:

```hcl
data "aws_iam_policy_document" "site" {
  statement {
    sid       = "AllowCloudFrontServicePrincipalReadOnly"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.site.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.site.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "site" {
  bucket = aws_s3_bucket.site.id
  policy = data.aws_iam_policy_document.site.json
}
```

Without the `AWS:SourceArn` condition the policy says "any CloudFront distribution in any AWS account may read this bucket" — a textbook confused-deputy hole. The condition is not optional.

### Things that bite

| Symptom | Cause |
|---------|-------|
| `403` from CloudFront on every object | Bucket policy missing, or the `AWS:SourceArn` does not match the distribution ARN |
| `403` only on directory URLs such as `/docs/` | `default_root_object` applies to `/` only; S3 has no index documents when accessed through the REST API. Use a CloudFront Function or a `custom_error_response` |
| Terraform reports a cycle | You referenced the bucket policy from the distribution. Only the policy should reference the distribution |
| Objects reachable directly over the S3 URL | You used the website endpoint (`bucket_website_endpoint`) instead of `bucket_regional_domain_name`, which forces a public bucket |
| `CNAMEAlreadyExists` | The alias in `aliases` is already attached to another distribution |

> **OAC replaced OAI.** Origin Access Identity (`aws_cloudfront_origin_access_identity`, used via `origin.s3_origin_config`) still works for existing distributions, but it does not support SSE-KMS origins, dynamic requests, or all regions. Use OAC for everything new. An OAI migration is a one-line swap in the `origin` block plus a bucket-policy rewrite.

## Cache Policies and Legacy forwarded_values

The `forwarded_values` block inside a cache behaviour is the original API: it mixed up two separate questions — what goes into the cache key, and what gets forwarded to the origin.

```hcl
# Legacy. Still accepted by the API, but deprecated by AWS.
default_cache_behavior {
  target_origin_id       = "s3-site"
  viewer_protocol_policy = "redirect-to-https"
  allowed_methods        = ["GET", "HEAD"]
  cached_methods         = ["GET", "HEAD"]
  min_ttl                = 0
  default_ttl            = 3600
  max_ttl                = 86400

  forwarded_values {
    query_string = false

    cookies {
      forward = "none"
    }
  }
}
```

The modern replacement splits them into three reusable policy objects:

| Policy | Answers |
|--------|---------|
| **Cache policy** (`cache_policy_id`) | What is part of the cache key, and what TTLs apply |
| **Origin request policy** (`origin_request_policy_id`) | What is forwarded to the origin *without* being part of the cache key |
| **Response headers policy** (`response_headers_policy_id`) | What CloudFront adds to responses (CORS, HSTS, security headers) |

AWS ships managed policies you can look up by name rather than hardcoding IDs:

```hcl
data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer" {
  name = "Managed-AllViewer"
}

data "aws_cloudfront_response_headers_policy" "security" {
  name = "Managed-SecurityHeadersPolicy"
}
```

Rules of thumb:

- Static assets behind a fingerprinted filename: `Managed-CachingOptimized`, long TTLs.
- An API or anything personalised: `Managed-CachingDisabled` plus `Managed-AllViewer`.
- Anything in between: a custom `aws_cloudfront_cache_policy` that puts *only* the headers, cookies and query strings that actually change the response into the cache key. Every extra element multiplies your cache keys and lowers the hit rate.

`forwarded_values` and `cache_policy_id` are mutually exclusive on a behaviour. Migrating is a drop-in swap, and the apply is an in-place update.

## Invalidations and Why Terraform Does Not Do Them

CloudFront caches at hundreds of edge locations. When you upload a new `index.html`, viewers keep getting the old one until its TTL expires — or until you invalidate.

```bash
aws cloudfront create-invalidation \
  --distribution-id "$(terraform output -raw distribution_id)" \
  --paths '/index.html' '/'
```

Terraform has no `aws_cloudfront_invalidation` resource, and that is correct, not an omission:

- **An invalidation is an event, not a state.** Terraform resources describe something that exists and can be read back. A finished invalidation has no ongoing existence to reconcile, so every plan would have to either recreate it or never do anything.
- **It is not idempotent in a useful way.** Running the same invalidation twice does real work twice — and AWS charges for paths beyond a monthly free allowance.
- **The trigger is a content deploy, not an infrastructure change.** Invalidation belongs in the pipeline step that uploads files.

The usual ways to handle it:

| Approach | When |
|----------|------|
| **Invalidate in CI after upload** (`aws cloudfront create-invalidation`) | The default. Simple, explicit, auditable |
| **Fingerprinted filenames** (`app.4f2c1a.js`) | Best. New content means a new URL, so nothing needs invalidating. Keep `index.html` on a short TTL |
| **Short `default_ttl` on HTML, long on assets** | Avoids invalidations entirely for small sites |
| **`null_resource` with `local-exec`** | Works, but drags shell-outs and credentials into `terraform apply`. Avoid in shared pipelines |

## If You Do Not Have a Domain

Everything above except the certificate work needs a registered domain. A hosted zone costs money per month, a domain registration costs money per year, and neither is refundable — so the course lab deliberately needs neither.

| What you want to practise | Without a domain |
|---------------------------|------------------|
| CloudFront, OAC, private origin, cache policies | **Do the lab.** The default `*.cloudfront.net` name comes with a free AWS certificate — set `viewer_certificate { cloudfront_default_certificate = true }` and omit `aliases` |
| ALB HTTPS listener | Point `certificate_arn` at any certificate you already have, or practise the redirect listener alone on port 80 |
| Route 53 record and alias syntax | `terraform plan` against a private hosted zone, or against a `.internal` zone you create and destroy — a private zone needs no registrar step |
| The ACM `for_each` validation pattern | `terraform test` with `mock_provider "aws" {}` — the plan graph is identical, and you can assert the record count |

If you do want a real domain, register one at any registrar, create the public zone with Terraform, and do the one-time name-server step by hand. Delete the hosted zone when you finish the module: zones bill monthly whether or not anything resolves.

## Hands-On: Private Bucket Behind CloudFront

👉 **[Lab: Static Site on CloudFront with OAC](../../labs/m07-static-site-cdn/README.md)**

You will create a fully private S3 bucket, put a CloudFront distribution in front of it with an Origin Access Control, scope the bucket policy to the distribution ARN, and confirm that the S3 URL returns `403` while the CloudFront URL serves the page. No domain and no ACM certificate are required: the lab uses the default `*.cloudfront.net` certificate.

## Best Practices

- **Reference `aws_acm_certificate_validation.<name>.certificate_arn`**, never the certificate's own ARN, anywhere a certificate is consumed.
- **Key the validation `for_each` on `domain_name`** and set `allow_overwrite = true`, so wildcard and apex names that share a record do not break the apply.
- **Put `create_before_destroy` on every ACM certificate.** Certificates cannot be modified in place and a listener cannot be left without one.
- **Use a `us_east_1` provider alias for CloudFront certificates**, and `configuration_aliases` when the code is a module.
- **Use alias records for every AWS target**, and double-check that `alias.zone_id` is the *target's* zone, not yours.
- **Never allow a public read policy on a CloudFront origin bucket.** OAC plus an `AWS:SourceArn` condition, with all four public-access blocks on.
- **Prefer cache policies to `forwarded_values`**, and keep the cache key as small as the application allows.
- **Invalidate from the pipeline, not from Terraform**, and prefer fingerprinted asset names so you rarely need to.
- **Output `name_servers`** from any public zone so the delegation step is discoverable instead of tribal knowledge.
- **Set a TTL you can live with.** A 300-second TTL on an alias target you are about to replace turns a five-minute change into a five-minute outage.

## Summary

- Route 53 hosted zones are public (internet-resolvable, needs registrar delegation) or private (VPC-only); a private zone for a name you also serve publicly shadows the whole domain inside that VPC
- Alias records are AWS-specific `A` records that work at the zone apex, cost nothing to query, and track their target; `alias.zone_id` is the target's zone ID
- Delegation is a manual registrar step — output `name_servers` and verify with `dig` before trusting anything downstream
- ACM DNS validation needs three resources: the certificate, a `for_each` over `domain_validation_options` creating one `CNAME` per name, and `aws_acm_certificate_validation` as the "wait until ISSUED" gate
- The `for_each` is required because the option set is sized by user input, is a set rather than a list, and must stay keyed by a plan-time-known value
- CloudFront certificates must live in us-east-1; use a provider alias (or `configuration_aliases` in a module) while leaving Route 53 on the default provider
- An HTTPS ALB listener needs `ssl_policy` and `certificate_arn`, with a separate port 80 listener whose default action is a `redirect`
- Origin Access Control replaced Origin Access Identity: the bucket stays private and the bucket policy allows `cloudfront.amazonaws.com` only when `AWS:SourceArn` matches the distribution
- Cache policies replaced `forwarded_values` and separate cache key from origin forwarding; managed policies are available through data sources
- Terraform does not invalidate caches because an invalidation is an event, not state — do it in CI, or make it unnecessary with fingerprinted filenames

## Next Steps

The edge is in code and the padlock is green. [Lesson 6: Observability as Code](../06-observability/README.md) covers the other half of running it: log retention, metric filters, alarms and dashboards, defined in the same repository as the infrastructure they watch.
