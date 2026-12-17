#!/usr/bin/env bash
set -Eeuo pipefail

MONITORING_NAMESPACE="${MONITORING_NAMESPACE:-monitoring}"
ELASTIC_NAMESPACE="${ELASTIC_NAMESPACE:-logging}"
ELASTIC_SYSTEM_NAMESPACE="${ELASTIC_SYSTEM_NAMESPACE:-elastic-system}"
OBSERVABILITY_LABEL="lab.example.com/workload=observability"

failures=0
temp_dir="$(mktemp -d)"
port_forward_pids=()

cleanup() {
  local pid
  for pid in "${port_forward_pids[@]:-}"; do
    kill "${pid}" >/dev/null 2>&1 || true
  done
  rm -rf -- "${temp_dir}"
}
trap cleanup EXIT

pass() {
  printf '[PASS] %s\n' "$1"
}

fail() {
  printf '[FAIL] %s\n' "$1" >&2
  failures=$((failures + 1))
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    printf '[ERROR] required command is missing: %s\n' "$1" >&2
    exit 2
  fi
}

wait_for_url() {
  local url="$1"
  local attempts=0
  until curl --silent --show-error --fail --insecure "${url}" >/dev/null 2>&1; do
    attempts=$((attempts + 1))
    if (( attempts >= 30 )); then
      return 1
    fi
    sleep 1
  done
}

start_port_forward() {
  local namespace="$1"
  local resource="$2"
  local mapping="$3"
  local name="$4"
  kubectl --namespace "${namespace}" port-forward "${resource}" "${mapping}" \
    >"${temp_dir}/${name}.log" 2>&1 &
  port_forward_pids+=("$!")
}

require_command kubectl
require_command curl
require_command python3
require_command base64

printf '%s\n' '== Kubernetes =='
if kubectl wait --for=condition=Ready node --all --timeout=60s >/dev/null; then
  pass 'all Kubernetes nodes are Ready'
else
  fail 'one or more Kubernetes nodes are not Ready'
fi

observability_nodes="$(kubectl get nodes -l "${OBSERVABILITY_LABEL}" -o name)"
if [[ -n "${observability_nodes}" ]]; then
  pass "observability node label exists (${observability_nodes//$'\n'/, })"
else
  fail 'no node has the observability workload label'
fi

if kubectl --namespace "${MONITORING_NAMESPACE}" rollout status statefulset/prometheus-grafana --timeout=60s >/dev/null \
  && kubectl --namespace "${MONITORING_NAMESPACE}" rollout status deployment/cluster-monitoring-operator --timeout=60s >/dev/null \
  && kubectl --namespace "${ELASTIC_SYSTEM_NAMESPACE}" rollout status statefulset/elastic-operator --timeout=60s >/dev/null \
  && kubectl --namespace "${ELASTIC_NAMESPACE}" rollout status daemonset/fluent-bit --timeout=60s >/dev/null; then
  pass 'Grafana, Prometheus Operator, ECK Operator and Fluent Bit rollouts are complete'
else
  fail 'at least one observability rollout is incomplete'
fi

expected_nodes="$(kubectl get nodes --no-headers | wc -l | tr -d ' ')"
fluent_ready="$(kubectl --namespace "${ELASTIC_NAMESPACE}" get daemonset fluent-bit -o jsonpath='{.status.numberReady}')"
exporter_ready="$(kubectl --namespace "${MONITORING_NAMESPACE}" get daemonset prometheus-prometheus-node-exporter -o jsonpath='{.status.numberReady}')"
if [[ "${fluent_ready}" == "${expected_nodes}" && "${exporter_ready}" == "${expected_nodes}" ]]; then
  pass "Fluent Bit and node-exporter are Ready on all ${expected_nodes} nodes"
else
  fail "DaemonSet coverage mismatch: nodes=${expected_nodes}, fluent-bit=${fluent_ready}, node-exporter=${exporter_ready}"
