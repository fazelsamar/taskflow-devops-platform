"""Check contracts across the three TaskFlow repositories without a cluster."""
from pathlib import Path
import json
import re
import sys
import yaml

ROOT = Path(__file__).resolve().parents[1]


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def load(path):
    return yaml.safe_load(read(path))


def check(ok, description):
    if not ok:
        raise SystemExit("FAIL: " + description)
    print("OK:", description)


def main():
    count = 0
    for folder in ("app", "gitops", "platform"):
        for path in sorted((ROOT / folder).rglob("*")):
            if not path.is_file() or "templates" in path.parts or path.name == "vault.yaml":
                continue
            if path.suffix in (".yaml", ".yml"):
                list(yaml.safe_load_all(read(path)))
            elif path.suffix == ".json":
                json.loads(read(path))
            else:
                continue
            count += 1
    check(count > 0, f"{count} non-template YAML and JSON files parsed")

    children = load("platform/ansible/inventory/host.yaml")["all"]["children"]
    cluster = children["rke2_cluster"]["children"]
    control = cluster["rke2_servers"]["children"]["rke2_control_plane"]["hosts"]
    workers = cluster["rke2_workers"]
    storage = workers["children"]["rke2_storage_workers"]["hosts"]
    metrics = workers["children"]["rke2_observability_workers"]["hosts"]
    groups = [control, workers["hosts"], metrics, storage]
    nodes = [node for group in groups for node in group.values()]
    check([len(g) for g in groups] == [3, 3, 1, 3] and
          len({n["rke2_node_ip"] for n in nodes}) == 10,
          "10 distinct RKE2 nodes (3 servers, 3 general, 1 monitoring, 3 storage)")

    ci = load("app/.gitlab-ci.yml")
    release = ci["gitops:update-production"]["variables"]
    argo = load("gitops/argocd/applications/taskflow-production.yaml")["spec"]
    source = argo["source"]
    check(source["repoURL"] == release["GITOPS_REPOSITORY"] and
          source["repoURL"] in load("gitops/argocd/project.yaml")["spec"]["sourceRepos"],
          "CI, Argo CD and the project allowlist use one GitOps repository")
    values = source["path"] + "/" + source["helm"]["valueFiles"][0]
    check(values == release["GITOPS_VALUES_FILE"] and source["targetRevision"] == "main",
          "Argo CD reads the same values file that CI updates on main")
    config = load("gitops/" + values)
    defaults = load("gitops/" + source["path"] + "/values.yaml")
    registry = ci["variables"]["NEXUS_REGISTRY"] + "/" + ci["variables"]["IMAGE_NAMESPACE"]
    for service in ("backend", "frontend"):
        check(defaults[service]["image"]["repository"] == registry + "/" + service
              and re.fullmatch("[a-f0-9]{40}", config[service + "ImageTag"]),
              service + " image destination and SHA tag format")
    hpa = config["backend"]["autoscaling"]
    vpa = config["backend"]["vpa"]
    check(hpa["enabled"] and (hpa["minReplicas"], hpa["maxReplicas"]) == (2, 8)
          and vpa["enabled"] and vpa["updateMode"] == "Off",
          "HPA scales 2–8 replicas while VPA only recommends requests")
    check(all(config[db]["persistence"]["enabled"] and
              config[db]["storage"]["storageClassName"] == "ceph-block"
              for db in ("postgresql", "redis")),
          "PostgreSQL and Redis request ceph-block volumes")
    velero = load("platform/velero/values.yaml")["velero"]
    check(velero["schedules"]["platform-daily"]["paused"] and
          not velero["snapshotsEnabled"] and not velero["deployNodeAgent"],
          "Velero schedule is paused and volume data is outside backup scope")
    rules = read("platform/observability/prometheus/templates/prometheus-rules.yaml")
    check(len(set(re.findall(r"- alert: (\w+)", rules))) == 8,
          "8 distinct platform alert rules")
    for doc in ROOT.rglob("*.md"):
        for href in re.findall(r"\]\(([^)]+)\)", read(doc)):
            if not href.startswith(("http:", "https:", "#")):
                if not (doc.parent / href.split("#")[0]).exists():
                    sys.exit(f"Broken link in {doc.name}: {href}")
    check(True, "local documentation links resolve")


if __name__ == "__main__":
    main()
