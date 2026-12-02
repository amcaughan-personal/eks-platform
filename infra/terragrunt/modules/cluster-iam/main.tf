# The IAM roles each cluster runs with (cluster/, once per cluster). They live in shared/, not
# with the cluster, so bringing a cluster up or down never creates or deletes IAM roles: whoever
# does that only needs to pass these existing roles to EKS and EC2.

module "cluster" {
  source   = "./cluster"
  for_each = toset(var.clusters)

  name = "${var.name}-${each.key}"
}