fi

unbound_pvcs="$(for namespace in "${MONITORING_NAMESPACE}" "${ELASTIC_NAMESPACE}"; do
  kubectl get pvc -n "${namespace}" \
    -o jsonpath='{range .items[?(@.status.phase!="Bound")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'
done)"
wrong_storage_class="$(for namespace in "${MONITORING_NAMESPACE}" "${ELASTIC_NAMESPACE}"; do
  kubectl get pvc -n "${namespace}" \
    -o jsonpath='{range .items[?(@.spec.storageClassName!="ceph-block")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'
done)"
if [[ -z "${unbound_pvcs}" && -z "${wrong_storage_class}" ]]; then
  pass 'all observability PVCs are Bound on ceph-block'
else
  fail "PVC check failed (unbound: ${unbound_pvcs:-none}; wrong class: ${wrong_storage_class:-none})"
fi

printf '%s\n' '== Prometheus and Grafana =='
start_port_forward "${MONITORING_NAMESPACE}" svc/cluster-monitoring-prometheus 19090:9090 prometheus
start_port_forward "${MONITORING_NAMESPACE}" svc/prometheus-grafana 13000:80 grafana

if wait_for_url 'http://127.0.0.1:19090/-/ready'; then
  pass 'Prometheus readiness endpoint is healthy'
else
  fail 'Prometheus readiness endpoint is unavailable'
fi

if curl --silent --show-error --fail 'http://127.0.0.1:19090/api/v1/targets?state=active' \
  >"${temp_dir}/targets.json"; then
  target_summary="$(python3 - "${temp_dir}/targets.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    targets = json.load(stream)["data"]["activeTargets"]
up = sum(target.get("health") == "up" for target in targets)
down = sum(target.get("health") != "up" for target in targets)
ceph = sum(
    target.get("labels", {}).get("namespace") == "rook-ceph"
    or target.get("discoveredLabels", {}).get("__meta_kubernetes_namespace") == "rook-ceph"
    for target in targets
)
print(f"{up} {down} {ceph}")
PY
)"
  read -r targets_up targets_down ceph_targets <<<"${target_summary}"
  if (( targets_up > 0 && targets_down == 0 && ceph_targets > 0 )); then
    pass "all ${targets_up} active Prometheus targets are up, including ${ceph_targets} Ceph targets"
  else
    fail "Prometheus targets: up=${targets_up}, down=${targets_down}, ceph=${ceph_targets}"
  fi
else
  fail 'could not query Prometheus targets API'
fi

grafana_user="$(kubectl --namespace "${MONITORING_NAMESPACE}" get secret prometheus-grafana \
  -o go-template='{{index .data "admin-user" | base64decode}}')"
grafana_password="$(kubectl --namespace "${MONITORING_NAMESPACE}" get secret prometheus-grafana \
  -o go-template='{{index .data "admin-password" | base64decode}}')"
if wait_for_url 'http://127.0.0.1:13000/api/health' \
  && curl --silent --show-error --fail --user "${grafana_user}:${grafana_password}" \
    'http://127.0.0.1:13000/api/search?type=dash-db&limit=500' >"${temp_dir}/grafana.json"; then
  dashboard_summary="$(python3 - "${temp_dir}/grafana.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    dashboards = json.load(stream)
titles = [item.get("title", "") for item in dashboards]
project = any(title == "RKE2 Project / Cluster Overview" for title in titles)
fluent = any("fluent bit" in title.casefold() or "fluent-bit" in title.casefold() for title in titles)
print(len(titles), int(project), int(fluent))
PY
)"
  read -r dashboard_count project_dashboard fluent_dashboard <<<"${dashboard_summary}"
  if (( dashboard_count > 0 && project_dashboard == 1 && fluent_dashboard == 1 )); then
    pass "Grafana loaded ${dashboard_count} dashboards, including Project and Fluent Bit"
  else
    fail "Grafana dashboards incomplete: total=${dashboard_count}, project=${project_dashboard}, fluent-bit=${fluent_dashboard}"
  fi
