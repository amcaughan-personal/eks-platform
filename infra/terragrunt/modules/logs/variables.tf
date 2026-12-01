variable "clusters" {
  description = "Cluster names; each gets its control-plane log group."
  type        = list(string)
}

variable "retention_days" {
  description = "How long control-plane log entries are kept."
  type        = number
}
