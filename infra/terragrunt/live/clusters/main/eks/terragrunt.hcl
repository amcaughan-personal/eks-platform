include "root" {
  path = find_in_parent_folders("root.hcl")
}

include "cluster" {
  path   = find_in_parent_folders("cluster.hcl")
  expose = true
}

locals {
  platform = read_terragrunt_config(find_in_parent_folders("platform.hcl")).locals
  cluster  = include.cluster.locals
}

terraform {
  source = "tfr:///terraform-aws-modules/eks/aws?version=21.30.2"
}

dependency "network" {
  config_path = "../../../shared/network"

  mock_outputs = {
    vpc_id         = "vpc-00000000"
    public_subnets = ["subnet-00000000", "subnet-11111111", "subnet-22222222"]
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan", "providers", "show"]
}

dependency "iam" {
  config_path = "../../../shared/iam"

  mock_outputs = {
    cluster_role_arns   = { main = "arn:aws:iam::000000000000:role/mock-cluster" }
    node_role_arns      = { main = "arn:aws:iam::000000000000:role/mock-node" }
    ebs_csi_role_arns   = { main = "arn:aws:iam::000000000000:role/mock-pod-ebs-csi" }
    sso_admin_role_arns = ["arn:aws:iam::000000000000:role/mock-sso-admin"]
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan", "providers", "show"]
}

# The control-plane log group already exists (shared/logs creates it).
dependencies {
  paths = ["../../../shared/logs"]
}

# The control plane, one system node group and the core add-ons. Platform pods run on the
# system node; Karpenter adds nodes for everything else.
inputs = {
  name               = local.cluster.name
  kubernetes_version = local.cluster.kubernetes_version

  # At the end of a version's standard support, upgrade rather than move to extended support
  # (six times the control plane's hourly price).
  upgrade_policy = { support_type = "STANDARD" }

  vpc_id     = dependency.network.outputs.vpc_id
  subnet_ids = dependency.network.outputs.public_subnets

  # CI runners and laptops reach the API over the internet; nodes reach it privately.
  endpoint_public_access  = true
  endpoint_private_access = true

  # Admin access for the roles in cluster.hcl and the SSO administrator, whoever created the cluster.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false
  access_entries = {
    for arn in concat(
      [for role in local.cluster.admins : "arn:aws:iam::${get_aws_account_id()}:role/${role}"],
      dependency.iam.outputs.sso_admin_role_arns,
      ) : basename(arn) => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  # Pods get AWS access through EKS Pod Identity, so no IAM OIDC provider (IRSA).
  enable_irsa = false

  create_iam_role = false
  iam_role_arn    = dependency.iam.outputs.cluster_role_arns[local.cluster.name]

  create_cloudwatch_log_group = false
  enabled_log_types           = ["audit", "authenticator"]

  # Secrets are encrypted with the AWS-managed key: a customer key costs money each time a
  # cluster is created and takes at least a week to delete.
  create_kms_key    = false
  encryption_config = null

  addons = {
    vpc-cni = {
      before_compute = true
      # Enforce NetworkPolicies (tenants accept traffic only from their own namespace).
      configuration_values = jsonencode({ enableNetworkPolicy = "true" })
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    kube-proxy = {}
    # Platform pods run on the system node (see eks_managed_node_groups). Both add-ons already
    # tolerate its taint.
    coredns = {
      configuration_values = jsonencode({ nodeSelector = { "node-role" = "system" } })
    }
    # Volumes for PersistentVolumeClaims (the default StorageClass is gp3, in gitops/).
    aws-ebs-csi-driver = {
      configuration_values = jsonencode({ controller = { nodeSelector = { "node-role" = "system" } } })
      pod_identity_association = [{
        role_arn        = dependency.iam.outputs.ebs_csi_role_arns[local.cluster.name]
        service_account = "ebs-csi-controller-sa"
      }]
    }
  }

  # How Karpenter finds the security group for the nodes it launches.
  node_security_group_tags = {
    "karpenter.sh/discovery" = local.cluster.name
  }

  # Pods talk to pods on other nodes on any port and protocol (the module's defaults open only
  # TCP 1025-65535 and DNS, which dropped a tenant's UDP metrics). Tenants' NetworkPolicies
  # decide which pods may.
  node_security_group_additional_rules = {
    ingress_self_all = {
      description = "Node to node, all traffic"
      type        = "ingress"
      protocol    = "-1"
      from_port   = 0
      to_port     = 0
      self        = true
    }
  }

  # The system node: on-demand, so the platform (Argo CD, Karpenter, monitoring, CoreDNS, the
  # Postgres operator) isn't restarted by spot interruptions or consolidation. Platform pods
  # select it by label; the taint keeps tenants off it, so they can't crowd out Karpenter.
  # t4g.large: the platform needs about 25 pods and 3 GiB (a medium holds 17 pods).
  eks_managed_node_groups = {
    system = {
      ami_type       = "AL2023_ARM_64_STANDARD"
      instance_types = ["t4g.large"]

      min_size     = 1
      max_size     = 2
      desired_size = 1

      create_iam_role = false
      iam_role_arn    = dependency.iam.outputs.node_role_arns[local.cluster.name]

      labels = {
        "node-role" = "system"
      }
      taints = {
        critical_addons_only = {
          key    = "CriticalAddonsOnly"
          value  = "true"
          effect = "NO_SCHEDULE"
        }
      }
    }
  }
}
