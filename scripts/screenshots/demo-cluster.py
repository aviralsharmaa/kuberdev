#!/usr/bin/env python3
"""Stand-in kubectl and aws for screenshots: answers Kuberdev's read-only calls with a made-up
cluster ("prod-use1", an online shop). Nothing here is real and nothing is contacted.
Usage: demo.py kubectl <args...>   |   demo.py aws <args...>"""
import json, os, random, sys, time, hashlib

R = random.Random(11)
NOW = time.time()
ACCOUNT, REGION = "123456789012", "us-east-1"
DOMAIN = "acme.example"
ZONES = ["us-east-1a", "us-east-1b", "us-east-1c"]


def ts(days=0.0, hours=0.0, minutes=0.0):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - days * 86400 - hours * 3600 - minutes * 60))


def rid(n, alphabet="bcdfghjklmnpqrstvwxz2456789"):
    return "".join(R.choice(alphabet) for _ in range(n))


def hexid(seed, n):
    return hashlib.sha1(seed.encode()).hexdigest()[:n]


# ---------------------------------------------------------------- the cluster

# namespace -> workloads: (name, kind, replicas, image tag, cpu request m, memory request Mi, service port, extras)
APPS = {
    "web": [
        ("storefront", "Deployment", 8, "4.18.2", 400, 512, 3000, {"ingress": ("public", "shop", "/"), "hpa": (4, 8, 81)}),
        ("admin-console", "Deployment", 2, "2.7.0", 200, 384, 3000, {"ingress": ("internal", "admin", "/"), "state": "notready"}),
        ("edge-cache", "Deployment", 3, "1.9.4", 300, 768, 6081, {}),
    ],
    "checkout": [
        ("checkout-web", "Deployment", 4, "3.2.11", 300, 512, 8080, {"ingress": ("public", "shop", "/checkout")}),
        ("cart-api", "Deployment", 5, "5.0.3", 500, 640, 8080, {"ingress": ("public", "api", "/cart"), "hpa": (3, 10, 58)}),
        ("pricing", "Deployment", 3, "1.14.0", 250, 512, 8080, {"state": "pending1"}),
    ],
    "payments": [
        ("payments-api", "Deployment", 6, "7.4.1", 500, 768, 8443, {"ingress": ("public", "pay", "/"), "hpa": (4, 12, 64)}),
        ("payments-worker", "Deployment", 3, "7.4.1", 400, 640, None, {"state": "crash2"}),
        ("fraud-scoring", "Deployment", 2, "0.31.5", 1000, 2048, 9000, {}),
        ("ledger", "StatefulSet", 3, "2.2.8", 500, 1536, 5432, {"pvc": "50Gi"}),
    ],
    "catalog": [
        ("catalog-api", "Deployment", 6, "9.1.0", 400, 512, 8080, {"ingress": ("public", "api", "/catalog"), "state": "oom2", "hpa": (4, 12, 73)}),
        ("image-resizer", "Deployment", 3, "1.6.2", 750, 1024, 8080, {}),
        ("catalog-sync", "Deployment", 1, "0.9.7", 200, 256, None, {}),
    ],
    "search": [
        ("search-api", "Deployment", 4, "6.3.2", 400, 768, 8080, {"ingress": ("public", "api", "/search")}),
        ("search-indexer", "Deployment", 2, "6.4.0-rc1", 500, 1024, None, {"state": "imagepull"}),
        ("opensearch", "StatefulSet", 3, "2.19.1", 1000, 4096, 9200, {"pvc": "200Gi"}),
    ],
    "identity": [
        ("auth-api", "Deployment", 4, "3.8.4", 300, 512, 8080, {"ingress": ("public", "auth", "/")}),
        ("session-store", "StatefulSet", 3, "7.4.2", 250, 1024, 6379, {"pvc": "20Gi"}),
        ("scim-bridge", "Deployment", 1, "1.2.0", 100, 256, 8080, {}),
    ],
    "notifications": [
        ("mailer", "Deployment", 2, "2.0.9", 150, 256, None, {}),
        ("push-gateway", "Deployment", 2, "1.11.3", 200, 320, 8080, {}),
        ("sms-relay", "Deployment", 1, "0.8.1", 100, 192, None, {}),
    ],
    "data": [
        ("postgres", "StatefulSet", 3, "16.6", 2000, 8192, 5432, {"pvc": "500Gi"}),
        ("kafka", "StatefulSet", 3, "3.9.0", 1000, 4096, 9092, {"pvc": "300Gi"}),
        ("etl-runner", "Deployment", 2, "4.5.1", 500, 1024, None, {}),
    ],
    "observability": [
        ("prometheus", "StatefulSet", 2, "3.1.0", 1000, 6144, 9090, {"pvc": "150Gi"}),
        ("grafana", "Deployment", 1, "11.4.0", 200, 384, 3000, {"ingress": ("internal", "grafana", "/")}),
        ("loki", "StatefulSet", 2, "3.3.2", 500, 2048, 3100, {"pvc": "100Gi"}),
        ("otel-collector", "DaemonSet", 0, "0.116.1", 100, 256, 4317, {}),
    ],
    "kube-system": [
        ("coredns", "Deployment", 2, "1.11.4", 100, 70, 53, {}),
        ("metrics-server", "Deployment", 1, "0.7.2", 100, 200, 443, {}),
        ("aws-load-balancer-controller", "Deployment", 2, "2.11.0", 100, 200, 443, {}),
        ("ebs-csi-controller", "Deployment", 2, "1.38.1", 60, 240, None, {}),
        ("aws-node", "DaemonSet", 0, "1.19.2", 50, 64, None, {}),
        ("kube-proxy", "DaemonSet", 0, "1.33.4", 100, 64, None, {}),
    ],
    "karpenter": [("karpenter", "Deployment", 2, "1.1.1", 500, 1024, 8080, {})],
    "cert-manager": [
        ("cert-manager", "Deployment", 1, "1.16.2", 50, 128, 9402, {}),
        ("cert-manager-webhook", "Deployment", 1, "1.16.2", 50, 64, 443, {}),
    ],
    "batch": [("report-builder", "Deployment", 1, "1.3.0", 250, 512, None, {})],
    "default": [],
}

