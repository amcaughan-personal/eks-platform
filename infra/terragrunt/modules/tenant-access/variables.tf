variable "cluster_name" {
  type = string
}

variable "tenants" {
  description = "Each tenant's pod roles (service account -> IAM role name), from gitops/tenants/<name>/values.yaml."
  type        = map(map(string))
}
