#!/usr/bin/env bash
# Applies one Terragrunt stack, keeping Terraform's output in a file and printing only its
# summary, or on failure each error with the lines that explain it
# (scripts/terraform-errors.sh). For CI logs in this public repo.
#
#   scripts/apply-stack.sh <stack under infra/terragrunt/live>   e.g. clusters/main/eks
set -euo pipefail

stack="$1"
log="$(mktemp)"

if terragrunt apply -auto-approve -no-color --non-interactive \
    --working-dir "infra/terragrunt/live/$stack" > "$log" 2>&1; then
  grep -oE 'Apply complete.*' "$log"
  # The tenants stack's warning about missing roles, which Terraform wraps over several lines.
  missing="$(sed -E 's/^.*terraform: ?//' "$log" | sed -n '/^Not linked/,/^ *$/p' | tr '\n' ' ')"
  if [ -n "$missing" ]; then echo "::warning::$missing"; fi
else
  scripts/terraform-errors.sh "$log"
  exit 1
fi
