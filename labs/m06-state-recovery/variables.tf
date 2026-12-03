variable "app_name" {
  description = "Name written into the generated config file"
  type        = string
  default     = "state-lab"
}

variable "environment" {
  description = "Environment label stored in terraform_data and the config file"
  type        = string
  default     = "dev"
}
