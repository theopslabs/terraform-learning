# Offline tests. Both providers are mocked, so no AWS credentials are needed
# and no API call is made. Every run uses `command = plan`.

mock_provider "aws" {}

mock_provider "random" {}

# Mocked computed attributes are only generated at apply time. These overrides
# make the three IDs and ARNs the assertions depend on known during plan
# (override_during = plan needs Terraform 1.11+).

override_resource {
  target          = aws_s3_bucket.site
  override_during = plan

  values = {
    arn = "arn:aws:s3:::tf-course-cdn-mock"
  }
}

override_resource {
  target          = aws_cloudfront_origin_access_control.site
  override_during = plan

  values = {
    id = "E1MOCKOAC00001"
  }
}

override_resource {
  target          = aws_cloudfront_distribution.site
  override_during = plan

  values = {
    arn = "arn:aws:cloudfront::111122223333:distribution/E1MOCKDIST0001"
  }
}

run "origin_bucket_is_private" {
  command = plan

  assert {
    condition     = aws_s3_bucket_public_access_block.site.block_public_acls
    error_message = "Public ACLs must be blocked on the origin bucket."
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.site.block_public_policy
    error_message = "Public bucket policies must be blocked on the origin bucket."
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.site.ignore_public_acls
    error_message = "Public ACLs must be ignored on the origin bucket."
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.site.restrict_public_buckets
    error_message = "Public bucket access must be restricted on the origin bucket."
  }
}

run "origin_access_control_is_configured" {
  command = plan

  assert {
    condition     = aws_cloudfront_origin_access_control.site.origin_access_control_origin_type == "s3"
    error_message = "The OAC must target an S3 origin."
  }

  assert {
    condition     = aws_cloudfront_origin_access_control.site.signing_behavior == "always"
    error_message = "The OAC must always sign origin requests."
  }

  assert {
    condition     = aws_cloudfront_origin_access_control.site.signing_protocol == "sigv4"
    error_message = "The OAC must sign with SigV4."
  }
}

run "distribution_uses_the_oac_and_the_default_certificate" {
  command = plan

  assert {
    condition     = one(aws_cloudfront_distribution.site.origin).origin_access_control_id == "E1MOCKOAC00001"
    error_message = "The single origin must be wired to the Origin Access Control."
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.site.origin).s3_origin_config) == 0
    error_message = "The legacy s3_origin_config (OAI) block must not be used."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.site.viewer_certificate).cloudfront_default_certificate
    error_message = "This lab must use the free default *.cloudfront.net certificate."
  }

  assert {
    condition     = aws_cloudfront_distribution.site.default_root_object == "index.html"
    error_message = "The default root object should be index.html."
  }
}

run "viewers_are_redirected_to_https" {
  command = plan

  assert {
    condition     = one(aws_cloudfront_distribution.site.default_cache_behavior).viewer_protocol_policy == "redirect-to-https"
    error_message = "Plain HTTP viewers should be redirected to HTTPS."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.site.default_cache_behavior).compress
    error_message = "Compression should be enabled for a static site."
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.site.default_cache_behavior).forwarded_values) == 0
    error_message = "Use a cache policy, not the legacy forwarded_values block."
  }
}

run "bucket_policy_is_scoped_to_the_distribution" {
  command = plan

  assert {
    condition     = can(jsondecode(aws_s3_bucket_policy.site.policy).Statement[0].Condition.StringEquals["AWS:SourceArn"])
    error_message = "The bucket policy must carry an AWS:SourceArn condition."
  }

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.site.policy).Statement[0].Principal.Service == "cloudfront.amazonaws.com"
    error_message = "The bucket policy must grant access to the CloudFront service principal only."
  }

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.site.policy).Statement[0].Action == "s3:GetObject"
    error_message = "CloudFront only needs s3:GetObject on the origin bucket."
  }
}

run "rejects_an_invalid_price_class" {
  command = plan

  variables {
    price_class = "PriceClass_50"
  }

  expect_failures = [var.price_class]
}
