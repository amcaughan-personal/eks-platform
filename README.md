# eks-platform

A shared EKS cluster for a small data team, built the way a platform team would run it:
Terraform creates the cluster, Argo CD installs everything else from git, and Karpenter
adds and removes nodes as work arrives. The first tenant is
[demo-eks-data-pipelines](https://github.com/amcaughan-personal/demo-eks-data-pipelines), which
runs its own Airflow here.

Why it's built this way, and what each choice gives up: [design decisions](docs/design-decisions.md).

## Layout

```
infra/terragrunt/
  root.hcl            state backend, tags (Repo, Stack), tool versions
  live/
    platform.hcl      values every stack shares: the platform's name, its clusters
    shared/           what every cluster stands on, kept between clusters
      network/        VPC, public subnets in three zones, no NAT gateway
      logs/           each cluster's control-plane log group
      iam/            each cluster's control-plane and node roles
      karpenter/      each cluster's Karpenter controller role and interruption queue
    clusters/
      main/
        cluster.hcl   its name and Kubernetes version; tags everything Cluster = main
        eks/          control plane, the system node group, core add-ons
        karpenter/    Karpenter, signed in to AWS through EKS Pod Identity
        tenants/      each tenant's Pod Identity links, from gitops/tenants/
        bootstrap/    Argo CD, and the root app that points it at gitops/clusters/main/
  modules/            the few modules no community module covers
gitops/               everything Argo CD installs
  argocd/             Argo CD: the upstream chart's version and this platform's values
  root/               the one app a cluster starts from; points Argo CD at clusters/<name>/
  addons/             what every cluster runs: Argo CD itself, metrics-server, CloudNativePG
                      (Postgres for tenants), monitoring (Prometheus, Alertmanager, Grafana),
                      the tenants ApplicationSet
  tenant/             what every tenant team gets (a Helm chart)
  tenants/<name>/     one folder per tenant team: its repo, budget and pod roles (each cluster's
                      tenants.yaml says which ones it runs)
  clusters/
    main/             what the main cluster runs: the add-ons, Karpenter's node pool
    local/            what the local kind cluster runs: the add-ons that don't need AWS
scripts/
  cluster-down.sh     takes a cluster down and checks nothing is left behind
  apply-stack.sh      applies one stack, printing only its summary (CI)
  local-cluster.sh    a local kind cluster running Argo CD, for working on gitops/
```

Terraform creates only what has to exist before Argo CD can run (the cluster, Karpenter,
Argo CD itself). Argo CD installs everything else from `gitops/clusters/<name>/`, and keeps
the cluster matching it. That includes Argo CD: Terraform installs it once, and from then on
a change to `gitops/argocd/` is applied by Argo CD itself.

The platform's own pods (Argo CD, Karpenter, monitoring, CoreDNS, the Postgres operator) run
on one on-demand system node, whose taint keeps tenants' pods off unless they tolerate it.
Karpenter adds nodes for tenants' pods (spot first, Graviton or x86) and removes them five
minutes after they empty. Nodes accept all traffic from each other; network policies decide
which pods may talk.

Clusters are replaceable: rebuilding one, or upgrading by standing up a second beside
it, never touches `shared/`.

## Running it

Terragrunt runs in the dev container (`.devcontainer/`), with `~/.aws` mounted:

```bash
docker build -f .devcontainer/Dockerfile -t eks-platform-dev .
docker run --rm -it --network host -v "$PWD:/workspace" -v "$HOME/.aws:/home/dev/.aws" -e AWS_PROFILE=default eks-platform-dev
cd /workspace/infra/terragrunt/live
terragrunt run --all -- plan
```

CI plans `shared/` but doesn't apply it: after merging a change there, run
`terragrunt run --all --working-dir shared -- apply` from the dev container. The clusters are applied by
the workflows below.

## Bring a cluster up

From GitHub: run the **cluster-up** workflow (Actions tab). It waits for approval (the
`cluster-up` environment), then applies `clusters/main` in about 15 minutes. Every night at
03:00 UTC, **cluster-down** takes the cluster down again, unless the `cluster-down`
environment's variable `KEEP_CLUSTER_UP` is `true`. Each runs in its own environment
(`cluster-up`, `cluster-down`) and signs in to AWS as the `cluster-lifecycle` role from
personal-infra, which can manage this cluster's resources and nothing else. Both log only
summary lines (this repo is public). cluster-up finishes once the platform's own Argo CD
applications are synced and healthy; it lists tenants' without waiting for them.

Which tenants run is set in [`gitops/clusters/main/tenants.yaml`](gitops/clusters/main/tenants.yaml):

```yaml
- name: demo-eks-data-pipelines
  enabled: false
```

Merging a change there starts or stops a tenant on a running cluster within a few minutes. With
every tenant off, a cluster runs only the platform.

`KEEP_CLUSTER_UP`, like every GitHub setting in this org, comes from personal-infra: an SSM
parameter at `/github/eks-platform/cluster-down/KEEP_CLUSTER_UP` (value `true`) becomes that
environment's variable when personal-infra's GitHub stack is applied. Delete the parameter
and apply again to go back to nightly teardowns.

Or from the dev container:

```bash
cd /workspace/infra/terragrunt/live
terragrunt run --all --working-dir clusters/main -- apply
```

Argo CD follows `main`. To try a branch on the cluster, push it and set
`TF_VAR_revision=<branch>` on the apply. To reach Argo CD's UI:

```bash
aws eks update-kubeconfig --name main --region us-east-2
kubectl -n argocd port-forward svc/argocd-server 8080:80    # then http://localhost:8080
```

## Onboarding a team

A team that needs compute gets one folder, `gitops/tenants/<name>/values.yaml`, and a line in
each cluster's `tenants.yaml` to switch it on, added in one pull request:

```yaml
repo: https://github.com/amcaughan-personal/<their-repo>.git
path: k8s                                   # what Argo CD deploys from their repo
quota: { cpu: "8", memory: 32Gi, pods: "50" }
podRoles:                                   # service account -> IAM role in their repo
  workers: <name>-pod-workers
```

Argo CD then gives the team a namespace, that budget (and default pod sizes), and an Argo CD
project that deploys only from their repo, only into their namespace, and nothing
cluster-wide or that changes their budget. Their pods accept traffic only from their own
namespace (and from the platform's Postgres operator and Prometheus), and can't use the
system priorities to push other teams' pods off a node. From then on they ship by merging in
their own repo. The `clusters/<name>/tenants` stack links each service account to its IAM role
through Pod Identity; roles must be named `<name>-pod-*`, so a team can only get roles from
its own repo, and personal-infra's `cluster-lifecycle` role may pass exactly those.

A change that breaks the rules is refused whole (Argo CD shows why, and what's running
stays as it was); pods over the budget aren't created, and running ones keep running.

The full contract (what a tenant gets, including the ConfigMap `aws` and Postgres on request,
what it brings, and working on kind): [docs/tenants.md](docs/tenants.md). Monitoring
(Prometheus, Grafana, Alertmanager, and what tenants add to them): [docs/monitoring.md](docs/monitoring.md).

## Working on gitops/ locally

`scripts/local-cluster.sh up` creates a [kind](https://kind.sigs.k8s.io) cluster in Docker,
installs Argo CD with the same chart and values, and points it at `gitops/clusters/local/`
on the current branch (push it first). It runs the tenants switched on in
`gitops/clusters/local/tenants.yaml`. Like EKS, it has a system node for the platform and a
worker for tenants (`scripts/kind.yaml`). `scripts/local-cluster.sh down` deletes it. The dev
container needs the host's Docker: VS Code sets that up; with `docker run`, add
`-v /var/run/docker.sock:/var/run/docker.sock --group-add $(getent group docker | cut -d: -f3)`.

## Take it down

From GitHub: run the **cluster-down** workflow. Or from the dev container:

```bash
cd /workspace
scripts/cluster-down.sh main
```

The cluster is disposable, so the script never waits on Kubernetes or Argo CD deleting
things gracefully (any tenant's hooks or finalizers could block that); everything inside the
cluster goes with it. It cleans up only what was made outside Terraform, by tag, through the AWS
API:

1. Stops Argo CD's controllers and Karpenter (if the cluster answers), so nothing is re-synced
   or launched while things go.
2. Terminates Karpenter's instances (Terraform never knew about them) and waits for them.
3. Forgets the in-cluster Helm releases (Argo CD, its root app, Karpenter) in Terraform state:
   they go with the cluster, and uninstalling them is what can hang.
4. Destroys the cluster's stacks.
5. Deletes what's still tagged as the cluster's (volumes, detached network interfaces, launch
   templates) and checks for anything else (instances, security groups, load balancers),
   retrying for up to 10 minutes; fails, listing it, if anything remains.

Safe to rerun: a second run finds nothing left to do at each step.

`shared/` costs nothing while idle (no NAT gateway, a log group, an
idle queue), so it stays up between clusters. To remove it too, after every cluster is
down:

```bash
cd /workspace/infra/terragrunt/live
terragrunt run --all --working-dir shared -- destroy
```

## Checks

Every pull request runs the org's shared security scan: leaked secrets (gitleaks),
vulnerable dependencies (Trivy), workflow problems (actionlint) and infrastructure
misconfigurations (Checkov). `pre-commit install` adds the same secret check to every
local commit.

Every pull request also validates `gitops/` with kubeconform: each manifest and each
cluster's rendered kustomization against Kubernetes' schemas and, for custom resources such
as Argo CD Applications and Karpenter NodePools, their published schemas. Unknown fields
fail, so a misspelt setting is caught before Argo CD applies it. Pull requests that touch
`infra/` or a tenant's values also get a Terragrunt plan comment, and `shared/` is checked for
drift every morning.
