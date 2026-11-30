#!/usr/bin/env bash
# Prints each error in a saved Terraform/Terragrunt log with the lines that explain it
# (12-digit numbers redacted). For CI logs in this public repo.
#
#   scripts/terraform-errors.sh <log file>
set -euo pipefail

# Terraform puts an error's cause on the lines after "Error:"; Terragrunt prefixes each line
# with the stack's name.
sed -E 's/^.*terraform: //' "$1" | grep -A8 -E '^.?\s*Error:' \
  | grep -vE 'Encoded authorization failure message' | sed -E 's/[0-9]{12}/************/g'