NODES = []
for i in range(12):
    z = i % 3
    ip = f"10.20.{z * 16 + 1 + i // 3}.{R.randrange(10, 240)}"
    kind = ["m6i.2xlarge", "m6i.2xlarge", "r6i.2xlarge", "c6i.2xlarge"][i % 4]
    NODES.append({"name": "ip-" + ip.replace(".", "-") + ".ec2.internal", "ip": ip, "zone": ZONES[z], "type": kind,
                  "mem": 62 if kind.startswith("r6i") else (15 if kind.startswith("c6i") else 30), "age": 3 + i * 2.3, "i": i})

PODS, WORKLOADS, SERVICES, INGRESSES = [], [], [], []
slot = 0
for ns, apps in APPS.items():
    for name, kind, replicas, tag, cpu, mem, port, extra in apps:
        state = extra.get("state", "")
        age = R.uniform(2, 60)
        rs = f"{name}-{rid(9)}" if kind == "Deployment" else ""
        count = len(NODES) if kind == "DaemonSet" else replicas
        w = {"ns": ns, "name": name, "kind": kind, "replicas": count, "tag": tag, "cpu": cpu, "mem": mem, "port": port,
             "extra": extra, "rs": rs, "age": age, "pods": []}
        for k in range(count):
            node = NODES[k] if kind == "DaemonSet" else NODES[slot % len(NODES)]
            slot += 1
            pname = f"{name}-{k}" if kind == "StatefulSet" else (f"{name}-{rid(5)}" if kind == "DaemonSet" else f"{rs}-{rid(5)}")
            p = {"ns": ns, "name": pname, "w": w, "node": node, "ip": node["ip"].rsplit(".", 1)[0] + f".{R.randrange(10, 250)}",
                 "phase": "Running", "ready": True, "restarts": 0, "waiting": "", "last": "", "age": R.uniform(0.2, age)}
            if state == "crash2" and k < 2:
                p.update(ready=False, restarts=38 + k * 3, waiting="CrashLoopBackOff", last="Error", age=0.3)
            if state == "imagepull":
                p.update(phase="Pending", ready=False, waiting="ImagePullBackOff", age=0.08)
            if state == "oom2" and k < 2:
                p.update(restarts=7 - k, last="OOMKilled")
            if state == "notready":
                p.update(ready=False)
            if state == "pending1" and k == 2:
                p.update(phase="Pending", ready=False, node=None, ip="", age=0.02)
            w["pods"].append(p)
            PODS.append(p)
        WORKLOADS.append(w)
        if port:
            SERVICES.append(w)
        if "ingress" in extra:
            INGRESSES.append(w)

ALBS = {
    "public": {"name": "k8s-public-9f3c1a7b2e", "scheme": "internet-facing", "id": "4c1d2e9a8b7f6a55"},
    "internal": {"name": "k8s-internal-52b8e0d4c1", "scheme": "internal", "id": "a91b7c3d5e2f4a10"},
}
for a in ALBS.values():
    a["arn"] = f"arn:aws:elasticloadbalancing:{REGION}:{ACCOUNT}:loadbalancer/app/{a['name']}/{a['id']}"
    a["dns"] = f"{'internal-' if a['scheme'] == 'internal' else ''}{a['name']}-{int(a['id'][:8], 16) % 1000000000}.{REGION}.elb.amazonaws.com"
CERTS = [
    ("*." + DOMAIN, 212, True), (DOMAIN, 212, True), ("*.internal." + DOMAIN, 19, True), ("status." + DOMAIN, 301, False),
]
CERT_ARN = [f"arn:aws:acm:{REGION}:{ACCOUNT}:certificate/{hexid(d, 8)}-{hexid(d + '1', 4)}-{hexid(d + '2', 4)}-{hexid(d + '3', 4)}-{hexid(d + '4', 12)}" for d, _, _ in CERTS]
VPC = "vpc-0a4f1c2d9e8b7a611"
SUBNETS = [(f"subnet-0{hexid('priv' + z, 16)}", f"10.20.{i * 16}.0/20", z, [3411, 2987, 21][i], "private") for i, z in enumerate(ZONES)] + \
          [(f"subnet-0{hexid('pub' + z, 16)}", f"10.20.{48 + i}.0/24", z, [238, 241, 236][i], "public") for i, z in enumerate(ZONES)]


def host(w):
    group, sub, _ = w["extra"]["ingress"]
    return f"{sub}.{'internal.' if group == 'internal' else ''}{DOMAIN}"


def tg(w):
    name = f"k8s-{w['ns'][:8]}-{w['name'][:8]}-{hexid(w['ns'] + w['name'], 10)}"
    return name, f"arn:aws:elasticloadbalancing:{REGION}:{ACCOUNT}:targetgroup/{name}/{hexid('tg' + w['name'], 16)}"


# ---------------------------------------------------------------- Kubernetes answers

