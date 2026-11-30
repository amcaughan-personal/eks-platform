#!/usr/bin/env bash
# Signs in to public ECR (public.ecr.aws), where Karpenter's Helm chart is: GitHub's runners
# get throttled pulling it anonymously. Terraform's Helm provider uses Helm's registry sign-in,
# so this signs Helm in. Needs Helm, and an AWS role allowed sts:GetServiceBearerToken for
# ecr-public. Used by PR plans (before_plan), cluster-up and cluster-down.
set -euo pipefail

aws ecr-public get-login-password --region us-east-1 \
  | helm registry login --username AWS --password-stdin public.ecr.aws
