#!/usr/bin/env bash
# A local Kubernetes cluster (kind, in Docker) running Argo CD, for working on gitops/
# without EKS. Argo CD syncs gitops/clusters/local/ from GitHub, so push the branch first.
# Run from the repo root in the dev container, with the host's Docker socket (see README).
#
#   scripts/local-cluster.sh up [branch]   (default: the current branch)
#   scripts/local-cluster.sh credentials <namespace> [service account]   (default: tasks)
#   scripts/local-cluster.sh down
#
# kind has no EKS Pod Identity, and its nodes can't pull from ECR. `credentials` stands in for
# both, for one service account: your AWS session's short-lived credentials as the Secret
# aws-credentials (for pods to load with envFrom, optional: true), and an ECR pull secret on
# the service account. They expire with your session (ECR's after 12 hours); run it again.
set -euo pipefail

name="eks-platform-local"

case "${1:-}" in
  up)
    branch="${2:-$(git rev-parse --abbrev-ref HEAD)}"
    kind get clusters 2>/dev/null | grep -qx "$name" || kind create cluster --name "$name" --config scripts/kind.yaml --wait 2m
    kubectl config use-context "kind-$name" >/dev/null

    helm dependency update gitops/argocd >/dev/null
    helm upgrade --install argocd gitops/argocd \
      --namespace argocd --create-namespace --wait --timeout 5m

    # Tenants learn where they run from these (gitops/root); blank without an AWS session.
    account="$(aws sts get-caller-identity --query Account --output text 2>/dev/null || true)"
    helm upgrade --install root gitops/root --namespace argocd \
      --set cluster=local --set revision="$branch" --set-string accountId="$account"

    echo "Argo CD is syncing gitops/clusters/local/ from branch $branch."
    echo "UI: kubectl -n argocd port-forward svc/argocd-server 8080:80, then http://localhost:8080"
    echo "    (user admin, password: kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
    ;;
  credentials)
    namespace="${2:?usage: $0 credentials <namespace> [service account]}"
    service_account="${3:-tasks}"
    kubectl config use-context "kind-$name" >/dev/null
    region="us-east-2"
    registry="$(aws sts get-caller-identity --query Account --output text).dkr.ecr.$region.amazonaws.com"

    eval "$(aws configure export-credentials --format env)"
    kubectl -n "$namespace" create secret generic aws-credentials --dry-run=client -o yaml \
      --from-literal=AWS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" \
      --from-literal=AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" \
      --from-literal=AWS_SESSION_TOKEN="$AWS_SESSION_TOKEN" | kubectl apply -f - >/dev/null
    kubectl -n "$namespace" create secret docker-registry ecr-pull --dry-run=client -o yaml \
      --docker-server="$registry" --docker-username=AWS \
      --docker-password="$(aws ecr get-login-password --region "$region")" | kubectl apply -f - >/dev/null
    kubectl -n "$namespace" patch serviceaccount "$service_account" \
      -p '{"imagePullSecrets": [{"name": "ecr-pull"}]}' >/dev/null
    echo "$namespace/$service_account: AWS credentials (Secret aws-credentials) and ECR pulls, until your session expires."
    ;;
  down)
    kind delete cluster --name "$name"
    ;;
  *)
    echo "usage: $0 up [branch] | credentials <namespace> [service account] | down" >&2
    exit 2
    ;;
esac