def containers(w):
    env = [{"configMapRef": {"name": w["name"] + "-config"}}]
    if w["ns"] not in ("kube-system", "karpenter", "cert-manager"):
        env.append({"secretRef": {"name": w["name"] + "-secrets"}})
    return [{"name": w["name"], "image": f"registry.{DOMAIN}/{w['ns']}/{w['name']}:{w['tag']}",
             "resources": {"requests": {"cpu": f"{w['cpu']}m", "memory": f"{w['mem']}Mi"},
                           "limits": {"cpu": f"{w['cpu'] * 2}m", "memory": f"{int(w['mem'] * 1.5)}Mi"}},
             "envFrom": env}]


def volumes(w, pod=None):
    if "pvc" not in w["extra"]:
        return []
    return [{"name": "data", "persistentVolumeClaim": {"claimName": f"data-{pod['name']}"}}] if pod else []


def pod_json(p):
    w = p["w"]
    owner = {"Deployment": ("ReplicaSet", w["rs"]), "StatefulSet": ("StatefulSet", w["name"]), "DaemonSet": ("DaemonSet", w["name"])}[w["kind"]]
    messages = {
        "CrashLoopBackOff": f"back-off 5m0s restarting failed container={w['name']} pod={p['name']}_{p['ns']}",
        "ImagePullBackOff": f"Back-off pulling image \"registry.{DOMAIN}/{w['ns']}/{w['name']}:{w['tag']}\"",
    }
    state = {"waiting": {"reason": p["waiting"], "message": messages.get(p["waiting"], "")}} if p["waiting"] else {"running": {"startedAt": ts(p["age"])}}
    cs = {"name": w["name"], "ready": p["ready"], "restartCount": p["restarts"], "state": state}
    if p["last"]:
        cs["lastState"] = {"terminated": {"reason": p["last"], "exitCode": 137 if p["last"] == "OOMKilled" else 1, "finishedAt": ts(minutes=R.randrange(4, 50))}}
    out = {"metadata": {"name": p["name"], "namespace": p["ns"], "creationTimestamp": ts(p["age"]), "labels": {"app": w["name"]},
                        "ownerReferences": [{"kind": owner[0], "name": owner[1], "controller": True}]},
           "spec": {"containers": containers(w), "volumes": volumes(w, p)},
           "status": {"phase": p["phase"], "conditions": [{"type": "Ready", "status": "True" if p["ready"] else "False"}]}}
    if p["node"]:
        out["spec"]["nodeName"] = p["node"]["name"]
        out["status"]["podIP"] = p["ip"]
        out["status"]["containerStatuses"] = [cs]
    else:
        out["status"]["conditions"].append({"type": "PodScheduled", "status": "False", "reason": "Unschedulable",
                                            "message": "0/12 nodes are available: 12 Insufficient cpu. preemption: 0/12 nodes are available"})
    return out


def template(w):
    return {"metadata": {"labels": {"app": w["name"]}}, "spec": {"containers": containers(w)}}


def ready(w):
    return sum(1 for p in w["pods"] if p["ready"])


def workload_json(w):
    meta = {"name": w["name"], "namespace": w["ns"], "creationTimestamp": ts(w["age"] + 30), "labels": {"app": w["name"]}}
    sel = {"matchLabels": {"app": w["name"]}}
    if w["kind"] == "DaemonSet":
        return {"metadata": meta, "spec": {"selector": sel, "template": template(w)},
                "status": {"desiredNumberScheduled": w["replicas"], "currentNumberScheduled": w["replicas"], "numberReady": ready(w), "numberAvailable": ready(w)}}
    spec = {"replicas": w["replicas"], "selector": sel, "template": template(w)}
    if w["kind"] == "StatefulSet":
        spec["serviceName"] = w["name"]
        spec["volumeClaimTemplates"] = [{"metadata": {"name": "data"}, "spec": {"storageClassName": "gp3", "resources": {"requests": {"storage": w["extra"]["pvc"]}}}}]
    return {"metadata": meta, "spec": spec,
            "status": {"replicas": w["replicas"], "readyReplicas": ready(w), "availableReplicas": ready(w), "updatedReplicas": w["replicas"],
                       "conditions": [{"type": "Available", "status": "True" if ready(w) else "False"}]}}


def node_json(n):
    pressure = n["i"] == 8
    conds = [{"type": "MemoryPressure", "status": "True" if pressure else "False", "reason": "KubeletHasInsufficientMemory" if pressure else "KubeletHasSufficientMemory"},
             {"type": "DiskPressure", "status": "False"}, {"type": "PIDPressure", "status": "False"},
             {"type": "Ready", "status": "True", "reason": "KubeletReady"}]
    return {"metadata": {"name": n["name"], "creationTimestamp": ts(n["age"]),
                         "labels": {"topology.kubernetes.io/zone": n["zone"], "node.kubernetes.io/instance-type": n["type"]}},
            "spec": {"providerID": f"aws:///{n['zone']}/i-0{hexid(n['name'], 16)}"},
            "status": {"conditions": conds, "addresses": [{"type": "InternalIP", "address": n["ip"]}, {"type": "Hostname", "address": n["name"]}],
                       "nodeInfo": {"kubeletVersion": "v1.33.4-eks-99d6cc0", "osImage": "Bottlerocket OS 1.32.0 (aws-k8s-1.33)", "architecture": "amd64"},
                       "allocatable": {"cpu": "7910m", "memory": f"{n['mem'] * 1024 - 900}Mi", "pods": "58"}}}


