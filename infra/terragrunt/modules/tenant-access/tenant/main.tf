# One tenant's Pod Identity links: each of its service accounts to an IAM role from its own repo.

resource "aws_eks_pod_identity_association" "this" {
  for_each = { for service_account, role in var.pod_roles : service_account => role.arn if role.arn != null }

  cluster_name    = var.cluster_name
  namespace       = var.name
  service_account = each.key
  role_arn        = each.value
}
