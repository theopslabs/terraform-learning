variable "services" {
  description = "Services that get a config file"
  type        = list(string)
  default     = ["api", "web", "worker"]
}