def service_json(w):
    return {"kind": "Service", "metadata": {"name": w["name"], "namespace": w["ns"], "creationTimestamp": ts(w["age"] + 30)},
            "spec": {"type": "ClusterIP", "clusterIP": f"172.20.{R.randrange(1, 250)}.{R.randrange(2, 250)}", "selector": {"app": w["name"]},
                     "ports": [{"port": w["port"], "targetPort": w["port"], "protocol": "TCP"}]}}


def ingress_json(w):
    group, _, path = w["extra"]["ingress"]
    return {"kind": "Ingress",
            "metadata": {"name": w["name"], "namespace": w["ns"], "creationTimestamp": ts(w["age"] + 29),
                         "annotations": {"alb.ingress.kubernetes.io/group.name": group, "alb.ingress.kubernetes.io/scheme": ALBS[group]["scheme"],
                                         "alb.ingress.kubernetes.io/certificate-arn": CERT_ARN[2 if group == "internal" else 0]}},
            "spec": {"ingressClassName": "alb", "rules": [{"host": host(w), "http": {"paths": [
                {"path": path, "pathType": "Prefix", "backend": {"service": {"name": w["name"], "port": {"number": w["port"]}}}}]}}]},
            "status": {"loadBalancer": {"ingress": [{"hostname": ALBS[group]["dns"]}]}}}


def slice_json(w):
    return {"metadata": {"name": f"{w['name']}-{hexid(w['name'], 5)}", "namespace": w["ns"], "labels": {"kubernetes.io/service-name": w["name"]}},
            "addressType": "IPv4",
            "endpoints": [{"addresses": [p["ip"]], "conditions": {"ready": p["ready"]}, "targetRef": {"kind": "Pod", "name": p["name"], "namespace": p["ns"]}}
                          for p in w["pods"] if p["node"]],
            "ports": [{"port": w["port"], "protocol": "TCP"}]}


def binding_json(w):
    name, arn = tg(w)
    return {"metadata": {"name": name, "namespace": w["ns"], "labels": {"ingress.k8s.aws/stack": w["extra"]["ingress"][0]}},
            "spec": {"serviceRef": {"name": w["name"], "port": w["port"]}, "targetGroupARN": arn, "targetType": "ip"}}


def hpa_json(w):
    lo, hi, util = w["extra"]["hpa"]
    return {"metadata": {"name": w["name"], "namespace": w["ns"], "creationTimestamp": ts(w["age"] + 20)},
            "spec": {"scaleTargetRef": {"apiVersion": "apps/v1", "kind": "Deployment", "name": w["name"]}, "minReplicas": lo, "maxReplicas": hi,
                     "metrics": [{"type": "Resource", "resource": {"name": "cpu", "target": {"type": "Utilization", "averageUtilization": 70}}}]},
            "status": {"currentReplicas": w["replicas"], "desiredReplicas": w["replicas"],
                       "currentMetrics": [{"type": "Resource", "resource": {"name": "cpu", "current": {"averageUtilization": util, "averageValue": f"{w['cpu'] * util // 100}m"}}}],
                       "conditions": [{"type": "ScalingLimited", "status": "True" if w["replicas"] == hi else "False", "reason": "TooManyReplicas" if w["replicas"] == hi else "DesiredWithinRange"}]}}


def claims():
    out = []
    for w in WORKLOADS:
        if "pvc" in w["extra"]:
            for p in w["pods"]:
                out.append((w, f"data-{p['name']}", f"pvc-{hexid(p['name'], 8)}-{hexid(p['name'] + 'b', 4)}-{hexid(p['name'] + 'c', 4)}-{hexid(p['name'] + 'd', 12)}"))
    return out


def events():
    out = []

    def ev(ns, kind, name, reason, msg, count, minutes, typ="Warning"):
        out.append({"metadata": {"name": f"{name}.{hexid(name + reason, 16)}", "namespace": ns, "creationTimestamp": ts(minutes=minutes + 30)},
                    "involvedObject": {"kind": kind, "name": name, "namespace": ns}, "reason": reason, "message": msg, "type": typ, "count": count,
                    "firstTimestamp": ts(minutes=minutes + 30), "lastTimestamp": ts(minutes=minutes), "source": {"component": "kubelet"}})
    for p in PODS:
        w = p["w"]
        if p["waiting"] == "CrashLoopBackOff":
            ev(p["ns"], "Pod", p["name"], "BackOff", f"Back-off restarting failed container {w['name']} in pod {p['name']}", p["restarts"] * 4, 2)
        if p["waiting"] == "ImagePullBackOff":
            ev(p["ns"], "Pod", p["name"], "Failed", f"Failed to pull image \"registry.{DOMAIN}/{w['ns']}/{w['name']}:{w['tag']}\": manifest unknown", 14, 3)
        if p["last"] == "OOMKilled":
            ev(p["ns"], "Pod", p["name"], "OOMKilling", f"Memory cgroup out of memory: container {w['name']} exceeded its {int(w['mem'] * 1.5)}Mi limit", p["restarts"], 11)
        if not p["node"]:
            ev(p["ns"], "Pod", p["name"], "FailedScheduling", "0/12 nodes are available: 12 Insufficient cpu. preemption: 0/12 nodes are available", 6, 1)
        if w["extra"].get("state") == "notready":
            ev(p["ns"], "Pod", p["name"], "Unhealthy", "Readiness probe failed: HTTP probe failed with statuscode: 503", 212, 1)
    ev("web", "HorizontalPodAutoscaler", "storefront", "ScalingLimited", "the desired replica count is more than the maximum replica count", 31, 6)
    ev("default", "Node", NODES[8]["name"], "NodeHasInsufficientMemory", f"Node {NODES[8]['name']} status is now: NodeHasInsufficientMemory", 3, 17)
    for w in R.sample(WORKLOADS, 9):
        ev(w["ns"], w["kind"], w["name"], "ScalingReplicaSet", f"Scaled up replica set {w['rs'] or w['name']} to {w['replicas']}", 1, R.randrange(40, 600), "Normal")
    return out


