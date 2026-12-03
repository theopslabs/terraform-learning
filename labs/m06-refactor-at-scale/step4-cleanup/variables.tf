variable "services" {
  description = "Services managed by the shared module call. worker now has its own module block."
  type        = list(string)
  default     = ["api", "web"]
}
