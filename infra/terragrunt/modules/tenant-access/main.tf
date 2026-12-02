# Links each tenant's service accounts to its IAM roles through EKS Pod Identity (tenant/, once
# per tenant). The roles live in the tenant's own repo (named <tenant>-pod-<name>, with that
# repo's permissions boundary); the service accounts come from the tenant chart (gitops/tenant).

module "tenant" {
  source   = "./tenant"
  for_each = var.tenants

  cluster_name = var.cluster_name
  name         = each.key
  pod_roles    = each.value
}