def table(rows):
    return "\n".join("   ".join(str(c) for c in r) for r in rows) + "\n"


def kube_raw(path):
    kinds = {"pods": "Pod", "replicasets": "ReplicaSet", "deployments": "Deployment", "statefulsets": "StatefulSet", "daemonsets": "DaemonSet",
             "events": "Event", "nodes": "Node", "jobs": "Job", "cronjobs": "CronJob", "endpointslices": "EndpointSlice", "services": "Service",
             "ingresses": "Ingress", "targetgroupbindings": "TargetGroupBinding", "persistentvolumes": "PersistentVolume",
             "persistentvolumeclaims": "PersistentVolumeClaim", "storageclasses": "StorageClass", "horizontalpodautoscalers": "HorizontalPodAutoscaler",
             "namespaces": "Namespace"}
    kind = kinds.get(path.rsplit("/", 1)[1], "")
    if path.startswith("/apis/metrics.k8s.io"):
        kind = "PodMetrics" if path.endswith("pods") else "NodeMetrics"

    def lst(items):
        for item in items:
            item.setdefault("kind", kind)
        return json.dumps({"kind": kind + "List", "apiVersion": "v1", "items": items})
    if path == "/version":
        return json.dumps({"major": "1", "minor": "33", "gitVersion": "v1.33.4-eks-99d6cc0", "platform": "linux/amd64"})
    if path == "/api/v1/pods":
        return lst([pod_json(p) for p in PODS])
    if path == "/apis/apps/v1/replicasets":
        return lst([{"metadata": {"name": w["rs"], "namespace": w["ns"], "creationTimestamp": ts(w["age"]), "labels": {"app": w["name"]},
                                  "ownerReferences": [{"kind": "Deployment", "name": w["name"], "controller": True}]},
                     "spec": {"replicas": w["replicas"], "selector": {"matchLabels": {"app": w["name"]}}, "template": template(w)},
                     "status": {"replicas": w["replicas"], "readyReplicas": ready(w)}} for w in WORKLOADS if w["kind"] == "Deployment"])
    for kind, p in (("Deployment", "/apis/apps/v1/deployments"), ("StatefulSet", "/apis/apps/v1/statefulsets"), ("DaemonSet", "/apis/apps/v1/daemonsets")):
        if path == p:
            return lst([workload_json(w) for w in WORKLOADS if w["kind"] == kind])
    if path == "/api/v1/events":
        return lst(events())
    if path == "/api/v1/nodes":
        return lst([node_json(n) for n in NODES])
    if path == "/apis/batch/v1/jobs":
        def job(name, ok, hours):
            return {"metadata": {"name": name, "namespace": "batch", "creationTimestamp": ts(hours=hours),
                                 "ownerReferences": [{"kind": "CronJob", "name": name.rsplit("-", 1)[0], "controller": True}]},
                    "spec": {"completions": 1, "parallelism": 1, "template": {"spec": {"containers": [{"image": f"registry.{DOMAIN}/batch/{name.rsplit('-', 1)[0]}:1.3.0"}]}}},
                    "status": {"succeeded": 1 if ok else 0, "failed": 0 if ok else 3, "startTime": ts(hours=hours),
                               "conditions": [{"type": "Complete" if ok else "Failed", "status": "True", "reason": "" if ok else "BackoffLimitExceeded"}]}}
        return lst([job("nightly-reconcile-29412360", False, 5), job("nightly-reconcile-29410920", True, 29), job("sitemap-refresh-29412600", True, 1),
                    job("invoice-export-29412480", True, 3)])
    if path == "/apis/batch/v1/cronjobs":
        return lst([{"metadata": {"name": n, "namespace": "batch", "creationTimestamp": ts(80)},
                     "spec": {"schedule": s, "suspend": False, "jobTemplate": {"spec": {"template": {"spec": {"containers": [{"image": f"registry.{DOMAIN}/batch/{n}:1.3.0"}]}}}}},
                     "status": {"lastScheduleTime": ts(hours=h), "lastSuccessfulTime": ts(hours=h2)}}
                    for n, s, h, h2 in (("nightly-reconcile", "0 2 * * *", 5, 29), ("sitemap-refresh", "0 * * * *", 1, 1), ("invoice-export", "0 */4 * * *", 3, 3))])
    if path == "/apis/discovery.k8s.io/v1/endpointslices":
        return lst([slice_json(w) for w in SERVICES])
    if path == "/api/v1/services":
        return lst([service_json(w) for w in SERVICES])
    if path == "/apis/networking.k8s.io/v1/ingresses":
        return lst([ingress_json(w) for w in INGRESSES])
    if path == "/apis/metrics.k8s.io/v1beta1/pods":
        items = []
        for p in PODS:
            if not p["node"] or p["waiting"]:
                continue
            w = p["w"]
            hot = w["extra"].get("state") == "oom2"
            items.append({"metadata": {"name": p["name"], "namespace": p["ns"]}, "containers": [{"name": w["name"], "usage": {
                "cpu": f"{int(w['cpu'] * R.uniform(0.35, 0.95))}m", "memory": f"{int(w['mem'] * (R.uniform(1.38, 1.47) if hot else R.uniform(0.55, 1.05)))}Mi"}}]})
        return lst(items)
    if path == "/apis/metrics.k8s.io/v1beta1/nodes":
        return lst([{"metadata": {"name": n["name"]}, "usage": {"cpu": f"{int(7910 * (0.83 if n['i'] == 3 else R.uniform(0.38, 0.69)))}m",
                                                                "memory": f"{int(n['mem'] * 1024 * (0.91 if n['i'] == 8 else R.uniform(0.48, 0.72)))}Mi"}} for n in NODES])
    if path == "/apis/elbv2.k8s.aws/v1beta1/targetgroupbindings":
        return lst([binding_json(w) for w in INGRESSES])
    if path == "/api/v1/persistentvolumes":
        return lst([{"metadata": {"name": pv, "creationTimestamp": ts(w["age"] + 30)},
                     "spec": {"capacity": {"storage": w["extra"]["pvc"]}, "storageClassName": "gp3", "persistentVolumeReclaimPolicy": "Delete", "accessModes": ["ReadWriteOnce"],
                              "claimRef": {"namespace": w["ns"], "name": claim}, "csi": {"driver": "ebs.csi.aws.com"}},
                     "status": {"phase": "Bound"}} for w, claim, pv in claims()])
    if path == "/api/v1/persistentvolumeclaims":
        return lst([{"metadata": {"name": claim, "namespace": w["ns"], "creationTimestamp": ts(w["age"] + 30)},
                     "spec": {"storageClassName": "gp3", "volumeName": pv, "accessModes": ["ReadWriteOnce"], "resources": {"requests": {"storage": w["extra"]["pvc"]}}},
                     "status": {"phase": "Bound", "capacity": {"storage": w["extra"]["pvc"]}}} for w, claim, pv in claims()])
    if path == "/apis/storage.k8s.io/v1/storageclasses":
        return lst([{"metadata": {"name": n, "creationTimestamp": ts(140), "annotations": {"storageclass.kubernetes.io/is-default-class": "true" if n == "gp3" else "false"}},
                     "provisioner": "ebs.csi.aws.com", "reclaimPolicy": "Delete", "volumeBindingMode": "WaitForFirstConsumer", "allowVolumeExpansion": True}
                    for n in ("gp3", "io2-fast")])
    if path == "/apis/autoscaling/v2/horizontalpodautoscalers":
        return lst([hpa_json(w) for w in WORKLOADS if "hpa" in w["extra"]])
    if path == "/api/v1/namespaces":
        return lst([{"metadata": {"name": ns, "creationTimestamp": ts(150 - i * 4), "labels": {"kubernetes.io/metadata.name": ns}}, "status": {"phase": "Active"}}
                    for i, ns in enumerate(APPS)])
    return None


