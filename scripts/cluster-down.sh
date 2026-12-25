#!/usr/bin/env bash
# Takes a cluster down and checks nothing is left behind. Run from the repo root in the dev
# container. Safe to rerun: each step finds nothing left to do on a second run.
#
#   scripts/cluster-down.sh [cluster]    (default: main)
#
# The cluster is disposable: everything inside it (tenants' workloads, namespaces, hooks,
# finalizers) goes with the control plane, so nothing here waits on Kubernetes or Argo CD
# deleting things gracefully, which any tenant's resources could block. What needs cleaning up
# are the AWS resources created outside Terraform, all tagged as the cluster's, and the AWS API
# finds those whatever state the cluster is in.
#
# 1. Quiesce (best effort, if the cluster answers): stop Argo CD's controllers, so nothing is
#    re-synced, recreated or hook-run while things go, and Karpenter, so it launches nothing.
# 2. Terminate Karpenter's instances by tag, and wait for them: that frees their network
#    interfaces and detaches their volumes. Terraform never knew about them.
# 3. Forget the in-cluster Helm releases (Argo CD, its root app, Karpenter) in Terraform's
#    state: they go with the cluster, and uninstalling them is what can hang. The next
#    cluster-up installs them fresh.
# 4. Destroy the cluster's Terraform stacks: Pod Identity links, then the EKS cluster and its
#    system nodes.
# 5. Sweep: delete what's still tagged as the cluster's (volumes, detached network interfaces,
#    launch templates), until nothing is left or 10 minutes pass. Fails, listing them, if
#    anything remains.
set -euo pipefail

cluster="${1:-main}"
region="us-east-2"
live="infra/terragrunt/live"
export AWS_REGION="$region"

step() { echo "Step $1"; }

# 1. Quiesce -----------------------------------------------------------------------------------
step "1: stopping Argo CD's controllers and Karpenter"
if aws eks describe-cluster --name "$cluster" >/dev/null 2>&1 \
  && aws eks update-kubeconfig --name "$cluster" --region "$region" >/dev/null 2>&1 \
  && kubectl get --raw /readyz --request-timeout=20s >/dev/null 2>&1; then
  kubectl -n argocd scale statefulset/argocd-application-controller --replicas=0 --timeout=60s || true
  kubectl -n argocd scale deployment/argocd-applicationset-controller --replicas=0 --timeout=60s || true
  kubectl -n kube-system scale deployment/karpenter --replicas=0 --timeout=60s || true
else
  echo "  the cluster doesn't answer (or is gone); nothing to stop"
fi

# 2. Karpenter's instances ---------------------------------------------------------------------
step "2: terminating Karpenter's instances"
karpenter_instances() {
  aws ec2 describe-instances \
    --filters "Name=tag:Cluster,Values=$cluster" "Name=tag-key,Values=karpenter.sh/nodepool" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text
}
instances="$(karpenter_instances)"
if [ -n "$instances" ]; then
  echo "  terminating $instances"
  # shellcheck disable=SC2086 # a list of IDs
  aws ec2 terminate-instances --instance-ids $instances >/dev/null
  # shellcheck disable=SC2086
  aws ec2 wait instance-terminated --instance-ids $instances
fi

# 3. In-cluster Helm releases ------------------------------------------------------------------
step "3: forgetting the in-cluster Helm releases"
forget() {
  local stack="$1"; shift
  local in_state
  in_state="$(terragrunt run --non-interactive --working-dir "$live/clusters/$cluster/$stack" -- state list 2>/dev/null || true)"
  for address in "$@"; do
    if grep -qx "$address" <<< "$in_state"; then
      terragrunt run --non-interactive --working-dir "$live/clusters/$cluster/$stack" -- state rm "$address" >/dev/null
      echo "  forgot $stack/$address"
    fi
  done
}
forget bootstrap helm_release.root helm_release.argocd
forget karpenter helm_release.karpenter

