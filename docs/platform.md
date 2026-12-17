# Platform operations

[Overview](../README.md) · [Release walkthrough](release.md)

## Failure domains

The [inventory](../platform/ansible/inventory/host.yaml) separates ten RKE2 nodes from the load balancer, repository server, GitLab Runner and SonarQube host. Addresses in this snapshot are illustrative. Assign your own network plan before connecting to any host.

| Nodes | Role | Design choice |
|---|---|---|
| master1–3 | Control plane and embedded etcd | Joining servers one at a time protects bootstrap order. Two members are required for quorum. |
| worker1, worker3, worker4 | Application workloads | Readiness checks control traffic during rollouts. |
| worker2 | Observability | A label and taint reserve capacity for telemetry. This node is a monitoring failure point. |
| storage1–3 | Rook/Ceph OSDs | Host-level placement separates three replicas of each data block. |

HAProxy fronts the Kubernetes API and RKE2 registration endpoints. The [RKE2 role](../platform/ansible/roles/rke2/tasks/main.yaml) validates prerequisites. Cilium replaces kube-proxy. The [edge configuration](../platform/ansible/inventory/group_vars/load_balancers/main.yaml) routes application traffic to Traefik. Envoy Gateway resources are also present. Verify their NodePorts and listeners before assuming an external route is active.

## Before adapting the lab

1. **Inventory and credentials.** Use isolated hosts. Replace the example addresses, SSH settings, DNS names, email, registry paths and local filesystem assumptions. Review host keys. The [Vault field list](../platform/ansible/vault.example.yaml) is a reference. Use Ansible Vault to create an encrypted `inventory/group_vars/all/vault.yaml` under the Ansible directory and provide its password separately.
2. **Supply chain.** The [repository server](../platform/ansible/repo-server.yaml) uses Nexus and MinIO. Configure the mirror, certificates, registry accounts, RKE2 artifacts and chart repositories first. Platform charts with dependencies point to a sample Nexus mirror. Replace it with a populated mirror and rebuild dependencies locally before rendering those charts.
3. **Cluster.** Review [HAProxy](../platform/ansible/load-balancer.yaml), then [cluster bootstrap](../platform/ansible/rke2.yaml) and [add-ons](../platform/ansible/rke2-addons.yaml). Confirm node readiness, etcd health, Cilium and DNS before introducing stateful services.
4. **Storage.** Verify every device against the [Ceph configuration](../platform/ceph/values.yaml). Use only empty, dedicated disks. Check OSD health and a disposable test PVC before deploying PostgreSQL or Redis.
5. **Application.** Configure [Argo CD](../gitops/argocd/), pre-create secrets and validate the Helm output. The [network policies](../gitops/charts/taskflow/templates/networkpolicy.yaml) constrain ingress to the API, database and cache. Check the selectors against your own namespace labels.
6. **Observability.** Review the [Prometheus stack](../platform/observability/prometheus/), Grafana and Alertmanager overrides together. Fluent Bit forwards logs to Elasticsearch for Kibana. Use the [verification script](../platform/observability/scripts/verify.sh) only after confirming the intended Kubernetes context.

## What to validate during a demo

| Scenario | Expected observation | Boundary |
|---|---|---|
| Frontend release | Only the frontend tag changes and Argo CD reconciles it | An image tag update alone does not establish a healthy rollout. |
| Backend load | CPU or memory pressure can raise the replica count from 2 toward 8 | The configured ceiling is not a measured throughput result. |
| Node pressure | Inspect Prometheus target health, then the alert expression and its duration | Alert delivery also needs a configured receiver. |
| Namespace recovery | Restore a disposable namespace and compare ConfigMap contents | Do not use the exercise to claim database recovery. |

## Recovery scope

[Velero](../platform/velero/values.yaml) targets a separate MinIO bucket for Kubernetes resources. The daily schedule remains paused. Snapshots and file-system backups are disabled. Keep backups private because Kubernetes Secrets may be included. Replication protects against some disk failures but also replicates deletions. A production rollout would need independently tested database backups, an off-host copy, redundant ingress and recovery drills.

The [backup](../platform/velero/backup-config.sh) and [restore](../platform/velero/restore-config.sh) scripts replace existing demo resources, including the previous demo backup. They require an explicit `TASKFLOW_DEMO_CONTEXT` matching the current kubectl context. Use an isolated lab only.