def fresh_mac():
    """DEMO_FRESH=1: a Mac with no kubeconfig yet, until a file in $KUBECONFIG exists (the setup adds one)."""
    return os.environ.get("DEMO_FRESH") and not any(os.path.isfile(p) for p in os.environ.get("KUBECONFIG", "").split(":") if p)


def kubectl(args):
    if "config" in args and fresh_mac():
        if "current-context" in args:
            sys.stderr.write("error: current-context is not set\n")
            sys.exit(1)
        return json.dumps({"apiVersion": "v1", "kind": "Config", "clusters": None, "contexts": None, "current-context": "", "users": None})
    if "config" in args:
        if "current-context" in args:
            return "prod-use1\n"
        ctxs = [("prod-use1", "A1F4C09D2B7E5A3368D1C4B2E7F90A12", "us-east-1"), ("staging-use1", "5D2E8B1C7A3F9E04B6C2D1A8F7E3B950", "us-east-1"),
                ("dev-euw1", "C7B3A9E1D5F2084A6B1E3C9D7F5A2B48", "eu-west-1")]
        return json.dumps({"current-context": "prod-use1",
                           "contexts": [{"name": n, "context": {"cluster": n, "user": n + "-sso"}} for n, _, _ in ctxs],
                           "clusters": [{"name": n, "cluster": {"server": f"https://{h}.gr7.{r}.eks.amazonaws.com"}} for n, h, r in ctxs],
                           "users": [{"name": n + "-sso", "user": {}} for n, _, _ in ctxs]})
    if "--raw" in args:
        out = kube_raw(args[args.index("--raw") + 1])
        if out is None:
            sys.stderr.write("Error from server (NotFound): the server could not find the requested resource\n")
            sys.exit(1)
        return out
    if "configmaps" in args:
        rows = [(w["ns"], w["name"] + "-config", R.randrange(2, 14), f"{int(w['age'] + 30)}d") for w in WORKLOADS]
        rows += [(ns, "kube-root-ca.crt", 1, f"{150 - i * 4}d") for i, ns in enumerate(APPS)]
        return table(rows)
    if "secrets" in args:
        if any("type=helm.sh" in a for a in args):
            return table([(w["ns"], f"sh.helm.release.v1.{w['name']}.v{R.randrange(3, 40)}", "helm.sh/release.v1", 1, f"{int(w['age'])}d")
                          for w in WORKLOADS if w["ns"] not in ("kube-system", "default")])
        rows = [(w["ns"], w["name"] + "-secrets", "Opaque", R.randrange(2, 9), f"{int(w['age'] + 30)}d")
                for w in WORKLOADS if w["ns"] not in ("kube-system", "karpenter", "cert-manager")]
        rows += [(ns, "registry-pull", "kubernetes.io/dockerconfigjson", 1, "120d") for ns in APPS if ns not in ("default", "kube-system")]
        rows += [("web", "storefront-tls", "kubernetes.io/tls", 2, "41d"), ("identity", "auth-signing-keys", "Opaque", 4, "88d")]
        return table(rows)
    sys.stderr.write("the demo kubectl only answers Kuberdev's read-only calls\n")
    sys.exit(1)


