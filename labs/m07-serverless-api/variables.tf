variable "aws_region" {
  description = "AWS region for every resource in this lab."
  type        = string
  default     = "eu-west-1"
}

variable "project_name" {
  description = "Prefix for resource names. Must be lowercase letters, digits and hyphens."
  type        = string
  default     = "tf-course-items"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.project_name))
    error_message = "project_name must be 3-31 characters of lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "lambda_runtime" {
  description = "Lambda managed runtime identifier."
  type        = string
  default     = "python3.13"

  validation {
    condition     = startswith(var.lambda_runtime, "python3.")
    error_message = "This lab's handler is Python, so lambda_runtime must be a python3.x runtime."
  }
}

variable "lambda_architecture" {
  description = "Instruction set for the function. arm64 (Graviton) is cheaper per GB-second."
  type        = string
  default     = "arm64"

  validation {
    condition     = contains(["arm64", "x86_64"], var.lambda_architecture)
    error_message = "lambda_architecture must be either arm64 or x86_64."
  }
}

variable "lambda_memory_size" {
  description = "Memory in MB. Lambda allocates CPU proportionally to this value."
  type        = number
  default     = 256

  validation {
    condition     = var.lambda_memory_size >= 128 && var.lambda_memory_size <= 10240
    error_message = "lambda_memory_size must be between 128 and 10240 MB."
  }
}

variable "lambda_timeout" {
  description = "Function timeout in seconds. Kept low so a bug cannot burn free-tier seconds."
  type        = number
  default     = 10

  validation {
    condition     = var.lambda_timeout >= 1 && var.lambda_timeout <= 900
    error_message = "lambda_timeout must be between 1 and 900 seconds."
  }
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention. Never leave this unset in real life."
  type        = number
  default     = 7

  validation {
    condition = contains(
      [1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_days
    )
    error_message = "log_retention_days must be one of the retention values CloudWatch Logs accepts."
  }
}

variable "log_level" {
  description = "Log level passed to the handler through an environment variable."
  type        = string
  default     = "INFO"

  validation {
    condition     = contains(["DEBUG", "INFO", "WARNING", "ERROR"], var.log_level)
    error_message = "log_level must be one of DEBUG, INFO, WARNING, ERROR."
  }
}

variable "item_ttl_seconds" {
  description = "How long a stored item lives before DynamoDB expires it."
  type        = number
  default     = 86400

  validation {
    condition     = var.item_ttl_seconds >= 60
    error_message = "item_ttl_seconds must be at least 60."
  }
}
