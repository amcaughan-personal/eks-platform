output "control_plane_log_groups" {
  description = "Control-plane log group per cluster."
  value       = { for cluster, group in aws_cloudwatch_log_group.control_plane : cluster => group.name }
}
