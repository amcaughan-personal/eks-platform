# The IAM roles each cluster runs with (cluster/, once per cluster). They live in shared/, not
# with the cluster, so bringing a cluster up or down never creates or deletes IAM roles: whoever
# does that only needs to pass these existing roles to EKS and EC2.

# The administrator role people sign in to this account with (IAM Identity Center). AWS ends its
# name with a random suffix, different in every account, so it's looked up.
data "aws_iam_roles" "sso_admin" {
  path_prefix = "/aws-reserved/sso.amazonaws.com/"
  name_regex  = "^AWSReservedSSO_AdministratorAccess_"
}

module "cluster" {
  source   = "./cluster"
  for_each = toset(var.clusters)

  name = "${var.name}-${each.key}"
}
