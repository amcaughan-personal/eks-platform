# Links each tenant's service accounts to its IAM roles through EKS Pod Identity (tenant/, once
# per tenant). The roles live in the tenant's own repo (named <tenant>-pod-<name>, with that
# repo's permissions boundary); the service accounts come from the tenant chart (gitops/tenant).
#
# The platform doesn't depend on its tenants: a role that doesn't exist (yet, or any more) is a
# warning, and only its link is left out. Looking each role up by name would fail instead, and
# stop a cluster from coming up or, worse, from being destroyed.

data "aws_iam_roles" "pod" {
  name_regex = "-pod-"
}

locals {
  pod_role_arns = { for arn in data.aws_iam_roles.pod.arns : basename(arn) => arn }
  missing_roles = sort([
    for role in flatten([for pod_roles in values(var.tenants) : values(pod_roles)]) :
    role if !contains(keys(local.pod_role_arns), role)
  ])
}

check "pod_roles_exist" {
  assert {
    condition     = length(local.missing_roles) == 0
    error_message = "Not linked, because these tenant roles don't exist: ${join(", ", local.missing_roles)}"
  }
}

module "tenant" {
  source   = "./tenant"
  for_each = var.tenants

  cluster_name = var.cluster_name
  name         = each.key

  pod_roles = {
    for service_account, role in each.value : service_account => {
      name = role
      arn  = lookup(local.pod_role_arns, role, null)
    }
  }
}
