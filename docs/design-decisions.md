# Design decisions

Why the platform is built the way it is, and what each choice gives up.

- [A shared cluster instead of MWAA](#a-shared-cluster-instead-of-mwaa)
- [Clusters are replaceable; what they stand on is not](#clusters-are-replaceable-what-they-stand-on-is-not)
- [Terraform bootstraps, Argo CD runs everything else](#terraform-bootstraps-argo-cd-runs-everything-else)
- [Karpenter on spot, self-managed](#karpenter-on-spot-self-managed)
- [The platform on its own node](#the-platform-on-its-own-node)
- [Pod Identity, not IRSA](#pod-identity-not-irsa)
- [Up on approval, down every night, verified empty](#up-on-approval-down-every-night-verified-empty)
- [A CI role that can only do one job](#a-ci-role-that-can-only-do-one-job)
- [Onboarding a team is one folder](#onboarding-a-team-is-one-folder)
- [No NAT gateway](#no-nat-gateway)

## A shared cluster instead of MWAA

**Decision:** Airflow runs on a shared EKS cluster, in the data team's own namespace, rather than
on Amazon MWAA. The data team deploys and owns its Airflow; the platform provides the cluster,
the tenant contract and shared capabilities such as Postgres (CloudNativePG).

**Why:** for a single small team starting from nothing, MWAA is the simpler choice. The case
for self-hosting is a company that already runs a cluster: Airflow becomes one more Helm
release, on the same nodes, monitoring and GitOps as everything else. Each task runs as its own
pod (the KubernetesExecutor) with its own image, CPU and memory, and spot nodes appear only
while tasks need them. The team owns its Airflow because it's the team's tool: its version,
settings and DAGs change with the team's work, not the platform's.

**Trade-off:** the data team owns Airflow's upgrades and its database (on the platform's
Postgres operator), which MWAA would handle.

## Clusters are replaceable; what they stand on is not

**Decision:** two layers. `shared/` (the VPC, control-plane log groups, every IAM role, Karpenter's queue)
stays up and costs about nothing. `clusters/<name>/` is one cluster, named after its folder,
and can be destroyed and rebuilt at any time.

**Why:** platform teams treat clusters as disposable: they rebuild one to recover, or upgrade by
standing up a second beside it. Keeping the IAM roles in `shared/` also means bringing a
cluster up or down never creates or deletes an IAM role, so the role that does it needs no IAM
write access at all.

**Trade-off:** a cluster's roles exist even while the cluster doesn't (harmless: unused roles
grant nothing).

## Terraform bootstraps, Argo CD runs everything else

**Decision:** Terraform creates only what must exist before Argo CD can run: the cluster,
Karpenter and Argo CD itself. Argo CD installs everything else from `gitops/` and keeps the
cluster matching git, Argo CD included: Terraform installs it once, then ignores it, and
Argo CD's own Application (`gitops/addons/argocd`) adopts it. The same Argo CD chart and
values run on a local kind cluster for working on `gitops/` without AWS, and every pull
request validates the manifests against their schemas, custom resources included.

**Why:** in-cluster software changes far more often than infrastructure. GitOps gives it
review, history and drift correction without a Terraform apply, and a cluster rebuilt from
nothing converges on its own.

**Trade-off:** two tools to understand, with a deliberate line between them. A change that
breaks Argo CD can't be fixed by Argo CD: recovery is a `helm upgrade` by hand, or the next
cluster-up.

## Karpenter on spot, self-managed

**Decision:** Karpenter launches nodes as pods need them (spot first, Graviton or x86) and
removes them five minutes after they empty, within a ceiling of 16 CPUs. It's installed and run
by the platform, not through EKS Auto Mode.

**Why:** capacity follows the work, so an idle cluster runs the system node and only what tenants'
long-running services need (for demo-eks-data-pipelines, Airflow's scheduler and web server: one
small spot node). Running Karpenter directly (its IAM, interruption queue and version upgrades)
is the operational work Auto Mode hides, and it avoids Auto Mode's per-instance fee, which AWS
charges on top of EC2 regardless of spot discounts.

**Trade-off:** more to maintain. A team optimising for low upkeep should choose Auto Mode and
accept the fee.

## The platform on its own node

**Decision:** the platform's pods (Argo CD, Karpenter, monitoring, CoreDNS, the Postgres
operator, the EBS CSI controller) run on one on-demand system node, chosen by its label
`node-role: system`. A taint, `CriticalAddonsOnly`, keeps every other pod off it, so tenants
always run on Karpenter's nodes. The local kind cluster has the same two kinds of node.

**Why:** spot interruptions and consolidation would otherwise restart the platform whenever its
pods shared a node with tenants, and a busy tenant could fill the node Karpenter itself needs.
On a node of its own, the platform's size is known and fixed.

**Trade-off:** the system node is sized for the platform (a t4g.large: about 25 pods and 3 GiB
of requests), and is mostly idle capacity tenants can't use. A platform add-on that outgrows it
means a bigger node, not another spot node.

## Pod Identity, not IRSA

**Decision:** pods get AWS permissions through EKS Pod Identity. The cluster has no IAM OIDC
provider.

**Why:** IRSA ties each role's trust policy to one cluster's OIDC provider, which changes every
time a cluster is rebuilt. Pod Identity roles trust the EKS service instead, so they live in
`shared/` and work unchanged with every new cluster.

## Up on approval, down every night, verified empty

**Decision:** a cluster comes up from a GitHub workflow that waits for approval, and comes down
every night on its own unless asked to stay up. Teardown removes what controllers created
before destroying anything, then checks AWS for anything still tagged as the cluster's and fails
if it finds any.

**Why:** a forgotten cluster costs about $100 a month. Terraform can't see what runs inside the
cluster creates (Karpenter's instances, leftover network interfaces), so `destroy` alone leaves
them running. Checking afterwards turns "probably clean" into "verified clean".

**Trade-off:** each bring-up takes about 15 minutes, and a cluster wanted overnight has to be
flagged.

## A CI role that can only do one job

**Decision:** one IAM role brings clusters up and down. It trusts only the two workflow files
that do so, each in its own GitHub environment (bring-up's needs approval). It can manage only
this cluster's EKS resources and EC2 resources tagged as this cluster's, and pass only the
cluster's existing roles. Its permissions were confirmed against real bring-ups and teardowns
and the IAM policy simulator.

**Why:** a role that can create and delete clusters is powerful. Checking the environment
*and* the workflow file means no other workflow, even one added later, can use it, and tag
scoping keeps it away from everything else in the account.

**Trade-off:** a wider change (a second cluster, a new kind of resource) needs a deliberate
change to the role.

## Onboarding a team is one folder

**Decision:** a team that needs compute gets a folder, `gitops/tenants/<name>/`, in one pull
request. From it, Argo CD gives the team a namespace with a budget, default pod sizes, an
Argo CD project that deploys only from their repo into their namespace, and isolation from
other teams' traffic and from the system priorities; Terraform links their service accounts
to IAM roles in their own repo through Pod Identity.

**Why:** teams ship by merging in their own repo, without tickets, while the platform owns
the limits. Rather than approving each team's AWS access separately, personal-infra
delegates one bounded rule: the CI role may hand pods any role named `*-pod-*`, and only to
Pod Identity. Every such role carries its repo's permissions boundary, and the tenants stack
refuses a team whose pod roles aren't named after it, so a team can only get its own roles.

Whether a team runs is a separate switch, in each cluster's `tenants.yaml`. The folder says what a
team may run, not that it runs now, so bringing a cluster up for one team doesn't start the
others, and a team can be paused without losing its setup.

Teams depend on the platform, never the other way round. The cluster comes up, reports healthy
and goes down whatever state a team's repo, IAM roles or workloads are in: a missing role is
only a warning, and cluster-up lists the teams' apps without waiting for them.

**Trade-off:** namespaces are a policy boundary, not hardware: teams share nodes and the
Kubernetes version. Nothing checks what a pod asks for, so a team could tolerate the system
node's taint or run a privileged pod; the teams here are trusted. A team
needing stronger isolation (regulated data, its own upgrade pace) gets its own cluster, another
folder under `clusters/`.

## Network policies decide, not security groups

**Decision:** nodes accept all traffic from each other, and each tenant's NetworkPolicy
(enforced by the VPC CNI) decides which pods may reach its pods: its own namespace, plus the
platform's Postgres operator and Prometheus.

**Why:** the EKS module's default node rules open only TCP 1025-65535 and DNS between nodes,
which silently dropped a tenant's UDP metrics whenever sender and receiver landed on different
nodes. Security groups apply to whole nodes, which every tenant shares, so they can't express
"this team's pods"; network policies can.

**Trade-off:** the VPC CNI learns a new pod's address a few seconds after the pod starts, and
drops what that pod sends before then wherever a policy names it by selector. Short-lived pods
shouldn't be the ones reporting their own metrics; demo-eks-data-pipelines has its long-lived Airflow
worker send them instead.

## Monitoring the platform provides, tenants fill

**Decision:** the platform runs Prometheus, Alertmanager and Grafana (kube-prometheus-stack),
which read every namespace's monitors, rules and dashboards. Tenants ship theirs from their own
repo, like the rest of their workloads. Alerts show in Alertmanager and Grafana, and nothing is
kept between clusters.

**Why:** what a pipeline should alert on is the pipeline team's knowledge, so the platform
knows nothing about it. One stack per cluster costs less than one per team, and dashboards and
rules as code come back with every new cluster.

**Trade-off:** no alert reaches anyone: fine while a cluster only runs when someone is watching,
but a cluster that runs unattended needs a receiver (an SNS topic or a chat webhook). Two days of
metrics, lost with the cluster.

## No NAT gateway

**Decision:** nodes run in public subnets with public IPs. Their security groups allow no
inbound traffic from the internet.

**Why:** a NAT gateway costs about $32 a month before any traffic, more than everything else
here combined while the cluster is down. Without inbound rules, a public IP only lets nodes
reach out (to pull images and call AWS).

**Trade-off:** many organisations require private subnets as policy. Moving to them means adding
a NAT gateway or VPC endpoints to `shared/network`, with no change to the clusters.
