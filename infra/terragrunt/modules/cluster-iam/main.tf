# The IAM roles each cluster runs with. They live in shared/, not with the cluster, so
# bringing a cluster up or down never creates or deletes IAM roles: whoever does that only
# needs to pass these existing roles to EKS and EC2.

locals {
  cluster_policies = ["AmazonEKSClusterPolicy"]
  node_policies = [
    "AmazonEKSWorkerNodePolicy",
    "AmazonEKS_CNI_Policy",
    "AmazonEC2ContainerRegistryPullOnly",
  ]

  cluster_attachments = { for pair in setproduct(var.clusters, local.cluster_policies) : join("/", pair) => { cluster = pair[0], policy = pair[1] } }
  node_attachments    = { for pair in setproduct(var.clusters, local.node_policies) : join("/", pair) => { cluster = pair[0], policy = pair[1] } }
}

data "aws_iam_policy_document" "cluster_assume" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "node_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# The control plane's role.
resource "aws_iam_role" "cluster" {
  for_each = toset(var.clusters)

  name               = "${var.name}-${each.key}-cluster"
  assume_role_policy = data.aws_iam_policy_document.cluster_assume.json
}

resource "aws_iam_role_policy_attachment" "cluster" {
  for_each = local.cluster_attachments

  role       = aws_iam_role.cluster[each.value.cluster].name
  policy_arn = "arn:aws:iam::aws:policy/${each.value.policy}"
}

# Every node's role: join the cluster, run the pod network, pull images.
resource "aws_iam_role" "node" {
  for_each = toset(var.clusters)

  name               = "${var.name}-${each.key}-node"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json
}

# The nodes' instance profile, for Karpenter's node class to launch with. Made here, not by
# Karpenter, so Karpenter never creates or deletes anything in IAM and taking a cluster down
# can't leave a profile behind.
resource "aws_iam_instance_profile" "node" {
  for_each = aws_iam_role.node

  name = each.value.name
  role = each.value.name
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = local.node_attachments

  role       = aws_iam_role.node[each.value.cluster].name
  policy_arn = "arn:aws:iam::aws:policy/${each.value.policy}"
}

# The EBS CSI driver's controller (an EKS add-on), through Pod Identity: it creates, attaches
# and deletes the volumes behind PersistentVolumeClaims (e.g. a tenant's Postgres). Named
# <name>-<cluster>-pod-* like every role the cluster's pods get, so the cluster-lifecycle role
# may pass it to Pod Identity; it trusts only that controller's service account.
data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "ebs_csi_assume" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = ["kube-system"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = ["ebs-csi-controller-sa"]
    }
  }
}

resource "aws_iam_role" "ebs_csi" {
  for_each = toset(var.clusters)

  name               = "${var.name}-${each.key}-pod-ebs-csi"
  assume_role_policy = data.aws_iam_policy_document.ebs_csi_assume.json
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  for_each = aws_iam_role.ebs_csi

  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}
