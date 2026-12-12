# Day 18 homework: answers, in detail

Assignments: `day-18-monitoring-your-kubernetes-cluster/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). Commands are Windows PowerShell 5.1; SQL runs through `ch` (Day 17,
`. .\heyjobs-labs\day17\ch.ps1`).

**Status (2026-12-11):** nothing was installed on the (shared) cluster today, so the exercises are
**not run**. What's real: the host and WSL2 numbers in Exercise 1 (read on this machine), and the
collector object names / rendered config from `helm template` (Exercises 7 and 9). Everything else is
the method plus **expected** output.

| # | Exercise | Deliverable | Status |
|---|---|---|---|
| 1 | Limits table | `limits.md` | half filled (host + VM are real) |
| 2 | Before, during, after | three `kubectl top` captures + k6 summary | commands below |
| 3 | Break it two ways | two diagnoses | template + expected evidence |
| 4 | Watch the autoscaler | timeline | commands below |
| 5 | Same pod in ClickHouse | two numbers | commands below |
| 6 | Two queries | two SQL files | queries below |
| 7 | Cluster label | values change + 5 sentences | below |
| 8 | Multi-node (optional) | spread + `docker stats` | commands below |
| 9 | Break the pipeline | symptom/log/fix ×2 | below (see the note on "step 27") |

---

## Exercise 1: Limits table for your machine

| Layer | CPUs | Memory | Limit set by | Command |
|---|---|---|---|---|
| Host | 4 | 15.9 GB | the hardware | `Get-CimInstance Win32_ComputerSystem` (`TotalPhysicalMemory`, `NumberOfLogicalProcessors`) |
| WSL2 VM (Docker Desktop's VM) | 4 | 8 GB | `%UserProfile%\.wslconfig` (`memory=8GB`, `processors=4`) | `Get-Content $HOME\.wslconfig`; `docker info --format '{{.MemTotal}} {{.NCPU}}'` (8330461184 B ≈ 7.76 GiB, 4) |
| kind node | ... (expect 4) | ... (capacity ≈ the VM's; allocatable a bit less) | nothing on the container (`docker inspect ai-ops-training-control-plane --format '{{.HostConfig.Memory}}'` → expect `0`); kubelet reserves | `kubectl get nodes -o custom-columns='NAME:.metadata.name,CPU:.status.capacity.cpu,MEM:.status.capacity.memory,ACPU:.status.allocatable.cpu,AMEM:.status.allocatable.memory'` |
| One pod (request / limit) | 50m / none | 96Mi / 256Mi (`shop-frontend`) | the manifest (`shop.yaml`) | `kubectl -n apps get pod -l app=shop-frontend -o custom-columns='REQ:.spec.containers[*].resources.requests,LIM:.spec.containers[*].resources.limits'` |

The host and VM rows are mine (read 2026-12-11). Fill the node row from your command output.
Lesson: each layer only gets what the one above gives; the pod limit is the first one that narrows
CPU at all.

---

## Exercise 2: Before, during, after

```powershell
kubectl top pods -A --sort-by=cpu > heyjobs-labs\day18\top-before.txt
# window 2: the load (≥ 20 VUs)
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
k6 run -e BASE_URL=http://hpa.localhost:8080 -e 'TARGET_PATH=/burn?ms=30' -e MAX_VUS=20 load.js | Tee-Object -FilePath C:\Workspace\aiops-training\heyjobs-labs\day18\k6-summary.txt
# window 1, about 2 minutes into the run (the "hold" stage):
kubectl top pods -A --sort-by=cpu > heyjobs-labs\day18\top-during.txt
# after k6 finished + 2 minutes:
kubectl top pods -A --sort-by=cpu > heyjobs-labs\day18\top-after.txt
```

`Tee-Object` shows the output **and** saves it (Bash: `| tee`). `>` in Windows PowerShell 5.1 writes
UTF-16; fine for notes (use `| Out-File -Encoding utf8 FILE` if a tool must read it).

What to expect (not run): before, `hpa-demo` near `1m`; during, each `hpa-demo` pod near its 250m
limit and more of them (the HPA), Traefik's CPU up too (it carries every request); after, back down,
and the extra replicas disappear ~60 s later. The k6 summary: `http_req_duration p(95)` probably
above 500 ms in the first minute (one pod, throttled at 250m) and better once the HPA adds pods.

---

## Exercise 3: Break it two ways

Use the format: **symptom → evidence (command + lines) → cause → fix**.

### OOMKill (`oom-demo.yaml`, TUTORIAL Step 6)

- **Symptom:** the request to `/alloc?mb=100` fails with a dropped connection; the pod's RESTARTS
  goes up.
- **Evidence:**
  ```powershell
  kubectl -n apps get pods -l app=shop-oom                        # RESTARTS 1
  kubectl -n apps describe pod -l app=shop-oom | Select-String 'Last State' -Context 0,4
  #     Last State:  Terminated / Reason: OOMKilled / Exit Code: 137      ← expected
  ```
- **Cause:** the container's working set passed its **64 Mi memory limit**; the kernel killed PID 1.
- **Fix:** raise `limits.memory` if 100 MB is legitimate; otherwise fix the allocation (bound it,
  stream instead of buffering). Never "fix" it by removing the limit on a shared node.

### CPU throttling (`throttle-demo.yaml`, TUTORIAL Step 5)

- **Symptom:** `/burn?ms=100` takes ~1 s; under load p95 is far above 500 ms; **no errors**.
- **Evidence:**
  ```powershell
  kubectl top pod -n apps -l app=shop-throttle                      # CPU 100m = exactly the limit
  kubectl -n apps exec deploy/shop-throttle -- cat /sys/fs/cgroup/cpu.stat   # nr_throttled ≈ nr_periods, rising
  ```
- **Cause:** a **100m CPU limit** gives 10 ms of CPU per 100 ms; the work needs more, so the kernel
  pauses the container every period.
- **Fix:** raise or remove the CPU limit (keep the request), make the code cheaper, or scale out.

---

## Exercise 4: Watch the autoscaler

Change the HPA without editing the course file and without JSON patches:

```powershell
(Get-Content day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml -Raw) `
  -replace 'averageUtilization: 60', 'averageUtilization: 30' `
  -replace 'maxReplicas: 4', 'maxReplicas: 3' | kubectl apply -f -
