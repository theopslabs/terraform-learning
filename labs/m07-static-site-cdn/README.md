# Lab: Static Site on CloudFront with OAC

**Module:** 7 | **Lesson:** 5 | **Time:** 45–60 minutes | **Cost:** effectively $0, but destroy it

## Goal

Serve a web page from an S3 bucket that **nothing on the internet can read directly**. The bucket has all four public-access blocks on, no bucket ACLs, and no website hosting. A CloudFront distribution in front of it signs every origin request with an Origin Access Control, and a bucket policy allows exactly one principal — `cloudfront.amazonaws.com` — and only when `AWS:SourceArn` matches this distribution.

There is **no custom domain and no ACM certificate** in this lab. The distribution uses the free default `*.cloudfront.net` certificate, so you need no registered domain, no hosted zone and no delegation step.

Lesson: [Edge, DNS and Certificates](../../07-aws-professional/05-edge-and-dns/README.md)

## What you will learn

- How Origin Access Control (OAC) replaces the legacy Origin Access Identity (OAI)
- Why the origin must be `bucket_regional_domain_name`, not the website endpoint
- How to scope a bucket policy to one distribution with an `AWS:SourceArn` condition
- How a managed cache policy replaces the legacy `forwarded_values` block
- Why `custom_error_response` is what stops the origin leaking "exists / does not exist"
- Why Terraform does not invalidate CloudFront caches, and what to run instead
- How to test a CloudFront configuration offline with `mock_provider` and `override_resource`

## Before you start

- Terraform 1.11+ (`terraform version`)
- AWS credentials configured (`aws sts get-caller-identity`)
- A budget alarm set, as for every AWS lab in this course
- Patience: creating the distribution takes several minutes, and so does destroying it

## Cost

| Resource | Cost |
|----------|------|
| S3 storage for two small HTML files | A few kilobytes — far below one cent per month |
| S3 requests | A handful of `GET`s from CloudFront |
| CloudFront data transfer and requests | CloudFront has a **perpetual** free tier covering a modest monthly allowance of data transfer out and requests; a few browser refreshes stay inside it |
| CloudFront distribution itself | No hourly charge — you pay for traffic, not for existing |
| Invalidations | A monthly allowance of free invalidation paths; this lab stays inside it |

