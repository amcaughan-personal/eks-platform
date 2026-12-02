# One tenant's Pod Identity links: each of its service accounts to an IAM role from its own repo.

data "aws_iam_role" "pod" {
  for_each = var.pod_roles
  name     = each.value
}

resource "aws_eks_pod_identity_association" "this" {
  for_each = var.pod_roles

  cluster_name    = var.cluster_name
  namespace       = var.name
  service_account = each.key
  role_arn        = data.aws_iam_role.pod[each.key].arn
}
