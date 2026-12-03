variable "aws_region" {
  description = "Region for the S3 origin bucket. CloudFront itself is global."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Name prefix for every resource in this lab."
  type        = string
  default     = "tf-course-cdn"

  validation {
    condition     = can(regex("^[a-z0-9-]{3,32}$", var.project_name))
    error_message = "project_name must be 3-32 characters of lowercase letters, digits, or hyphens."
  }
}

variable "price_class" {
  description = "CloudFront price class. PriceClass_100 (US, Canada, Europe) is the cheapest."
  type        = string
  default     = "PriceClass_100"

  validation {
    condition     = contains(["PriceClass_100", "PriceClass_200", "PriceClass_All"], var.price_class)
    error_message = "price_class must be PriceClass_100, PriceClass_200, or PriceClass_All."
  }
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
