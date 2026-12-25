# The tenant contract

What a team gets from this platform, and what it brings. A team joins with one folder,
`gitops/tenants/<name>/values.yaml`; everything about its own workloads stays in its own repo.

## What the platform gives a tenant

| | What | Where it comes from |
| --- | --- | --- |
| Namespace | `<name>`, created for the team. Argo CD deploys the team's repo, folder `path` (default `k8s/`, plain manifests or a Helm chart), into it and nowhere else | `gitops/tenant` |
| Budget | A ResourceQuota (`quota`; default 4 CPU, 16 GiB, 40 pods) and default requests and limits for containers that set none. No pods at the system priorities, and no load balancers | `gitops/tenant` |
| What it may deploy | Namespaced resources only, from its own repo; not its own ResourceQuota or LimitRange. A change that breaks this is refused whole | the tenant's Argo CD project |
| Network | Only pods in the namespace may connect to its pods. Two exceptions: the CloudNativePG operator, on port 8000, and Prometheus, to scrape. Outbound traffic is open | `gitops/tenant` |
| Where it runs | ConfigMap `aws` with `AWS_ACCOUNT_ID` and `AWS_REGION`, for pods to read with `envFrom` (e.g. to build ECR image URLs and bucket names; the account ID never goes in git) | `gitops/root`, set by Terraform or `local-cluster.sh` |
| AWS access | Each service account in `podRoles` is created in the namespace and linked to its IAM role through EKS Pod Identity | `gitops/tenant`, `clusters/<cluster>/tenants` |
| Postgres | A CloudNativePG `Cluster` in the namespace becomes a running database, with its credentials and connection URI in the Secret `<cluster>-app` | the `cloudnative-pg` add-on |
| Monitoring | Prometheus reads the namespace's ServiceMonitors, PodMonitors and PrometheusRules; Grafana loads its ConfigMaps labelled `grafana_dashboard: "1"`. Alerts show in Alertmanager and Grafana ([monitoring.md](monitoring.md)) | the `monitoring` add-on |
| Nodes | Spot nodes from Karpenter, which go away when empty (the system node is the platform's) | Karpenter |

## What a tenant brings

- **A repo** with the folder Argo CD deploys. Anything in it is the team's to change, by merging there.
- **Its IAM roles**, created by its own CI and named `<name>-pod-<anything>`. Each trusts only
  `pods.eks.amazonaws.com` with its own namespace and service account, and carries the repo's
  permissions boundary (personal-infra). The tenants stack refuses roles not named after the team,
  and skips one that doesn't exist, with a warning: the cluster comes up without it.
- **Its images**, in its own registries. Nodes can pull from ECR in the cluster's account.
- **Containers that fit the budget**: requests and limits set, or the defaults taken.
- **Nothing durable in the cluster.** Clusters are disposable: taking one down doesn't wait
  for anything inside it, so a tenant's data either lives outside it (S3, a database the
  tenant runs elsewhere) or can be lost, like Airflow's run history in Postgres here.

## Onboarding

1. The team's repo exists, with its pod roles applied and the folder Argo CD will deploy. Pod
   roles need the repo's CI roles and permissions boundary first, set up in
   [personal-infra](https://github.com/amcaughan-personal/personal-infra).
2. A pull request here adds `gitops/tenants/<name>/values.yaml`: `repo`, and if needed `path`,
   `quota`, `defaults` and `podRoles`. It holds only that contract, nothing about the team's
   workloads. The same pull request adds the team to `gitops/clusters/<cluster>/tenants.yaml`.
3. Merged with `enabled: true`, Argo CD creates the namespace and deploys the team's folder. On
   EKS, the next cluster-up links the pod roles (it's safe to run on a cluster that's already up).

Setting `enabled: false` later stops the team: Argo CD deletes its namespace and everything in
it, and keeps the folder and pod roles for when it's switched on again. An install still in
progress ends first, which takes at most 10 minutes.

## Working on kind

The local cluster (`scripts/local-cluster.sh up`) runs the same tenant setup. It has no Pod
Identity, and its nodes can't pull from ECR, so for one service account:

```bash
scripts/local-cluster.sh credentials <namespace> [service account]   # default: tasks
```

puts your AWS session's short-lived credentials in the Secret `aws-credentials` (pods load it
with `envFrom`, `optional: true`, so the same manifests work on EKS where it doesn't exist) and
adds an ECR pull secret to the service account. Run it again when your session expires.
