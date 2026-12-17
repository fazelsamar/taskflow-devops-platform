# TaskFlow · Kubernetes delivery platform

**Hamrah Academy DevOps capstone · PodFather team · ArvanCloud**

A change to the React frontend should not force a rebuild of the FastAPI backend. TaskFlow's GitLab pipeline tests the changed component, publishes a commit-tagged image to Nexus, and updates just its tag in Git. Argo CD reconciles the release on a ten-node RKE2 cluster. The build jobs have no need for a Kubernetes credential.

[Follow a release](docs/release.md) · [Inspect the infrastructure](docs/platform.md) · [Review the checks](tools/check.py)

## How a change reaches the cluster

```mermaid
flowchart TD
    A["Application change"] --> B["GitLab CI · lint, test, SonarQube"]
    B --> C["Rootless BuildKit"]
    C --> D["Nexus registry"]
    C -->|"Update image tag"| E["GitOps repository"]
    E --> F["Argo CD · Helm"]
    F --> G["TaskFlow on RKE2"]
    D -->|"Pull image"| G
    G --> H["PostgreSQL and Redis"]
    H --> I["Rook Ceph · RBD"]
```

The original lab used three repositories. This portfolio puts their infrastructure and delivery files side by side. The application starter code came from the academy and is excluded, along with private history, credentials, deployment addresses and packaged chart dependencies. Hostnames and image tags are examples. The environment called `production` is the bootcamp deployment.

| Area | Where to start | What to look for |
|---|---|---|
| Application builds | [GitLab pipeline](app/.gitlab-ci.yml) · [API](app/back/Dockerfile) · [UI](app/front/Dockerfile) | Change filters, quality gates and non-root runtime stages |
| Cluster | [Ansible playbook](platform/ansible/rke2.yaml) · [Inventory](platform/ansible/inventory/host.yaml) | A serial control-plane bootstrap, dedicated workers and Cilium readiness checks |
| Releases | [Argo CD application](gitops/argocd/applications/taskflow-production.yaml) · [Helm overrides](gitops/charts/taskflow/values/production.yaml) | Automatic sync, pruning, self-healing and independent image tags |
| Scaling | [Availability templates](gitops/charts/taskflow/templates/availability.yaml) · [Load generator](platform/autoscaling/backend-load-test.yaml) | CPU and memory targets, 2–8 API replicas and recommendation-only VPA |
| Operations | [Eight alert rules](platform/observability/prometheus/templates/prometheus-rules.yaml) · [Log collection](platform/observability/fluent-bit/values.yaml) | Node pressure, failed targets, workload health and centralized logs |
| Recovery | [Ceph settings](platform/ceph/values.yaml) · [Velero settings](platform/velero/values.yaml) | Three-way replication and a separate backup path for Kubernetes objects |

## Check the design locally

No cloud account or cluster is needed. From the repository root, use Python 3.10+ in a virtual environment.

```sh
python -m pip install PyYAML
python tools/check.py
```

The checks parse configuration files, compare image destinations and repository paths, and verify the inventory, scaling policy and backup boundaries. They do not contact cloud services or apply manifests.

With Helm installed, render the application chart offline. It has no external chart dependencies.

```sh
helm lint gitops/charts/taskflow -f gitops/charts/taskflow/values/production.yaml
helm template taskflow gitops/charts/taskflow --namespace taskflow-production -f gitops/charts/taskflow/values/production.yaml
```

## Decisions worth reviewing

- **Separate scaling loops.** HPA uses CPU and memory utilization relative to requests. VPA suggests better requests without changing those denominators while HPA is acting.
- **Isolate storage.** Three tainted storage workers carry Ceph OSDs. A fourth dedicated worker keeps the monitoring stack off the general application nodes.
- **Make recovery scope explicit.** Velero targets MinIO for Kubernetes objects. The daily schedule is paused, and volume contents and database recovery require a separate plan.
- **Keep the lab boundary visible.** The three control-plane servers use embedded etcd. A single edge load balancer and a single MinIO host remain failure points. See the [operations notes](docs/platform.md) before adapting any playbook.
