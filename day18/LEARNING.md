# LEARNING: Monitoring the Kubernetes cluster (Day 18)

A reference for Day 18: the **layers** that limit a container, **requests vs limits**, the two
resource failures (**CPU throttling**, **OOMKill**), **metrics-server + `kubectl top`**, the
**HPA**, **k6** load tests, and the **agent + cluster collectors** that put node/pod/cluster metrics
into the Day 17 ClickHouse. Companion to `day17/LEARNING.md`. Written for future me.

---

## 0. Tools

| Tool | How | Notes |
|---|---|---|
| metrics-server 0.9.0 | Helm chart `metrics-server/metrics-server` 3.14.0, `--kubelet-insecure-tls` (kind only) | feeds `kubectl top` and the HPA; no history |
| k6 | `winget install k6 --source winget`, or `docker run grafana/k6` | from Docker: `BASE_URL=http://host.docker.internal:8080` + `HOST_HEADER=x.localhost` |
| collector agent | chart `open-telemetry/opentelemetry-collector` 0.178.2 (collector 0.163.2), `mode: daemonset` | `kubeletstats` + `hostmetrics` |
| collector cluster | same chart, `mode: deployment`, 1 replica | `k8s_cluster` |

---

## 1. Mental model

```
 host (15.9 GB, 4 CPU) → WSL2 VM (.wslconfig: 8 GB, 4) → Docker → kind node (no limit) → pod requests/limits
```

| | request | limit |
|---|---|---|
| who uses it | scheduler (placement), HPA (% of request) | kernel cgroup at run time |
| CPU over it | n/a | **throttled**: slow, no error, `cpu.stat nr_throttled` climbs |
| memory over it | n/a | **OOMKilled**, exit **137**, RESTARTS +1 |

- `kubectl top` = now. ClickHouse = history.
- Agent (DaemonSet) asks **its node's kubelet**; cluster collector (1 replica) asks the **API server**.
  Two cluster collectors = everything counted twice.
- `k8s.cluster.name` on every point is what makes one store work for many clusters.

---

## 2. Key commands (PowerShell)

```powershell
kubectl top pods -A --sort-by=cpu
kubectl -n apps exec deploy/shop-throttle -- cat /sys/fs/cgroup/cpu.stat        # throttling evidence
kubectl -n apps describe pod -l app=shop-oom | Select-String 'Last State' -Context 0,4   # OOMKilled / 137
kubectl -n apps describe hpa hpa-demo | Select-String 'New size'
while ($true) { "{0:HH:mm:ss}  {1}" -f (Get-Date), (kubectl -n apps get hpa hpa-demo --no-headers); Start-Sleep 15 }
(Get-Content ...\hpa-demo.yaml -Raw) -replace 'averageUtilization: 60','averageUtilization: 30' | kubectl apply -f -
docker run --rm -i -v "${PWD}:/scripts" grafana/k6 run -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hpa.localhost -e 'TARGET_PATH=/burn?ms=30' -e MAX_VUS=20 /scripts/load.js
Get-Content day-18-monitoring-your-kubernetes-cluster\monitoring\queries\01-metric-names.sql | ch
```

---

## 3. Gotchas

- **JSON in arguments breaks in PowerShell 5.1** (`kubectl run --overrides`, `kubectl patch -p`).
  Use a here-string with YAML piped to `kubectl apply -f -`, or `-replace` on the file text.
- No `<`: `docker run -i grafana/k6 run - < smoke.js` → `Get-Content smoke.js -Raw | docker run --rm -i grafana/k6 run -`.
- k6 in Docker: `*.localhost` means the container itself. Use `host.docker.internal` + `HOST_HEADER`.
- k6 exits **99** when a threshold fails: that's the CI signal, not a crash.
- The chart renames collector components: logs say `otlp_http/gateway`, `k8s_attributes` (the
  values files say `otlphttp`, `k8sattributes`).
- The agent's ClusterRoleBinding is named **`otel`** (fullnameOverride), not `otel-agent`.
- Deleting a pod doesn't bump the restart counter (it's a **new** pod). An OOMKill does.
- With a LimitRange default limit of 128 Mi, a pod requesting 2 Gi may be refused as *invalid*
  (request > limit) rather than by the quota.
- The HPA needs a **CPU request**; utilisation = usage ÷ request, so 50m request + 30m use = 60%.
- `kubectl get -o yaml` of a deleted object can't be re-applied (`resourceVersion should not be set`):
  let Helm restore Helm-owned objects.
- Metric names/tables vary by receiver version: **query 01 first**, then adapt the rest.

---

## 4. Results (fill in)

| Thing | Mine |
|---|---|
| Host / WSL2 / Docker / node / pod numbers | 15.9 GB, 4 CPU / 8 GB, 4 / ... / ... / ... |
| Throttle: `/burn?ms=100` time, `nr_throttled` before → after | ... |
| OOM: Last State reason, exit code, restarts | ... |
| HPA (60%, max 4): times replicas changed | ... |
| HPA (30%, max 3): times replicas changed | ... |
| Same pod memory: `kubectl top` vs ClickHouse | ... MiB vs ... MiB |
| Metric names that differed from the course | ... |

## 5. What broke, and how I found it

- ...
