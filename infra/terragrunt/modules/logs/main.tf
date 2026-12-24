# Each cluster's control-plane log group, kept outside any one cluster. EKS writes
# control-plane logs to /aws/eks/<cluster>/cluster; creating that group here sets its
# retention, and nothing is left behind when a cluster is deleted. Tenants keep their own
# logs (demo-eks-data-pipelines' Airflow writes task logs to its own lake).

resource "aws_cloudwatch_log_group" "control_plane" {
  for_each = toset(var.clusters)

  name              = "/aws/eks/${each.key}/cluster"
  retention_in_days = var.retention_days
}