kubectl -n apps get hpa hpa-demo        # TARGETS .../30%, MAXPODS 3
```

`-replace` works on the whole file text (`-Raw` = one string); the result goes to `kubectl apply`
on stdin. Then window 2: the timestamped watch, window 1: the same k6 load as Exercise 2, and
afterwards the HPA's own record:

```powershell
while ($true) { "{0:HH:mm:ss}  {1}" -f (Get-Date), (kubectl -n apps get hpa hpa-demo --no-headers); Start-Sleep 15 }
kubectl -n apps describe hpa hpa-demo | Select-String 'SuccessfulRescale'
kubectl get events -n apps --field-selector involvedObject.name=hpa-demo --sort-by=.lastTimestamp
```

Record: `HH:MM:SS  1 → 2`, `→ 3`, then the scale-down times. Expected (not run): with a 30% target
(15m per pod) it scales **earlier and harder** than at 60%, hits the **max 3** within a minute or
two and stays there (TARGETS stays above 30%: capped by `maxReplicas`); scale-down starts ~60 s after
the load ends (`stabilizationWindowSeconds: 60`). Explain the lag: 15 s metric resolution + 15 s HPA
loop + pod start-up.

---

## Exercise 5: Find the same pod in ClickHouse

```powershell
kubectl top pod -n apps -l app=shop-frontend
#  shop-frontend-abc12-xyz9   2m   58Mi         ← note the name and the MiB
(Get-Content day-18-monitoring-your-kubernetes-cluster\monitoring\queries\02-pod-memory-over-time.sql -Raw) | ch
```

`02` already filters `LIKE 'shop-frontend%'`. Compare the latest minute's `memory_mib` with `kubectl
top`. Expected: within a few MiB. They're the **same kubelet number** (working set), sampled at
different moments (metrics-server every 15 s, the agent every 20 s), and `02` takes the `max` per
minute, so ClickHouse can read slightly higher. Note: `Mi` in `kubectl top` = MiB (1048576 bytes),
the same unit the query divides by.

---

## Exercise 6: Two queries

### Top 5 pods by CPU, last 15 minutes (p95-ish): `top5-cpu.sql`

```sql
SELECT ResourceAttributes['k8s.namespace.name'] AS namespace,
       ResourceAttributes['k8s.pod.name']       AS pod,
       round(avg(Value), 3)             AS avg_cores,
       round(quantile(0.95)(Value), 3)  AS p95_cores,
       count()                          AS samples
FROM otel.otel_metrics_gauge
WHERE MetricName = 'k8s.pod.cpu.usage'
  AND TimeUnix > now() - INTERVAL 15 MINUTE
  AND ResourceAttributes['k8s.cluster.name'] = 'ai-ops-training'
GROUP BY namespace, pod
ORDER BY p95_cores DESC
LIMIT 5;
```

"p95-ish" because it's the 95th percentile of **20-second samples**, not of the real instantaneous
CPU: short spikes between samples are invisible.

### Pods that restarted today: `restarted-today.sql`

```sql
SELECT ResourceAttributes['k8s.namespace.name'] AS namespace,
       ResourceAttributes['k8s.pod.name']       AS pod,
       ResourceAttributes['k8s.container.name'] AS container,
       max(Value) - min(Value) AS restarts_today,
       max(TimeUnix)           AS last_seen
FROM otel.otel_metrics_gauge
WHERE MetricName = 'k8s.container.restarts'
  AND TimeUnix >= toStartOfDay(now())