So the realistic cost of running this lab for an afternoon is **$0**. That is not a reason to leave it running: check the current [CloudFront pricing](https://aws.amazon.com/cloudfront/pricing/) and [S3 pricing](https://aws.amazon.com/s3/pricing/) pages for the numbers that apply to your account, and **destroy the stack when you are done** so a forgotten distribution cannot start serving (and billing for) traffic you did not expect.

## Files

| Path | Purpose |
|------|---------|
| `versions.tf` | Terraform and provider constraints (`aws`, `random`) and the provider block |
| `variables.tf` | Region, name prefix, price class, extra tags |
| `main.tf` | Private bucket, objects, OAC, distribution, scoped bucket policy |
| `outputs.tf` | Bucket name, distribution ID and domain, site URL, invalidation command |
| `site/index.html` | The page CloudFront serves |
| `site/error.html` | The page returned for 403 and 404 from the origin |
| `terraform.tfvars.example` | Sample inputs; copy to `terraform.tfvars` |
| `tests/cdn.tftest.hcl` | Six offline tests using `mock_provider` |

## How the pieces fit

```text
Browser
   |  https://d111111abcdef8.cloudfront.net/
   v
CloudFront distribution  ---- OAC (SigV4 signed origin request) ----+
   |  default_root_object = index.html                              |
   |  cache_policy_id = Managed-CachingOptimized                    v
   |                                            S3 bucket (fully private)
   |                                            policy: Allow cloudfront.amazonaws.com
   |                                                    when AWS:SourceArn = this distribution
   v
 403/404 from origin -> custom_error_response -> /error.html
```

Note the direction of the references: the **bucket policy** points at the distribution. Nothing in the distribution points at the bucket policy, which is what keeps the graph acyclic.

## Run it

```bash
cd labs/m07-static-site-cdn
cp terraform.tfvars.example terraform.tfvars
terraform init
terraform plan
terraform apply
```

The apply pauses for a long time on this line:

```text
aws_cloudfront_distribution.site: Still creating... [04m00s elapsed]
```

That is normal. CloudFront propagates the configuration to every edge location before reporting `Deployed`, which usually takes three to eight minutes. Do not cancel it; a half-created distribution is more work to clean up than a slow one.

## Expected output

```text
Apply complete! Resources: 10 added, 0 changed, 0 destroyed.

Outputs:

bucket_name = "tf-course-cdn-9f3a1c07"
distribution_domain_name = "d111111abcdef8.cloudfront.net"
distribution_id = "E1A2B3C4D5E6F7"
invalidation_command = "aws cloudfront create-invalidation --distribution-id E1A2B3C4D5E6F7 --paths '/*'"
site_url = "https://d111111abcdef8.cloudfront.net/"
```

## Verify it

Open the site URL in a browser, then prove the origin is private:

```bash
# Through CloudFront: 200 OK
curl -s -o /dev/null -w '%{http_code}\n' "$(terraform output -raw site_url)"

# Straight at S3: 403 Forbidden (change the region if you changed aws_region)
BUCKET="$(terraform output -raw bucket_name)"
curl -s -o /dev/null -w '%{http_code}\n' "https://${BUCKET}.s3.us-east-1.amazonaws.com/index.html"
```

```text
200
403
```

The `403` is the point of the lab. The object exists, CloudFront can read it, and an anonymous request cannot.

Check that the error page works too:

```bash
curl -s -o /dev/null -w '%{http_code}\n' "$(terraform output -raw site_url)no-such-page"
```

```text
404
```

Without `custom_error_response`, S3 would have answered `403` (because the OAC policy only grants `s3:GetObject` on objects that exist and the caller cannot list the bucket), telling an attacker the difference between "forbidden" and "absent".

## Run the tests

```bash
terraform test
```

```text
tests/cdn.tftest.hcl... in progress
  run "origin_bucket_is_private"... pass
  run "origin_access_control_is_configured"... pass
  run "distribution_uses_the_oac_and_the_default_certificate"... pass
  run "viewers_are_redirected_to_https"... pass
  run "bucket_policy_is_scoped_to_the_distribution"... pass
  run "rejects_an_invalid_price_class"... pass
tests/cdn.tftest.hcl... tearing down
tests/cdn.tftest.hcl... pass

Success! 6 passed, 0 failed.
```

Both providers are mocked, so the tests need no AWS credentials and make no API calls. Two details are worth reading in the test file:

- `mock_provider` only generates values for computed attributes at **apply** time. The three `override_resource` blocks with `override_during = plan` (Terraform 1.11+) give the bucket ARN, the OAC ID and the distribution ARN known values so that `command = plan` assertions can read them.
- The negative assertions matter as much as the positive ones: `length(...s3_origin_config) == 0` proves the legacy OAI block is not in use, and `length(...forwarded_values) == 0` proves the behaviour uses a cache policy.

## Break it

### 1. Remove the AWS:SourceArn condition

In `main.tf`, delete the `Condition` block from the bucket policy and apply. The site still works — and that is the problem. The policy now reads "any CloudFront distribution, in any AWS account, may read this bucket": a confused-deputy hole. Put it back.

### 2. Point the origin at the wrong ARN

Change the condition value to a made-up distribution ARN:

```hcl
"AWS:SourceArn" = "arn:aws:cloudfront::111122223333:distribution/EXXXXXXXXXXXXX"
```

Apply, then reload the site. Every request now returns the custom error page, because CloudFront's signed request no longer satisfies the condition. This is exactly what a mistyped ARN looks like in production.

### 3. Change the page without invalidating

```bash
sed -i 's/Served by CloudFront/Served by CloudFront v2/' site/index.html
terraform apply
curl -s "$(terraform output -raw site_url)" | grep '<h1>'
```

`terraform apply` updates the object in S3 (the `etag` changed), but the edge cache still holds the old body, so you probably still see the old heading. Now run the invalidation Terraform printed for you:

```bash
eval "$(terraform output -raw invalidation_command)"
```

Wait a few seconds and curl again. This is why cache invalidation lives in the deploy pipeline rather than in `terraform apply`.

### 4. Switch the cache behaviour to the legacy block

Replace `cache_policy_id` with a `forwarded_values` block and run `terraform plan`. It is accepted, which is why so much old Terraform code still uses it — but `terraform test` now fails on `viewers_are_redirected_to_https`, because the test asserts the legacy block is absent. Revert.

## Cleanup

```bash
terraform destroy
```

Destroy is slow for the same reason create is: CloudFront must disable the distribution and wait for it to finish deploying before it can be deleted. Expect several minutes, and a long `Still destroying...` on `aws_cloudfront_distribution.site`.

```bash
terraform state list   # should print nothing
rm -f terraform.tfvars
```

The bucket has `force_destroy = true` so the two objects do not block the delete. In real code, leave `force_destroy` unset on anything that holds data you care about.

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `BucketAlreadyExists` | Bucket names are globally unique. The `random_id` suffix normally prevents this; re-run `terraform apply` to get a new suffix, or change `project_name` |
| `AccessDenied` from CloudFront on every request | The bucket policy did not apply, or the `AWS:SourceArn` does not match. Check `terraform state show aws_s3_bucket_policy.site` |
| Distribution stuck in `InProgress` for more than 15 minutes | Check the CloudFront console; an apply interrupted mid-create may need the distribution disabled by hand before Terraform can continue |
| `terraform destroy` fails with `DistributionNotDisabled` | Re-run `terraform destroy`; the provider disables and then deletes, and a timeout between the two steps is retryable |
| Old content still served after an apply | Expected. Invalidate, or use fingerprinted filenames |
| `terraform test` fails with `Unknown condition value` | An assertion reads a computed attribute that has no `override_resource`. Add one with `override_during = plan` |
| `curl` to the S3 URL returns `NoSuchBucket` rather than `403` | You used the wrong region in the host name; the bucket lives in `var.aws_region` |

## Next

Continue to [Lesson 6: Observability as Code](../../07-aws-professional/06-observability/README.md).