else
  fail 'Grafana API is unavailable or authentication failed'
fi
unset grafana_user grafana_password

printf '%s\n' '== Elasticsearch and Kibana =='
elastic_password="$(kubectl --namespace "${ELASTIC_NAMESPACE}" get secret logging-es-elastic-user \
  -o go-template='{{index .data "elastic" | base64decode}}')"
kubectl --namespace "${ELASTIC_NAMESPACE}" get secret logging-es-http-certs-public \
  -o jsonpath='{.data.tls\.crt}' | base64 --decode >"${temp_dir}/elastic-ca.crt"
kubectl --namespace "${ELASTIC_NAMESPACE}" get secret logging-kb-http-certs-public \
  -o jsonpath='{.data.tls\.crt}' | base64 --decode >"${temp_dir}/kibana-ca.crt"

start_port_forward "${ELASTIC_NAMESPACE}" svc/logging-es-http 19200:9200 elasticsearch
start_port_forward "${ELASTIC_NAMESPACE}" svc/logging-kb-http 15601:5601 kibana

elastic_url='https://logging-es-http.logging.svc:19200'
kibana_url='https://logging-kb-http.logging.svc:15601'
elastic_curl=(curl --silent --show-error --fail --noproxy '*' \
  --resolve 'logging-es-http.logging.svc:19200:127.0.0.1' \
  --cacert "${temp_dir}/elastic-ca.crt" --user "elastic:${elastic_password}")

attempts=0
until "${elastic_curl[@]}" "${elastic_url}/_cluster/health" >"${temp_dir}/health.json" 2>/dev/null; do
  attempts=$((attempts + 1))
  if (( attempts >= 30 )); then
    break
  fi
  sleep 1
done

if [[ -s "${temp_dir}/health.json" ]]; then
  elastic_health="$(python3 - "${temp_dir}/health.json" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as stream:
    print(json.load(stream).get("status", "unknown"))
PY
)"
  if [[ "${elastic_health}" == 'green' ]]; then
    pass 'Elasticsearch cluster health is green'
  else
    fail "Elasticsearch cluster health is ${elastic_health}"
    "${elastic_curl[@]}" \
      "${elastic_url}/_cat/shards?format=json&h=index,shard,prirep,state,unassigned.reason" \
      >"${temp_dir}/shards.json" || true
    python3 - "${temp_dir}/shards.json" <<'PY' || true
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as stream:
        shards = json.load(stream)
except (FileNotFoundError, json.JSONDecodeError):
    raise SystemExit(0)
for shard in shards:
    if shard.get("state") != "STARTED":
        print(
            "       unassigned shard: "
            f"index={shard.get('index')} shard={shard.get('shard')} "
            f"type={shard.get('prirep')} reason={shard.get('unassigned.reason')}"
        )
PY
  fi
else
  fail 'Elasticsearch API is unavailable'
fi

if "${elastic_curl[@]}" "${elastic_url}/_ilm/policy/kubernetes-logs" >/dev/null \
  && "${elastic_curl[@]}" "${elastic_url}/_index_template/kubernetes-logs" >/dev/null; then
  pass 'Elasticsearch ILM policy and index template exist'
else
  fail 'Elasticsearch ILM policy or index template is missing'
fi

attempts=0
log_count=0
while (( attempts < 12 )); do
  log_count="$("${elastic_curl[@]}" \
    "${elastic_url}/kubernetes-*/_count" 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("count", 0))' 2>/dev/null || printf '0')"
  if (( log_count > 0 )); then
    break
  fi
  attempts=$((attempts + 1))
  sleep 5
done
if (( log_count > 0 )); then
  pass "Fluent Bit delivered ${log_count} Kubernetes log documents"
else
  fail 'no kubernetes-* log documents were found in Elasticsearch'
