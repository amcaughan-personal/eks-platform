# Argo CD (gitops/argocd), and the one Application it starts from: gitops/root, which points it at
# gitops/clusters/<cluster>/. Everything else on the cluster comes from there. The same
# chart and values run on the local kind cluster (scripts/local-cluster.sh).

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

resource "helm_release" "argocd" {
  name              = "argocd"
  namespace         = "argocd"
  create_namespace  = true
  chart             = "${var.gitops_dir}/argocd"
  dependency_update = true

  # Installed once: from then on Argo CD manages itself (gitops/addons/argocd), so Terraform
  # leaves later changes to it.
  lifecycle {
    ignore_changes = all
  }
}

resource "helm_release" "root" {
  name      = "root"
  namespace = "argocd"
  chart     = "${var.gitops_dir}/root"

  set = [
    { name = "cluster", value = var.cluster_name },
    { name = "revision", value = var.revision },
    { name = "accountId", value = data.aws_caller_identity.current.account_id },
    { name = "region", value = data.aws_region.current.region },
  ]

  depends_on = [helm_release.argocd]
}