# ---------------------------------------------------------------- AWS answers

def opt(args, name):
    return args[args.index(name) + 1] if name in args else ""


def listeners_of(alb):
    cert = CERT_ARN[2 if alb["scheme"] == "internal" else 0]
    base = alb["arn"].replace(":loadbalancer/", ":listener/")
    return [{"ListenerArn": f"{base}/{hexid(alb['name'] + '443', 16)}", "LoadBalancerArn": alb["arn"], "Port": 443, "Protocol": "HTTPS",
             "Certificates": [{"CertificateArn": cert}], "SslPolicy": "ELBSecurityPolicy-TLS13-1-2-2021-06",
             "DefaultActions": [{"Type": "fixed-response", "FixedResponseConfig": {"StatusCode": "404", "ContentType": "text/plain"}}]},
            {"ListenerArn": f"{base}/{hexid(alb['name'] + '80', 16)}", "LoadBalancerArn": alb["arn"], "Port": 80, "Protocol": "HTTP",
             "DefaultActions": [{"Type": "redirect", "RedirectConfig": {"Protocol": "HTTPS", "Port": "443", "StatusCode": "HTTP_301"}}]}]


def aws(args):
    at = next(i for i, a in enumerate(args) if a in ("configure", "sts", "elbv2", "acm", "ec2", "wafv2", "route53"))
    svc, cmd = args[at], args[at + 1]
    if svc == "configure":
        return "default\n" if cmd == "list-profiles" else REGION + "\n"
    if svc == "sts":
        return {"UserId": "AROAEXAMPLEID:demo", "Account": ACCOUNT, "Arn": f"arn:aws:sts::{ACCOUNT}:assumed-role/PlatformReadOnly/demo"}
    if cmd == "describe-load-balancers":
        return {"LoadBalancers": [{"LoadBalancerArn": a["arn"], "DNSName": a["dns"], "CanonicalHostedZoneId": "Z35SXDOTRQ7X7K", "CreatedTime": ts(140),
                                   "LoadBalancerName": a["name"], "Scheme": a["scheme"], "VpcId": VPC, "State": {"Code": "active"}, "Type": "application",
                                   "AvailabilityZones": [{"ZoneName": z, "SubnetId": sid} for sid, _, z, _, kind in SUBNETS if kind == ("private" if a["scheme"] == "internal" else "public")],
                                   "SecurityGroups": ["sg-0" + hexid(a["name"], 16)], "IpAddressType": "ipv4"} for a in ALBS.values()]}
    if cmd == "describe-target-groups":
        out = []
        for w in INGRESSES:
            name, arn = tg(w)
            out.append({"TargetGroupArn": arn, "TargetGroupName": name, "Protocol": "HTTP", "Port": w["port"], "VpcId": VPC, "HealthCheckProtocol": "HTTP",
                        "HealthCheckPath": "/healthz", "HealthCheckIntervalSeconds": 15, "HealthyThresholdCount": 2, "UnhealthyThresholdCount": 2,
                        "LoadBalancerArns": [ALBS[w["extra"]["ingress"][0]]["arn"]], "TargetType": "ip", "IpAddressType": "ipv4"})
        return {"TargetGroups": out}
    if cmd == "describe-listeners":
        alb = next(a for a in ALBS.values() if a["arn"] == opt(args, "--load-balancer-arn"))
        return {"Listeners": listeners_of(alb)}
    if cmd == "describe-rules":
        arn = opt(args, "--listener-arn")
        for group, alb in ALBS.items():
            https, http = listeners_of(alb)
            if arn == http["ListenerArn"]:
                return {"Rules": [{"RuleArn": arn.replace(":listener/", ":listener-rule/") + "/default", "Priority": "default", "Conditions": [], "Actions": http["DefaultActions"], "IsDefault": True}]}
            if arn == https["ListenerArn"]:
                rules = []
                for i, w in enumerate([w for w in INGRESSES if w["extra"]["ingress"][0] == group]):
                    _, tg_arn = tg(w)
                    path = w["extra"]["ingress"][2]
                    rules.append({"RuleArn": arn.replace(":listener/", ":listener-rule/") + "/" + hexid(w["name"], 16), "Priority": str(i + 1),
                                  "Conditions": [{"Field": "host-header", "Values": [host(w)], "HostHeaderConfig": {"Values": [host(w)]}},
                                                 {"Field": "path-pattern", "Values": [path.rstrip("/") + "/*"], "PathPatternConfig": {"Values": [path.rstrip("/") + "/*"]}}],
                                  "Actions": [{"Type": "forward", "TargetGroupArn": tg_arn, "Order": 1,
                                               "ForwardConfig": {"TargetGroups": [{"TargetGroupArn": tg_arn, "Weight": 1}]}}], "IsDefault": False})
                rules.append({"RuleArn": arn.replace(":listener/", ":listener-rule/") + "/default", "Priority": "default", "Conditions": [], "Actions": https["DefaultActions"], "IsDefault": True})
                return {"Rules": rules}
        return {"Rules": []}
    if cmd == "describe-target-health":
        arn = opt(args, "--target-group-arn")
        for w in INGRESSES:
            if tg(w)[1] == arn:
                return {"TargetHealthDescriptions": [
                    {"Target": {"Id": p["ip"], "Port": w["port"], "AvailabilityZone": p["node"]["zone"]}, "HealthCheckPort": str(w["port"]),
                     "TargetHealth": {"State": "healthy"} if p["ready"] else
                     {"State": "unhealthy", "Reason": "Target.ResponseCodeMismatch", "Description": "Health checks failed with these codes: [503]"},
                     "AnomalyDetection": {"Result": "normal", "MitigationInEffect": "no"}} for p in w["pods"] if p["node"]]}
        return {"TargetHealthDescriptions": []}
    if cmd == "list-certificates":
        return {"CertificateSummaryList": [{"CertificateArn": arn, "DomainName": d, "SubjectAlternativeNameSummaries": [d], "Status": "ISSUED", "Type": "AMAZON_ISSUED",
                                            "KeyAlgorithm": "RSA-2048", "InUse": used, "RenewalEligibility": "ELIGIBLE",
                                            "NotBefore": ts(395 - days), "NotAfter": ts(-days), "CreatedAt": ts(395 - days), "IssuedAt": ts(395 - days)}
                                           for arn, (d, days, used) in zip(CERT_ARN, CERTS)]}
    if cmd == "describe-vpcs":
        return {"Vpcs": [{"VpcId": VPC, "CidrBlock": "10.20.0.0/16", "State": "available", "IsDefault": False, "OwnerId": ACCOUNT,
                          "CidrBlockAssociationSet": [{"CidrBlock": "10.20.0.0/16", "CidrBlockState": {"State": "associated"}}],
                          "Tags": [{"Key": "Name", "Value": "prod-use1"}]}]}
    if cmd == "describe-subnets":
        return {"Subnets": [{"SubnetId": sid, "VpcId": VPC, "CidrBlock": cidr, "AvailabilityZone": z, "AvailableIpAddressCount": free, "State": "available",
                             "MapPublicIpOnLaunch": kind == "public", "Tags": [{"Key": "Name", "Value": f"prod-use1-{kind}-{z}"}]} for sid, cidr, z, free, kind in SUBNETS]}
    if cmd == "describe-security-groups":
        def sg(name, desc, port, src):
            return {"GroupId": "sg-0" + hexid(name, 16), "GroupName": name, "Description": desc, "VpcId": VPC, "OwnerId": ACCOUNT,
                    "IpPermissions": [{"IpProtocol": "tcp", "FromPort": port, "ToPort": port, "IpRanges": [{"CidrIp": src}]}],
                    "IpPermissionsEgress": [{"IpProtocol": "-1", "IpRanges": [{"CidrIp": "0.0.0.0/0"}]}]}
        return {"SecurityGroups": [sg(ALBS["public"]["name"], "Public load balancer", 443, "0.0.0.0/0"), sg(ALBS["internal"]["name"], "Internal load balancer", 443, "10.20.0.0/16"),
                                   sg("prod-use1-nodes", "EKS worker nodes", 10250, "10.20.0.0/16"), sg("prod-use1-control-plane", "EKS control plane", 443, "10.20.0.0/16")]}
    if cmd == "list-web-acls":
        if opt(args, "--scope") == "CLOUDFRONT":
            return {"WebACLs": []}
        return {"WebACLs": [{"Name": "prod-edge-acl", "Id": "6f2b9d14-3c7a-4e81-9a55-1d0c8b7e42f3", "Description": "Managed rules and rate limits for the public load balancer",
                             "ARN": f"arn:aws:wafv2:{REGION}:{ACCOUNT}:regional/webacl/prod-edge-acl/6f2b9d14-3c7a-4e81-9a55-1d0c8b7e42f3", "LockToken": "demo"}]}
    if cmd == "list-resources-for-web-acl":
        return {"ResourceArns": [ALBS["public"]["arn"]]}
    if cmd == "list-hosted-zones":
        return {"HostedZones": [{"Id": "/hostedzone/Z08431952KDEMO1PUBLIC", "Name": DOMAIN + ".", "Config": {"PrivateZone": False}, "ResourceRecordSetCount": 9},
                                {"Id": "/hostedzone/Z02217743KDEMO2PRIVAT", "Name": "internal." + DOMAIN + ".", "Config": {"PrivateZone": True}, "ResourceRecordSetCount": 4}]}
    if cmd == "list-resource-record-sets":
        private = "PRIVAT" in opt(args, "--hosted-zone-id")
        group = "internal" if private else "public"
        zone = ("internal." if private else "") + DOMAIN + "."
        hosts = sorted({host(w) for w in INGRESSES if w["extra"]["ingress"][0] == group})
        recs = [{"Name": zone, "Type": "NS", "TTL": 172800, "ResourceRecords": [{"Value": f"ns-{n}.awsdns-{n % 64:02d}.org."} for n in (412, 1187)]},
                {"Name": zone, "Type": "SOA", "TTL": 900, "ResourceRecords": [{"Value": "ns-412.awsdns-51.org. awsdns-hostmaster.amazon.com. 1 7200 900 1209600 86400"}]}]
        recs += [{"Name": h + ".", "Type": "A", "AliasTarget": {"HostedZoneId": "Z35SXDOTRQ7X7K", "DNSName": "dualstack." + ALBS[group]["dns"] + ".", "EvaluateTargetHealth": True}} for h in hosts]
        return {"ResourceRecordSets": recs}
    return {}


if __name__ == "__main__":
    tool, args = sys.argv[1], sys.argv[2:]
    out = kubectl(args) if tool == "kubectl" else aws(args)
    sys.stdout.write(out if isinstance(out, str) else json.dumps(out))