fi

attempts=0
until curl --silent --show-error --fail --noproxy '*' \
  --resolve 'logging-kb-http.logging.svc:15601:127.0.0.1' \
  --cacert "${temp_dir}/kibana-ca.crt" \
  --user "elastic:${elastic_password}" \
  "${kibana_url}/api/status" >/dev/null 2>&1; do
  attempts=$((attempts + 1))
  if (( attempts >= 30 )); then
    break
  fi
  sleep 1
done

if curl --silent --show-error --fail --noproxy '*' \
  --resolve 'logging-kb-http.logging.svc:15601:127.0.0.1' \
  --cacert "${temp_dir}/kibana-ca.crt" \
  --user "elastic:${elastic_password}" \
  "${kibana_url}/api/data_views/data_view/kubernetes-logs" \
  >"${temp_dir}/data-view.json"; then
  pass 'Kibana Kubernetes Logs data view exists'
else
  fail 'Kibana Kubernetes Logs data view is missing or unavailable'
fi
unset elastic_password

printf '%s\n' '== Public endpoints =='
public_certificates=(
  "${MONITORING_NAMESPACE}/grafana-public-tls"
  "${MONITORING_NAMESPACE}/prometheus-public-tls"
  "${MONITORING_NAMESPACE}/alertmanager-public-tls"
  "${ELASTIC_NAMESPACE}/kibana-public-tls"
)
certificates_ready=true
for certificate_ref in "${public_certificates[@]}"; do
  namespace="${certificate_ref%%/*}"
  certificate="${certificate_ref#*/}"
  if ! kubectl --namespace "${namespace}" wait \
    --for=condition=Ready "certificate/${certificate}" --timeout=60s >/dev/null; then
    certificates_ready=false
  fi
done
if [[ "${certificates_ready}" == true ]]; then
  pass 'all public TLS certificates are Ready'
else
  fail 'one or more public TLS certificates are not Ready'
fi

basic_auth_user="$(kubectl --namespace "${MONITORING_NAMESPACE}" \
  get secret monitoring-ui-basic-auth-credentials \
  -o go-template='{{index .data "username" | base64decode}}')"
basic_auth_password="$(kubectl --namespace "${MONITORING_NAMESPACE}" \
  get secret monitoring-ui-basic-auth-credentials \
  -o go-template='{{index .data "password" | base64decode}}')"

for endpoint in \
  'https://grafana.kuber.example.com/login' \
  'https://kibana.kuber.example.com/login'; do
  status="$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
    --max-time 15 "${endpoint}" || true)"
  if [[ "${status}" =~ ^(200|302)$ ]]; then
    pass "public endpoint ${endpoint} returned HTTP ${status}"
  else
    fail "public endpoint ${endpoint} returned HTTP ${status:-unavailable}"
  fi
done

for endpoint in \
  'https://prometheus.kuber.example.com/-/ready' \
  'https://alertmanager.kuber.example.com/-/ready'; do
  unauthenticated_status="$(curl --silent --show-error --output /dev/null \
    --write-out '%{http_code}' --max-time 15 "${endpoint}" || true)"
  authenticated_status="$(curl --silent --show-error --output /dev/null \
    --write-out '%{http_code}' --max-time 15 \
    --user "${basic_auth_user}:${basic_auth_password}" "${endpoint}" || true)"
  if [[ "${unauthenticated_status}" == '401' && "${authenticated_status}" == '200' ]]; then
    pass "Basic Auth protects ${endpoint}"
  else
    fail "public auth check failed for ${endpoint} (unauthenticated=${unauthenticated_status}, authenticated=${authenticated_status})"
  fi
done
unset basic_auth_user basic_auth_password

if (( failures == 0 )); then
  printf '\n[PASS] observability verification completed successfully\n'
  exit 0
fi

printf '\n[FAIL] observability verification completed with %d failure(s)\n' "${failures}" >&2
exit 1
