include "root" {
  path = find_in_parent_folders("root.hcl")
}

locals {
  platform = read_terragrunt_config(find_in_parent_folders("platform.hcl")).locals
}

terraform {
  source = "${get_repo_root()}/infra/terragrunt/modules/logs"
}

inputs = {
  clusters       = local.platform.clusters
  retention_days = 30
}