# 4. Terraform ---------------------------------------------------------------------------------
step "4: destroying the cluster's stacks"
terragrunt run --all --non-interactive --working-dir "$live/clusters/$cluster" -- destroy -auto-approve -no-color

# 5. Sweep -------------------------------------------------------------------------------------
step "5: deleting what's left, then checking"
sweep() {
  local ids
  ids="$(aws ec2 describe-volumes --filters "Name=tag:Cluster,Values=$cluster" "Name=status,Values=available" \
    --query 'Volumes[].VolumeId' --output text)"
  for id in $ids; do echo "  deleting volume $id"; aws ec2 delete-volume --volume-id "$id" || true; done
  ids="$(aws ec2 describe-network-interfaces \
    --filters "Name=tag:cluster.k8s.amazonaws.com/name,Values=$cluster" "Name=status,Values=available" \
    --query 'NetworkInterfaces[].NetworkInterfaceId' --output text)"
  for id in $ids; do echo "  deleting network interface $id"; aws ec2 delete-network-interface --network-interface-id "$id" || true; done
  ids="$(aws ec2 describe-launch-templates --filters "Name=tag:karpenter.k8s.aws/cluster,Values=$cluster" \
    --query 'LaunchTemplates[].LaunchTemplateId' --output text)"
  for id in $ids; do echo "  deleting launch template $id"; aws ec2 delete-launch-template --launch-template-id "$id" >/dev/null || true; done
}

# Load balancers aren't tagged as the cluster's, so look in the platform's VPC (shared/network):
# the account has other projects' too.
vpc="$(aws ec2 describe-vpcs --filters "Name=tag:Name,Values=eks-platform" --query 'Vpcs[0].VpcId' --output text)"

leftovers() {
  local found=0
  check() {
    if [ "$2" != "0" ]; then echo "  LEFT BEHIND: $2 $1"; found=1; fi
  }
  check "EKS cluster" "$(aws eks list-clusters --query "length(clusters[?@=='$cluster'])")"
  check "EC2 instances" "$(aws ec2 describe-instances --filters "Name=tag:Cluster,Values=$cluster" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'length(Reservations[].Instances[])')"
  check "EC2 instances (EKS-tagged)" "$(aws ec2 describe-instances --filters "Name=tag:eks:cluster-name,Values=$cluster" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'length(Reservations[].Instances[])')"
  check "EBS volumes" "$(aws ec2 describe-volumes --filters "Name=tag:Cluster,Values=$cluster" --query 'length(Volumes)')"
  check "EBS volumes (Kubernetes-created)" "$(aws ec2 describe-volumes --filters "Name=tag-key,Values=kubernetes.io/cluster/$cluster" --query 'length(Volumes)')"
  check "launch templates" "$(aws ec2 describe-launch-templates --filters "Name=tag:karpenter.k8s.aws/cluster,Values=$cluster" --query 'length(LaunchTemplates)')"
  check "security groups" "$(aws ec2 describe-security-groups --filters "Name=tag:Cluster,Values=$cluster" --query 'length(SecurityGroups)')"
  check "network interfaces" "$(aws ec2 describe-network-interfaces --filters "Name=tag:cluster.k8s.amazonaws.com/name,Values=$cluster" --query 'length(NetworkInterfaces)')"
  check "classic load balancers" "$(aws elb describe-load-balancers --query "length(LoadBalancerDescriptions[?VPCId=='$vpc'])")"
  check "load balancers" "$(aws elbv2 describe-load-balancers --query "length(LoadBalancers[?VpcId=='$vpc'])")"
  check "instance profiles made by Karpenter" "$(aws iam list-instance-profiles --query "length(InstanceProfiles[?starts_with(InstanceProfileName, '${cluster}_')])")"
  return "$found"
}

for _ in $(seq 1 20); do
  sweep
  if leftovers > /dev/null; then
    echo "Cluster $cluster is down. Nothing left behind."
    exit 0
  fi
  sleep 30
done
leftovers || true
echo "Cluster $cluster is down, but the resources above were left behind."
exit 1
