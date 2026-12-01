output "cluster_role_arns" {
  value = { for cluster, role in aws_iam_role.cluster : cluster => role.arn }
}

output "node_role_arns" {
  value = { for cluster, role in aws_iam_role.node : cluster => role.arn }
}

output "ebs_csi_role_arns" {
  value = { for cluster, role in aws_iam_role.ebs_csi : cluster => role.arn }
}

output "node_instance_profile_names" {
  value = { for cluster, profile in aws_iam_instance_profile.node : cluster => profile.name }
}
