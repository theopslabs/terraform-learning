variable "service_name" {
  description = "Short name of the service. Used in the generated file name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.service_name))
    error_message = "service_name must be 3-21 characters, start with a lowercase letter, and contain only lowercase letters, digits, or hyphens. Got: \"${var.service_name}\"."
  }
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod. Got: \"${var.environment}\"."
  }
}

variable "replicas" {
  description = "Number of service replicas"
  type        = number
  default     = 1

  validation {
    condition     = var.replicas >= 1 && floor(var.replicas) == var.replicas
    error_message = "replicas must be a whole number of at least 1."
  }

  # Cross-variable validation (Terraform 1.9+): this rule reads var.environment.
  validation {
    condition     = var.environment != "prod" || var.replicas >= 2
    error_message = "prod needs at least 2 replicas for high availability. Got ${var.replicas}."
  }
}

variable "enable_tls" {
  description = "Serve traffic over TLS"
  type        = bool
  default     = false

  validation {
    condition     = var.environment != "prod" || var.enable_tls
    error_message = "enable_tls must be true when environment is \"prod\"."
  }
}

variable "port_range" {
  description = "Range the service port is picked from"
  type = object({
    min = number
    max = number
  })
  default = {
    min = 8000
    max = 8999
  }

  validation {
    condition     = var.port_range.min >= 1024 && var.port_range.max <= 65535
    error_message = "port_range must stay within the unprivileged range 1024-65535."
  }

  validation {
    condition     = var.port_range.min < var.port_range.max
    error_message = "port_range.min (${var.port_range.min}) must be lower than port_range.max (${var.port_range.max})."
  }
}

variable "reserved_ports" {
  description = "Ports already used by other services. The generated port must not be one of these."
  type        = list(number)
  default     = [8080, 8443]
}

variable "platform_config_file" {
  description = "JSON file published by the platform team with limits every service must respect"
  type        = string
  default     = "config/platform.json"
}

variable "certificate_status_file" {
  description = "JSON file that reports the current TLS certificate expiry (simulates an external system)"
  type        = string
  default     = "config/certificate.json"
}
