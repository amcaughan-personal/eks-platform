output "cluster_role_arns" {
  value = { for cluster, m in module.cluster : cluster => m.cluster_role_arn }
}

output "node_role_arns" {
  value = { for cluster, m in module.cluster : cluster => m.node_role_arn }
}

output "ebs_csi_role_arns" {
  value = { for cluster, m in module.cluster : cluster => m.ebs_csi_role_arn }
}

output "node_instance_profile_names" {
  value = { for cluster, m in module.cluster : cluster => m.node_instance_profile_name }
}

output "sso_admin_role_arns" {
  value = sort(data.aws_iam_roles.sso_admin.arns)
}