GROUP BY namespace, pod, container
HAVING restarts_today > 0
ORDER BY restarts_today DESC;
```

Trigger a restart first with the OOM demo (deleting a pod makes a **new** pod with counter 0). Run
`01-metric-names.sql` first: if `k8s.container.restarts` is in the `sum` part of its output, change
the table to `otel.otel_metrics_sum`. Limitation to write down: `max - min` misses restarts of a pod
that had **already** restarted before midnight and didn't again, and a restart that happened before
the collector's first sample of the day.

```powershell
Get-Content heyjobs-labs\day18\top5-cpu.sql | ch
Get-Content heyjobs-labs\day18\restarted-today.sql | ch
```

---

## Exercise 7: Why the cluster label matters

### The change

In **copies** of both values files (`Copy-Item day-18-...\monitoring\otel\agent-values.yaml heyjobs-labs\day18\`,
same for `cluster-values.yaml`), extend the `resource/cluster` processor:

```yaml
    resource/cluster:
      attributes:
        - {key: k8s.cluster.name, value: ai-ops-training, action: upsert}
        - {key: environment, value: local, action: upsert}
```

```powershell
helm upgrade --install otel-agent open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f heyjobs-labs\day18\agent-values.yaml
helm upgrade --install otel-cluster open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f heyjobs-labs\day18\cluster-values.yaml
ch "SELECT ResourceAttributes['environment'] AS env, count() FROM otel.otel_metrics_gauge WHERE TimeUnix > now() - INTERVAL 2 MINUTE GROUP BY env"
#  local   N        ← expected after a minute ('' for older points)
```

(Helm doesn't restart pods when only the ConfigMap changes in every chart version; if the new label
doesn't appear, `kubectl -n observability rollout restart ds/otel-agent deploy/otel-cluster`.)

### Five sentences

With 100 clusters in one store, pod names repeat everywhere: `shop-frontend-7d9f...` in `prod-eu`
and in `staging` look identical, so without `k8s.cluster.name` a query mixes them and every number is
wrong. The label also lets you compare environments on purpose (same service, prod vs staging
latency) instead of by accident. It's the key for "which cluster is silent": `08-filter-by-cluster.sql`
shows `last_seen` per cluster, and a cluster whose row stops moving is broken even though nothing
errors. Alerts and dashboards need it to say *where* to act, and routing (which team, which on-call)
usually depends on the cluster. Finally it has to be set at the **source** (the collectors), because
once points are stored without it, nothing can tell later which cluster they came from.

---

## Exercise 8 (optional): Multi-node

```powershell
docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' | Tee-Object heyjobs-labs\day18\stats-before.txt
kind create cluster --config day-18-monitoring-your-kubernetes-cluster\monitoring\kind-config-multinode.yaml
kubectl --context kind-heyjob-multi create deployment spread --image=nginx:1.27-alpine --replicas=6
kubectl --context kind-heyjob-multi rollout status deploy/spread
kubectl --context kind-heyjob-multi get pods -o wide | Tee-Object heyjobs-labs\day18\spread.txt
docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' | Tee-Object heyjobs-labs\day18\stats-after.txt
kind delete cluster --name heyjob-multi
kubectl config use-context kind-ai-ops-training
```

Expected (not run): 3 + 3 pods on `heyjob-multi-worker` and `heyjob-multi-worker2` (the control
plane is tainted), and three new containers in `docker stats` using several hundred MiB each even
when idle: every node runs its own kubelet, containerd and system pods. Only do it with ~2 GB free.

---

## Exercise 9: Break the pipeline

> **Note:** "step 27" refers to the lesson text on the course site, which is not in this repository.
> From the files, the natural break is the agent → gateway hop. If the lesson's step 27 is different,
> use this format for it.

| | Break 1: the gateway is gone | Break 2: agent RBAC removed |
|---|---|---|
| Do | `kubectl -n observability scale deploy/otel-gateway --replicas=0` | `kubectl delete clusterrolebinding otel` (the agent's binding is named **`otel`**, not `otel-agent`: checked with `helm template`), then `kubectl -n observability rollout restart ds/otel-agent` |
| Symptom | new points stop arriving: `08-filter-by-cluster.sql` `last_seen` stops moving; app logs/traces stop too (the shop also sends to the gateway) | node/pod CPU and memory metrics stop; the cluster collector's metrics (`k8s.deployment.*`, restarts) keep coming (it has its own binding) |
| Log line (expected, not run) | `kubectl -n observability logs ds/otel-agent --tail=20`: `Exporting failed. Will retry the request after interval.` with `otlp_http/gateway` and `connect: connection refused` | `kubectl -n observability logs ds/otel-agent --tail=30`: kubeletstats `403 Forbidden` from the kubelet, and `pods is forbidden: User "system:serviceaccount:observability:otel" cannot list resource "pods" ... at the cluster scope` |
| Fix | `--replicas=1` | `helm upgrade --install otel-agent ... -f ...agent-values.yaml` (Helm recreates missing objects), then restart the DaemonSet |

The useful habit: the **component id** in the log (`otlp_http/gateway`, `kubeletstats`,
`k8s_attributes`) tells you which box in the pipeline is unhappy; the **error words** (`connection
refused`, `no such host`, `403`, `forbidden`) tell you why.
