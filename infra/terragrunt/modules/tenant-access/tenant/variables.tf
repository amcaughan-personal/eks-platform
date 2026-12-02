variable "cluster_name" {
  type = string
}

variable "name" {
  description = "The tenant's name, which is also its namespace."
  type        = string
}

variable "pod_roles" {
  description = "Service account -> IAM role name."
  type        = map(string)

  validation {
    condition     = alltrue([for role in values(var.pod_roles) : startswith(role, "${var.name}-pod-")])
    error_message = "A tenant's pod roles must be named <tenant>-pod-<name>, so a tenant can only get its own repo's roles."
  }
}
