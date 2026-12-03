output "bucket_name" {
  description = "Name of the private origin bucket."
  value       = aws_s3_bucket.site.bucket
}

output "distribution_id" {
  description = "CloudFront distribution ID, used for invalidations."
  value       = aws_cloudfront_distribution.site.id
}

output "distribution_domain_name" {
  description = "Default *.cloudfront.net domain name of the distribution."
  value       = aws_cloudfront_distribution.site.domain_name
}

output "site_url" {
  description = "Open this in a browser once the distribution has deployed."
  value       = "https://${aws_cloudfront_distribution.site.domain_name}/"
}

output "invalidation_command" {
  description = "Run this after changing site content; Terraform does not invalidate caches."
  value       = "aws cloudfront create-invalidation --distribution-id ${aws_cloudfront_distribution.site.id} --paths '/*'"
}
