# Day 18 tutorial: monitoring your Kubernetes cluster (limits, layers, cluster metrics in ClickHouse)

A step-by-step walkthrough you can do from zero. Every manifest is explained line by line, and every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Day 17 got **application** telemetry (the shop's logs and traces) into ClickHouse. Day 18 is about
the thing the application runs **on**: the cluster. You learn how CPU and memory are limited at every
layer, from your laptop down to one container. You see the two classic resource failures, **CPU
throttling** and the **OOMKill**, happen on purpose. You let an **autoscaler** react to load, and you
ship node, pod and container metrics into the same ClickHouse as Day 17. At work, "the app is slow" is
very often "the pod is throttled" or "the node is full", and this day teaches you to tell those apart
with evidence instead of guessing. Afterwards you can read `kubectl top`, explain a restart, load-test
a service with k6, and answer "how much memory did this pod use an hour ago?" with SQL.

What you'll be able to do:

- name the five layers that limit a container (host, WSL2 VM, Docker, kind node, pod/container) and
  read each one's numbers
- explain requests vs limits, and why CPU over the limit is *slowed* but memory over the limit is *killed*
- install metrics-server and use `kubectl top`, and run k6 load tests from PowerShell
- cause and diagnose CPU throttling and an OOMKill, with the exact evidence
- watch a HorizontalPodAutoscaler scale a Deployment
- run an **agent** collector (one per node) and a **cluster** collector (one per cluster) and query
  their metrics in ClickHouse

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8 GB, 4 CPUs for Docker), kind cluster
`kind-ai-ops-training`. **Honest status:** the cluster is shared with other work today, so **nothing
from this day was installed on it**. What I did run: `helm template` (renders the manifests on my
machine, installs nothing) for the collector chart `open-telemetry/opentelemetry-collector` **0.178.2**
(which brings collector **0.163.2**) with both `agent-values.yaml` files and `cluster-values.yaml`,
and for `metrics-server/metrics-server` **3.14.0** (metrics-server **v0.9.0**). Object names and the
rendered configuration in this tutorial come from those renders. Every other output is marked
**expected (not run)**: it's what the course and the tools' documentation say you should see, not
something I captured. Your numbers will differ.

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 3 hours (the load tests are a few minutes each). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The layers that limit a container](#step-1-the-layers)
  - [Step 2. metrics-server and `kubectl top`](#step-2-metrics-server)
  - [Step 3. Requests, limits and a quota](#step-3-quota)
  - [Step 4. k6: a smoke test](#step-4-k6)
  - [Step 5. CPU throttling, on purpose](#step-5-throttling)
  - [Step 6. An OOMKill, on purpose](#step-6-oomkill)
  - [Step 7. The autoscaler](#step-7-hpa)
  - [Step 8. The agent and cluster collectors](#step-8-collectors)
  - [Step 9. Cluster metrics in ClickHouse](#step-9-queries)
  - [Step 10. Break the pipeline](#step-10-break)
  - [Step 11. Optional: a multi-node cluster](#step-11-multinode)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- **Day 17 is running**: namespace `observability` with `clickhouse-0` and the `otel-gateway`
  collector, namespace `apps` with `shop-frontend` and `shop-backend`, and the image
  `shop-observability:1.0` loaded into kind (Day 17, Steps 1 to 6). Today reuses that image for the
  demos.
- The `ch` helper from Day 17 loaded in your window:

  ```powershell
  . C:\Workspace\aiops-training\heyjobs-labs\day17\ch.ps1
  ch 'SELECT 1'
  ```

- `helm`, `kubectl`, `kind`, `docker` (check with `Get-Command helm, kubectl, kind, docker`).
- **k6**, the load-test tool. Either install it (`winget install k6 --source winget`, then open a new
  window and run `k6 version`), or use it from Docker with no install (Step 4 shows both).

## A1. Memory: what today adds, and what to switch off first

Docker has about 8 GB. Today adds, on top of Day 17 (ClickHouse + gateway + shop ≈ 0.8–1.5 GB in use):

| New today | Requests → limit (from the manifests) | Notes |
|---|---|---|
| metrics-server | small (~100–200 Mi) | stays installed for Days 19–21 |
| `otel-agent` (DaemonSet, 1 pod) | 96 Mi → 256 Mi | |
| `otel-cluster` (1 pod) | 96 Mi → 256 Mi | |
| `shop-throttle` | 96 Mi → 256 Mi | delete after Step 5 |
| `shop-oom` | 48 Mi → 64 Mi | delete after Step 6 |
| `hpa-demo` | 96 Mi → 256 Mi **per replica, up to 4** | delete after Step 7 |
| k6 in Docker | ~100–300 Mi while it runs | |
| Optional 3-node cluster (Step 11) | **+1.5 to 2.5 GB** | only if you have the room |

Switch off first, in this order (each line is reversible with `--replicas=1`):

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0   # the Day 10 runner + its Docker-in-Docker (limit 2 Gi)
kubectl -n platform get deploy                                 # nexus should already be 0/0
kubectl -n platform scale deploy/forgejo --replicas=0          # only if you won't use Forgejo today
docker stats --no-stream                                       # the kind node's MEM USAGE is your whole cluster
```

> Memory pressure on a laptop cluster looks like *every* pod getting slow at once, image pulls
> timing out and `kubectl` hanging. If that happens, scale things down before you debug anything else.

## A2. PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | Set variables as `$NAME = value` | Bash's `NAME=value` gives *"The term 'NAME=...' is not recognized"* |
| 2 | Write **`curl.exe`**, never `curl` | in Windows PowerShell `curl` is `Invoke-WebRequest`, with different options |
| 3 | Never pass JSON with `"` inside to a program (`kubectl run --overrides='{"spec":...}'`, `kubectl patch -p '{...}'`) | Windows PowerShell 5.1 **strips the inner double quotes**, so the program gets broken JSON. Pipe YAML on stdin instead (`@' ... '@ \| kubectl apply -f -`), or edit a file |
| 4 | `grep` → `Select-String`; `watch` → `kubectl get ... -w` or a `while` loop; `<` (input redirect) doesn't exist | `Get-Content file \| program` replaces `program < file` |
| 5 | `kubectl port-forward` **blocks** the window | run it in a second PowerShell window, or as a job (`Start-Job`), and stop it when done |
| 6 | Long lines continue with a **backtick** `` ` `` at the very end | Bash uses `\` |

---

# Part B: The ideas

## B1. Five layers of limits

```
 Windows host            15.9 GB RAM, 4 CPUs           (Task Manager)
  └─ WSL2 VM             8 GB, 4 CPUs                  (%UserProfile%\.wslconfig: memory=, processors=)
      └─ Docker Desktop  what `docker info` reports    (the VM's numbers: Docker can't use more)
          └─ kind node   a Docker CONTAINER            (no Docker limit by default: it sees the whole VM)
              └─ pod / container   requests + limits   (cgroups inside the node)
```

Each layer can only hand out what the layer above gave it. The kind node reports the VM's memory as
its **capacity**; the scheduler hands out **allocatable** (capacity minus a reserve). A pod that
requests more than any node has free stays **Pending** forever.

## B2. Requests and limits

| | Request | Limit |
|---|---|---|
| Used by | the **scheduler**: "find a node with this much free" | the **kernel** (cgroups) while the container runs |
| CPU | a guaranteed share | a hard ceiling: above it the container is **paused** every 100 ms period (**CFS throttling**): slow, not dead |
| Memory | a reservation | a hard ceiling: above it the kernel **kills** the process (**OOMKill**, exit code 137) |
| HPA | utilisation % = usage ÷ **request** | not used |

CPU is *compressible* (you can give less and things run slower). Memory is not (you can't take
memory back from a process without killing it). That one sentence explains Steps 5 and 6.

## B3. Two ways to see resource use

| | metrics-server + `kubectl top` | the collectors → ClickHouse (Step 8) |
|---|---|---|
| What | the latest CPU/memory per node and pod | node, pod, container metrics **and** cluster state (restarts, replicas, phases) |
| History | none: only "now" | as long as the TTL (72 h on Day 17's tables) |
| Used by | humans, and the **HPA** | dashboards (Day 19), alerts (Day 20), your SQL |

## B4. Agent vs cluster collector

| | Agent (`otel-agent`) | Cluster (`otel-cluster`) |
|---|---|---|
| Kubernetes kind | **DaemonSet**: one pod per node | **Deployment** with **1** replica |
| Receiver | `kubeletstats` (asks **its own node's** kubelet: CPU, memory of node/pods/containers) + `hostmetrics` (the node's OS) | `k8s_cluster` (asks the **API server**: pod phase, restarts, desired/available replicas, node conditions, limits) |
| Why that shape | each kubelet knows only its own node | the API server knows everything once: two replicas would report everything twice |
| Sends to | the Day 17 gateway (`otel-gateway.observability:4318`) | the same gateway |

Both add the label **`k8s.cluster.name = ai-ops-training`**: with one store for many clusters, that's
the only thing that tells two `shop-frontend-...` pods in two clusters apart.

---

# Part C: The walkthrough

## Step 1. The layers

Fill in the "limits table" (Exercise 1) as you go.

```powershell
# Host
$cs = Get-CimInstance Win32_ComputerSystem
"host: {0:N1} GB RAM, {1} logical CPUs" -f ($cs.TotalPhysicalMemory / 1GB), $cs.NumberOfLogicalProcessors
#  host: 15.9 GB RAM, 4 logical CPUs                       ← mine, captured 2026-12-11

# WSL2 VM (Docker Desktop's VM): the limit is in this file
Get-Content $HOME\.wslconfig
#  [wsl2]
#  memory=8GB
#  processors=4                                            ← mine

# What Docker sees (= the VM)
docker info --format 'Memory: {{.MemTotal}} bytes, CPUs: {{.NCPU}}'
#  Memory: 8330461184 bytes, CPUs: 4                        ← mine (8330461184 / 1GB = 7.76 GiB)

# The kind node container: a limit set on the container itself? (0 = none)
docker inspect ai-ops-training-control-plane --format 'Memory={{.HostConfig.Memory}} NanoCpus={{.HostConfig.NanoCpus}}'
#  Memory=0 NanoCpus=0          ← expected: kind sets no Docker limit, the node sees the whole VM

# What Kubernetes thinks the node has, and what it hands out
kubectl get nodes -o custom-columns='NAME:.metadata.name,CPU:.status.capacity.cpu,MEM:.status.capacity.memory,ALLOC_CPU:.status.allocatable.cpu,ALLOC_MEM:.status.allocatable.memory'

# How much is already promised to pods (requests and limits, summed)
kubectl describe node ai-ops-training-control-plane | Select-String 'Allocated resources' -Context 0,8

# One pod: its request / limit
kubectl -n apps get pod -l app=shop-frontend -o custom-columns='POD:.metadata.name,REQ_CPU:.spec.containers[*].resources.requests.cpu,REQ_MEM:.spec.containers[*].resources.requests.memory,LIM_MEM:.spec.containers[*].resources.limits.memory'
#  POD                         REQ_CPU   REQ_MEM   LIM_MEM
#  shop-frontend-xxxxx-yyyyy   50m       96Mi      256Mi     ← from shop.yaml (Day 17)
```

| Piece | Meaning |
|---|---|
| `Get-CimInstance Win32_ComputerSystem` | Windows' own hardware inventory (what Task Manager shows) |
| `"{0:N1} GB" -f (x / 1GB)` | format a number with one decimal; `1GB` is a PowerShell constant (1073741824) |
| `$HOME\.wslconfig` | the WSL2 settings file (Bash: `~/.wslconfig`). No file = WSL's default (half your RAM, all CPUs) |
| `docker info --format '...'` | Go template: print only those fields |
| `docker inspect NODE --format '{{.HostConfig.Memory}}'` | the Docker limit on the kind node container (0 = unlimited) |
| `-o custom-columns='NAME:.path,...'` | build your own table from JSON paths. No double quotes inside, so it's safe in PowerShell |
| `Select-String 'X' -Context 0,8` | find the line with X and show the 8 lines after it (Bash: `grep -A8`) |

The node's memory capacity is a little under the VM's 8 GB (the VM's kernel keeps some), and
allocatable is slightly less again. The CPU number is 4 at every layer here: nothing narrows it until
the pod's own limit.

## Step 2. metrics-server

`kubectl top` and the HPA need **metrics-server**, which kind doesn't ship.

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/metrics-server-values.yaml`

```yaml
args:
  - --kubelet-insecure-tls        # kind's kubelets use self-signed certificates: don't verify them.
                                  # LOCAL ONLY. Real clusters have kubelet certificates signed by the
                                  # cluster CA, and production never turns this check off.
```

```powershell
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/
helm repo update
helm show values metrics-server/metrics-server --version 3.14.0 | Select-String '^defaultArgs|^args' -Context 0,5
helm upgrade --install metrics-server metrics-server/metrics-server --version 3.14.0 -n kube-system `
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\metrics-server-values.yaml
kubectl -n kube-system rollout status deploy/metrics-server --timeout=180s
```

| Piece | Meaning |
|---|---|
| `helm repo add NAME URL` / `helm repo update` | register the chart repository, download its index |
| `helm show values CHART --version V` | print the chart's default settings (read them before you override them) |
| `Select-String '^defaultArgs\|^args' -Context 0,5` | the two keys that set metrics-server's flags (Bash: `grep -A5`) |
| `helm upgrade --install REL CHART ... -f FILE` | install, or upgrade if it's already there (safe to re-run) |
| `-n kube-system` | metrics-server traditionally lives there |

Expected (the course's output; the chart render I did confirms the image `metrics-server:v0.9.0`):

```
defaultArgs:
  - --cert-dir=/tmp
  - --kubelet-preferred-address-types=InternalIP,ExternalIP,Hostname
  - --kubelet-use-node-status-port
  - --metric-resolution=15s
args: []
deployment "metrics-server" successfully rolled out
```

The chart **adds** your `args` to its `defaultArgs`, so the final command line has all five flags.
Wait about a minute (it needs two scrapes), then:

```powershell
kubectl top nodes
kubectl top pods -A --sort-by=memory
kubectl top pods -n apps --containers
```

Expected (not run): a `CPU(cores)` and `MEMORY(bytes)` column per node and pod, e.g.
`clickhouse-0   12m   350Mi`. `error: Metrics API not available` in the first minute is normal.

> `kubectl top` shows the **working set** memory: what the kernel counts against the limit (it
> includes some file cache). That's the number that decides an OOMKill, so it's the right one to watch.

## Step 3. Requests, limits and a quota

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/quota-demo.yaml`

```yaml
kind: Namespace
metadata: {name: quota-demo}
---
kind: ResourceQuota            # a budget for the WHOLE namespace (sums over all pods)
metadata: {name: compute, namespace: quota-demo}
spec:
  hard:
    requests.cpu: "500m"       # all pods together may request at most half a CPU
    requests.memory: 512Mi
    limits.memory: 1Gi
    pods: "5"                  # and at most 5 pods
---
kind: LimitRange               # rules for EACH container
metadata: {name: defaults, namespace: quota-demo}
spec:
  limits:
    - type: Container
      defaultRequest: {cpu: 50m, memory: 64Mi}   # filled in when a container gives no request
      default: {cpu: 200m, memory: 128Mi}        # filled in when a container gives no limit
      max: {memory: 256Mi}                       # no container may have a memory limit above this
```

A quota on `requests.memory` makes Kubernetes **refuse** pods without a memory request (it can't
count them). The LimitRange fills in defaults, so plain pods still work.

```powershell
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\quota-demo.yaml
kubectl -n quota-demo describe resourcequota compute
```

Now try a pod that asks for too much. The course uses `kubectl run ... --overrides='{"spec":...}'`:
**that JSON breaks in Windows PowerShell 5.1** (rule 3). Send the pod as YAML on stdin instead:

```powershell
@'
apiVersion: v1
kind: Pod
metadata: {name: big, namespace: quota-demo}
spec:
  restartPolicy: Never
  containers:
    - name: big
      image: busybox:1.36
      command: ["sleep", "3600"]
      resources: {requests: {memory: 2Gi}}
'@ | kubectl apply -f -
```

| Piece | Meaning |
|---|---|
| `@' ... '@` | a **here-string**: the text exactly as written, over several lines. The closing `'@` must be at the very start of its line |
| `\| kubectl apply -f -` | `-f -` = read the manifest from stdin (the pipe). Same trick as a Bash heredoc |

Expected (not run). The course shows:

```
Error from server (Forbidden): pods "big" is forbidden: exceeded quota: compute, requested: requests.memory=2Gi, used: requests.memory=0, limited: requests.memory=512Mi
```

Be ready for a **different** refusal: the LimitRange gives the container a default memory *limit* of
128 Mi, and a request (2 Gi) above its own limit is invalid, which Kubernetes may report first:
`... is invalid: spec.containers[0].resources.requests: Invalid value: "2Gi": must be less than or equal to memory limit`.
Either way the pod is refused **before** it is created: nothing is scheduled, nothing runs. To see
the quota message for sure, ask for too much **CPU** with a matching limit (no CPU max in the
LimitRange):

```powershell
@'
apiVersion: v1
kind: Pod
metadata: {name: big-cpu, namespace: quota-demo}
spec:
  restartPolicy: Never
  containers:
    - name: big
      image: busybox:1.36
      command: ["sleep", "3600"]
      resources: {requests: {cpu: "1"}, limits: {cpu: "1"}}
'@ | kubectl apply -f -
#  expected: ... forbidden: exceeded quota: compute, requested: requests.cpu=1, used: requests.cpu=0, limited: requests.cpu=500m
```

Done with it: `kubectl delete ns quota-demo`.

## Step 4. k6: a smoke test

k6 runs a JavaScript file that describes "virtual users" (VUs) making requests, and prints a summary
with **thresholds** (pass/fail rules). The course has five scripts in
`day-18-monitoring-your-kubernetes-cluster/monitoring/k6/`:

| Script | Shape | Question it answers |
|---|---|---|
| `smoke.js` | 1 VU, 30 s | does it work at all? |
| `load.js` | ramp to `MAX_VUS` (20) in 1 min, hold 3 min, ramp down 30 s | does it hold at normal traffic? |
| `spike.js` | 5 → 60 VUs in 10 s, back to 5 | do we survive a burst, how fast do we recover? |
| `stress.js` | 10 → 150 VUs in 1-minute steps | where's the limit, what breaks first? |
| `loop.js` | a constant **rate** (5/s) for 30 min, mixed endpoints | keeps dashboards fed (Day 19) |

File: `smoke.js` (the parts that matter):

```javascript
const BASE_URL = __ENV.BASE_URL || 'http://hello-py.localhost:8080';   // -e BASE_URL=... overrides
const TARGET_PATH = __ENV.TARGET_PATH || '/hello';
const PARAMS = { headers: __ENV.HOST_HEADER ? { Host: __ENV.HOST_HEADER } : {} };  // optional Host header
export const options = {
  vus: 1, duration: '30s',
  thresholds: {
    http_req_failed: ['rate<0.01'],     // fewer than 1% failed requests, or the run FAILS (exit code 99)
    http_req_duration: ['p(95)<500'],   // 95% of requests under 500 ms
    checks: ['rate>0.99'],
  },
};
export default function () {            // what each VU does, in a loop
  const res = http.get(`${BASE_URL}${TARGET_PATH}`, PARAMS);
  check(res, { 'status is 200': (r) => r.status === 200,
               'has a message': (r) => r.body && r.body.includes('message') });
  sleep(1);
}
```

**With k6 installed:**

```powershell
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
k6 run smoke.js                       # hits http://hello-py.localhost:8080/hello (k6 resolves *.localhost itself)
cd C:\Workspace\aiops-training
```

**With Docker (no install):** inside a container, `*.localhost` is the *container*, not your laptop.
So aim at `host.docker.internal:8080` (Docker Desktop's name for the host) and send the hostname as a
`Host` header, which is what Traefik routes on. The scripts support exactly that:

```powershell
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
docker run --rm -i -v "${PWD}:/scripts" grafana/k6 run `
  -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hello-py.localhost /scripts/smoke.js
cd C:\Workspace\aiops-training
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/scripts"` | mount this folder in the container. **Braces required**: `"$PWD:/scripts"` is a PowerShell parse error |
| `grafana/k6 run ... /scripts/smoke.js` | the k6 image's entry point is `k6`, so `run` is k6's subcommand |
| `-e NAME=value` (after `run`) | a k6 environment variable, read in the script as `__ENV.NAME` |

The course's other form, `docker run --rm -i grafana/k6 run - < smoke.js`, doesn't work in
PowerShell (no `<`). The PowerShell equivalent is
`Get-Content smoke.js -Raw | docker run --rm -i grafana/k6 run -` (`-` = "script on stdin").

Expected summary (not run; the shape is k6's standard one):

```
     ✓ status is 200
     ✓ has a message
     checks.........................: 100.00% ✓ 60       ✗ 0
     http_req_duration..............: avg=4ms  min=2ms med=3ms max=30ms p(90)=6ms p(95)=8ms
     http_req_failed................: 0.00%   ✓ 0        ✗ 30
     http_reqs......................: 30      0.99/s
```

How to read it: the `✓`/`✗` on the threshold lines is pass/fail. `http_req_failed ... 0.00% ✓ 0 ✗ 30`
reads "0 requests failed, 30 didn't". If any threshold fails, k6 exits with code **99**
(`$LASTEXITCODE` in PowerShell): that's how CI turns a load test into a red build.

> The `✓`/`✗` characters can show as `âœ“` in Windows PowerShell 5.1 (UTF-8 printed as another code
> page). Cosmetic: run `chcp 65001` once in the window, or ignore it.

## Step 5. CPU throttling, on purpose

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/throttle-demo.yaml` (the important part):

```yaml
kind: Deployment
metadata: {name: shop-throttle, namespace: apps}
spec:
  template:
    spec:
      containers:
        - name: shop
          image: shop-observability:1.0     # the Day 17 image: it has /burn?ms=N (busy-loop one CPU N ms)
          env: [{name: OTEL_SERVICE_NAME, value: shop-throttle}]   # no OTLP endpoint: no telemetry, fine here
          resources:
            requests: {cpu: 50m, memory: 96Mi}
            limits: {cpu: 100m, memory: 256Mi}   # 100m = a tenth of a CPU: at most 10 ms of CPU per 100 ms
# + a Service on port 80 and an Ingress for throttle.localhost
```

```powershell
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\throttle-demo.yaml
kubectl -n apps rollout status deploy/shop-throttle
curl.exe -s -w "  %{time_total}s`n" "http://throttle.localhost:8080/burn?ms=100"
#  {"burned_ms":100}  1.0s    ← expected (not run): ~1 s, not 0.1 s
```

| Piece | Meaning |
|---|---|
| `-w "  %{time_total}s`n"` | after the body, print the total request time. `` `n `` = newline in PowerShell |
| `"...?ms=100"` in quotes | keeps PowerShell from treating anything in the URL specially |

Why ~1 s: the request needs 100 ms of CPU, but the limit allows 10 ms per 100 ms period, so it takes
about ten periods. **That's throttling: no error, just slow.**

Now load it (5 VUs is plenty) and watch from a second window:

```powershell
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
k6 run -e BASE_URL=http://throttle.localhost:8080 -e 'TARGET_PATH=/burn?ms=100' -e MAX_VUS=5 load.js
# or with Docker:
docker run --rm -i -v "${PWD}:/scripts" grafana/k6 run -e BASE_URL=http://host.docker.internal:8080 `
  -e HOST_HEADER=throttle.localhost -e 'TARGET_PATH=/burn?ms=100' -e MAX_VUS=5 /scripts/load.js
cd C:\Workspace\aiops-training
```

In the second window, the evidence:

```powershell
kubectl top pod -n apps -l app=shop-throttle
#  NAME                  CPU(cores)   MEMORY(bytes)
#  shop-throttle-...     100m         60Mi           ← expected: pinned at the limit, never above

kubectl -n apps exec deploy/shop-throttle -- cat /sys/fs/cgroup/cpu.stat
#  usage_usec 41234567
#  nr_periods 5321
#  nr_throttled 4870          ← periods in which the container was paused
#  throttled_usec 412345678   ← total time it spent paused
```

`cpu.stat` is the kernel's own counter for this container's cgroup (cgroup v2, which Docker Desktop
uses). Run it twice a few seconds apart: if `nr_throttled` climbs almost as fast as `nr_periods`,
the container is throttled nearly all the time. **CPU at the limit + latency up + no errors = throttling.**
k6's summary will show `p(95)` far above 500 ms and the `http_req_duration` threshold `✗`.

The fix is one of: raise (or remove) the CPU limit, make the code cheaper, or scale out. Many teams
set CPU **requests** but no CPU **limits** for exactly this reason.

```powershell
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\throttle-demo.yaml
```

## Step 6. An OOMKill, on purpose

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/oom-demo.yaml`

```yaml
kind: Deployment
metadata: {name: shop-oom, namespace: apps}
spec:
  template:
    spec:
      containers:
        - name: shop
          image: shop-observability:1.0
          # Run the app as PID 1 with Flask's own server instead of gunicorn. With gunicorn, the kernel
          # would kill only the WORKER, the master would start a new one, and the container would never
          # restart: no OOMKilled in kubectl. With the app as PID 1, the whole container dies.
          command: ["python", "-c", "import app; app.app.run(host='0.0.0.0', port=8080, threaded=True)"]
          resources:
            requests: {cpu: 20m, memory: 48Mi}
            limits: {memory: 64Mi}        # tiny on purpose; /alloc?mb=100 keeps 100 MB
# + a Service shop-oom on port 80 (no Ingress)
```

```powershell
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\oom-demo.yaml
kubectl -n apps rollout status deploy/shop-oom
```

There's no Ingress, so call it from **inside** the cluster: the shop-frontend pod has Python.

```powershell
kubectl -n apps exec deploy/shop-frontend -- python -c "import urllib.request as u; print(u.urlopen('http://shop-oom/alloc?mb=100', timeout=10).read())"
#  expected (not run): a Python traceback ending in RemoteDisconnected / Connection reset:
#  the process that was answering was killed mid-request
```

(Inner **single** quotes are fine in PowerShell; only inner double quotes get stripped.)

The evidence:

```powershell
kubectl -n apps get pods -l app=shop-oom
#  NAME             READY   STATUS    RESTARTS      AGE
#  shop-oom-...     1/1     Running   1 (20s ago)   2m       ← expected: RESTARTS went 0 → 1

kubectl -n apps describe pod -l app=shop-oom | Select-String 'Last State' -Context 0,4
#      Last State:     Terminated
#        Reason:       OOMKilled          ← the kernel killed it for crossing the memory limit
#        Exit Code:    137                ← 128 + 9 (SIGKILL)

kubectl get events -n apps --sort-by=.lastTimestamp | Select-String shop-oom
```

The status may flash `OOMKilled` and then `CrashLoopBackOff` if you repeat it quickly (Kubernetes
waits longer between each restart). **Restarts + `OOMKilled` + exit 137 = memory limit.** The fix:
raise the limit if the app legitimately needs it, or find the leak / unbounded allocation.

Keep it for a few minutes if you'll do Step 9 (the restart shows up in ClickHouse), then:
`kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\oom-demo.yaml`.

## Step 7. The autoscaler

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/hpa-demo.yaml` (the HPA part):

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata: {name: hpa-demo, namespace: apps}
spec:
  scaleTargetRef: {apiVersion: apps/v1, kind: Deployment, name: hpa-demo}   # what to scale
  minReplicas: 1
  maxReplicas: 4
  metrics:
    - type: Resource
      resource:
        name: cpu
        target: {type: Utilization, averageUtilization: 60}   # aim for 60% of the CPU REQUEST per pod
  behavior:
    scaleDown: {stabilizationWindowSeconds: 60}   # wait 60 s of "too many" before removing pods (default 300)
```

The Deployment `hpa-demo` requests `cpu: 50m` (limit 250m). 60% of 50m = **30m**: as soon as the
average pod uses more than 30 millicores, the HPA adds pods. Formula:
`desired = ceil(current × currentUtilisation / target)`. Example: 1 pod at 200% → `ceil(1 × 200/60) = 4`.

```powershell
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml
kubectl -n apps rollout status deploy/hpa-demo
kubectl -n apps get hpa hpa-demo
#  NAME       REFERENCE             TARGETS       MINPODS   MAXPODS   REPLICAS
#  hpa-demo   Deployment/hpa-demo   cpu: 2%/60%   1         4         1        ← expected
#  (<unknown>/60% for the first minute: metrics-server hasn't measured it yet)
```

Second window, a watch with timestamps (Bash would use `watch`):

```powershell
while ($true) { "{0:HH:mm:ss}  {1}" -f (Get-Date), (kubectl -n apps get hpa hpa-demo --no-headers); Start-Sleep 15 }
# Ctrl+C to stop
```

First window, the load (20 VUs on a CPU-heavy path):

```powershell
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
k6 run -e BASE_URL=http://hpa.localhost:8080 -e 'TARGET_PATH=/burn?ms=30' -e MAX_VUS=20 load.js
# Docker: docker run --rm -i -v "${PWD}:/scripts" grafana/k6 run -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hpa.localhost -e 'TARGET_PATH=/burn?ms=30' -e MAX_VUS=20 /scripts/load.js
cd C:\Workspace\aiops-training
```

Expected (not run): within 1 to 2 minutes `TARGETS` shows well over 60% and `REPLICAS` steps up to
2, 3, 4; after the run, 60 s of low CPU later, it steps back down. The reasons are in the events:

```powershell
kubectl -n apps describe hpa hpa-demo | Select-String 'New size'
#  Normal  SuccessfulRescale  ...  New size: 3; reason: cpu resource utilization (percentage of request) above target
```

Why it isn't instant: metrics-server measures every 15 s, the HPA decides every 15 s, a new pod needs
a few seconds to become Ready, and scale-down waits for the stabilisation window.

## Step 8. The agent and cluster collectors

Both use the Day 17 chart. **They send to the Day 17 gateway**, which writes to ClickHouse.

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/otel/agent-values.yaml`

```yaml
mode: daemonset                    # one collector pod per node
fullnameOverride: otel             # the chart appends -agent for a DaemonSet → DaemonSet "otel-agent"
image:
  repository: otel/opentelemetry-collector-contrib    # contrib: has kubeletstats, k8s_cluster, ...
presets:                           # chart shortcuts that add receivers, RBAC, env vars and volumes for you
  kubeletMetrics: {enabled: true}          # kubeletstats receiver + RBAC for nodes/stats + K8S_NODE_IP env
  hostMetrics: {enabled: true}             # hostmetrics receiver + the node's / mounted at /hostfs
  kubernetesAttributes: {enabled: true}    # k8s_attributes processor: adds namespace/pod/deployment names
resources:
  requests: {cpu: 50m, memory: 96Mi}
  limits: {memory: 256Mi}
config:
  receivers:
    jaeger: null                   # remove the chart's default receivers: this agent only forwards
    zipkin: null                   #   what it collects itself
    prometheus: null
    otlp: null
    kubeletstats:
      collection_interval: 20s     # ask the kubelet every 20 s
      auth_type: serviceAccount    # log in to the kubelet with the pod's ServiceAccount token
      insecure_skip_verify: true   # LOCAL ONLY: kind's kubelet certificate is self-signed
      metric_groups: [node, pod, container]
  processors:
    memory_limiter: {check_interval: 5s, limit_percentage: 80, spike_limit_percentage: 25}
    resource/cluster:              # "resource" processor, instance named "cluster"
      attributes:
        - {key: k8s.cluster.name, value: ai-ops-training, action: upsert}   # set it, overwrite if present
    batch: {timeout: 10s}
  exporters:
    debug: {verbosity: basic}      # one summary line per batch in the pod log
    otlphttp/gateway:              # OTLP over HTTP, instance named "gateway"
      endpoint: http://otel-gateway.observability:4318
  service:
    pipelines:
      logs: null                   # no logs or traces pipelines in this collector
      traces: null
      metrics:
        receivers: [kubeletstats, hostmetrics]
        processors: [memory_limiter, resource/cluster, batch]
        exporters: [debug, otlphttp/gateway]
```

`agent-explicit-values.yaml` is the **same agent without presets**: it writes out what the presets
generate (the `K8S_NODE_NAME`/`K8S_NODE_IP` env vars from the Downward API, the ClusterRole rules
`nodes/stats get`, `pods`/`namespaces`/`replicasets get list watch`, and the `k8sattributes` processor
with `filter.node_from_env_var` so each agent only watches pods on its own node). Read it once to see
the moving parts; install **one** of the two files, not both.

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/otel/cluster-values.yaml`

```yaml
mode: deployment
replicaCount: 1                    # exactly one: two would report the whole cluster twice
fullnameOverride: otel-cluster
presets:
  clusterMetrics: {enabled: true}  # k8s_cluster receiver + RBAC to read the whole API
config:
  receivers:
    k8s_cluster:
      collection_interval: 20s
      node_conditions_to_report: [Ready, MemoryPressure, DiskPressure, PIDPressure]   # → k8s.node.condition_* metrics
      allocatable_types_to_report: [cpu, memory]
  # processors / exporters / pipelines: the same pattern as the agent, receiver k8s_cluster
```

What the chart really renders (I ran `helm template`): it **renames components to the collector's
new names**. In the generated config and in the logs you'll see `otlp_http/gateway` (not
`otlphttp/gateway`) and the processor `k8s_attributes` (not `k8sattributes`), and the presets put
`k8s_attributes` **first** in the processor list. The objects it creates:

| Release | Objects (names from my render) |
|---|---|
| agent | ServiceAccount `otel`, ConfigMap `otel-agent`, ClusterRole `otel`, ClusterRoleBinding **`otel`**, DaemonSet `otel-agent` |
| cluster | ServiceAccount, ConfigMap, ClusterRole, ClusterRoleBinding, Service and Deployment, all `otel-cluster` |

Install both (release names are your choice; `fullnameOverride` fixes the object names anyway):

```powershell
helm upgrade --install otel-agent open-telemetry/opentelemetry-collector --version 0.178.2 -n observability `
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\agent-values.yaml
helm upgrade --install otel-cluster open-telemetry/opentelemetry-collector --version 0.178.2 -n observability `
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\cluster-values.yaml
kubectl -n observability rollout status ds/otel-agent --timeout=180s
kubectl -n observability rollout status deploy/otel-cluster --timeout=180s
kubectl -n observability get pods
#  clickhouse-0, otel-gateway-..., otel-agent-xxxxx, otel-cluster-...   all Running   ← expected
```

Check that metrics flow, at each hop:

```powershell
kubectl -n observability logs ds/otel-agent --tail=5          # debug exporter: "Metrics" ... "data points": N
kubectl -n observability logs deploy/otel-cluster --tail=5
kubectl -n observability logs deploy/otel-gateway --tail=20 | Select-String 'Metrics'
ch 'SHOW TABLES FROM otel'
#  otel_logs, otel_metrics_exponential_histogram, otel_metrics_gauge, otel_metrics_histogram,
#  otel_metrics_sum, otel_metrics_summary, otel_traces, ...     ← the metrics tables now matter
```

## Step 9. Cluster metrics in ClickHouse

The metric tables have one row per **data point**: `MetricName`, `Value`, `TimeUnix`, and two maps,
`ResourceAttributes` (who: cluster, node, namespace, pod, container) and `Attributes` (details of
the point). A **gauge** is a value at a time (memory now); a **sum** is a counter or total. Which
table a metric lands in depends on the receiver version, so **list the names first**:

```powershell
Get-Content day-18-monitoring-your-kubernetes-cluster\monitoring\queries\01-metric-names.sql | ch
```

Expected (not run), shortened:

```
+-tbl---+-MetricName------------------+-points-+
| gauge | k8s.pod.memory.working_set  |   1800 |
| gauge | k8s.pod.cpu.usage           |   1800 |
| gauge | k8s.container.restarts      |    600 |
| gauge | k8s.deployment.available    |    300 |
| gauge | k8s.deployment.desired      |    300 |
| gauge | k8s.node.condition_ready    |     30 |
| ...   |                             |        |
| sum   | k8s.node.cpu.time           |     30 |
| sum   | system.cpu.time             |    ... |
+-------+-----------------------------+--------+
```

Every later query assumes a name you've confirmed here. If `k8s.pod.cpu.usage` is missing but
`k8s.pod.cpu.utilization` exists, you have an older receiver: change the queries.

Then the rest, one by one (each file's first comment line says what it answers):

```powershell
$Q = 'day-18-monitoring-your-kubernetes-cluster\monitoring\queries'
Get-Content $Q\02-pod-memory-over-time.sql | ch            # one pod's memory per minute (edit the pod prefix in the file)
Get-Content $Q\03-top-memory-pods.sql | ch                 # top 10 pods by memory right now
Get-Content $Q\04-node-cpu-per-minute.sql | ch             # node CPU in cores per minute
Get-Content $Q\05-top5-pods-cpu-15m.sql | ch               # top 5 pods by CPU: average and p95 of the samples
Get-Content $Q\06-pods-restarted-today.sql | ch            # the shop-oom restart from Step 6 shows here
Get-Content $Q\07-replicas-desired-vs-available.sql | ch   # the hpa-demo scaling from Step 7 shows here
Get-Content $Q\08-filter-by-cluster.sql | ch               # one row per cluster, with last_seen
Get-Content $Q\09-storage-and-ttl.sql | ch                 # disk per table + the TTL line
```

A few patterns to learn from these files:

| Pattern | Meaning |
|---|---|
| `ResourceAttributes['k8s.pod.name']` | read one key from the map (who sent this point) |
| `LIKE 'shop-frontend%'` | pod names have random suffixes: match the prefix |
| `argMax(Value, TimeUnix)` | "the Value at the latest TimeUnix": the current value of a gauge |
| `max(Value) - min(Value)` on a counter | how much it went up in the window ("restarts today") |
| `quantile(0.95)(Value)` | the 95th percentile of the samples: "p95-ish" CPU |
| `round(x / 1048576, 1)` | bytes → MiB |

To change the pod in `02`, edit a copy, or replace on the fly (PowerShell's `-replace` is a regex):

```powershell
(Get-Content $Q\02-pod-memory-over-time.sql -Raw) -replace 'shop-frontend%', 'clickhouse%' | ch
```

**Query 10** (`10-simulated-second-cluster.sql`) copies the last 10 minutes of points and relabels
them `heyjob-simulated-b`, so `08` shows two clusters. It's fake data: delete it afterwards with the
command in its header comment:

```powershell
Get-Content $Q\10-simulated-second-cluster.sql | ch
Get-Content $Q\08-filter-by-cluster.sql | ch          # two rows now
ch "ALTER TABLE otel.otel_metrics_gauge DELETE WHERE ResourceAttributes['k8s.cluster.name'] = 'heyjob-simulated-b'"
```

(The last line passes SQL with **single** quotes inside **double** quotes as an argument to `ch`:
fine, because `ch` sends it on stdin, not as a program argument.)

## Step 10. Break the pipeline

The point: know which **log line** tells you which hop is broken. Two breaks to try:

**a) The gateway is gone.**

```powershell
kubectl -n observability scale deploy/otel-gateway --replicas=0
kubectl -n observability logs ds/otel-agent --tail=20
#  expected (not run): warnings like
#  ... "Exporting failed. Will retry the request after interval." ... "otlp_http/gateway" ...
#  ... dial tcp 10.96.x.y:4318: connect: connection refused
kubectl -n observability scale deploy/otel-gateway --replicas=1
```

The Service still exists (its IP resolves) but has no pods behind it, hence *connection refused*. The
agent **retries and queues** for a while, so a short outage loses nothing; a long one drops data
when the queue is full.

**b) The agent loses its permissions.** The agent's ClusterRoleBinding is named **`otel`** (not
`otel-agent`, see Step 8):

```powershell
kubectl delete clusterrolebinding otel
kubectl -n observability rollout restart ds/otel-agent
kubectl -n observability logs ds/otel-agent --tail=30
#  expected (not run): kubeletstats gets 403 Forbidden from the kubelet, and k8s_attributes logs
#  ... pods is forbidden: User "system:serviceaccount:observability:otel" cannot list resource "pods" ...

# restore: helm recreates everything the release should have
helm upgrade --install otel-agent open-telemetry/opentelemetry-collector --version 0.178.2 -n observability `
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\agent-values.yaml
kubectl -n observability rollout restart ds/otel-agent
```

Why not "save the YAML and apply it back"? `kubectl get -o yaml` includes `resourceVersion` and
`uid`; applying that to an object that no longer exists fails with *"resourceVersion should not be
set on objects to be created"*. Helm owns this object, so let Helm put it back. (If `helm upgrade`
says nothing changed and doesn't recreate it, `helm uninstall otel-agent -n observability` and
install again.)

## Step 11. Optional: a multi-node cluster

Only with memory to spare (each node is a full container with its own kubelet and containerd).

File: `day-18-monitoring-your-kubernetes-cluster/monitoring/kind-config-multinode.yaml`

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: heyjob-multi          # a DIFFERENT cluster: ai-ops-training is untouched
nodes:
  - role: control-plane
  - role: worker
  - role: worker            # no extraPortMappings: no Traefik on 8080, use port-forward
```

```powershell
docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' > $env:TEMP\stats-before.txt
kind create cluster --config day-18-monitoring-your-kubernetes-cluster\monitoring\kind-config-multinode.yaml
kubectl --context kind-heyjob-multi get nodes
kubectl --context kind-heyjob-multi create deployment spread --image=nginx:1.27-alpine --replicas=6
kubectl --context kind-heyjob-multi rollout status deploy/spread
kubectl --context kind-heyjob-multi get pods -o wide        # the NODE column shows the spread
docker stats --no-stream --format '{{.Name}} {{.MemUsage}}'
kind delete cluster --name heyjob-multi                     # remove it when done
```

`--context kind-heyjob-multi` makes each command talk to the new cluster; your default context stays
whatever `kind create` switched it to, so check `kubectl config current-context` afterwards and
switch back with `kubectl config use-context kind-ai-ops-training`. The control plane runs no app
pods (it has a taint), so the 6 pods land 3 + 3 on the two workers.

---

# Part D: Clean up

```powershell
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml --ignore-not-found
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\throttle-demo.yaml --ignore-not-found
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\oom-demo.yaml --ignore-not-found
kubectl delete ns quota-demo --ignore-not-found
kind delete cluster --name heyjob-multi        # if you made it
kubectl config use-context kind-ai-ops-training
```

**Keep** metrics-server and the two collectors: Days 19 and 20 read their metrics. To remove them
later: `helm uninstall otel-agent otel-cluster -n observability` and
`helm uninstall metrics-server -n kube-system`. Bring back what you scaled down in Part A when you
need it (`kubectl -n platform scale deploy/forgejo-runner --replicas=1`).

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `error: Metrics API not available` | metrics-server not ready yet, or not installed | wait a minute; `kubectl -n kube-system logs deploy/metrics-server` |
| metrics-server log: `x509: cannot validate certificate` | `--kubelet-insecure-tls` missing | install with `metrics-server-values.yaml` |
| HPA `TARGETS` `<unknown>/60%` | no metrics yet, or the pods have **no CPU request** | wait; check `resources.requests.cpu` |
| `kubectl run ... --overrides`: `error: Invalid JSON Patch` / `invalid character` | PowerShell 5.1 stripped the `"` | YAML on stdin with a here-string (Step 3) |
| here-string: `The string is missing the terminator: '@.` | `'@` isn't at the very start of its line | move it to column 0 |
| `"$PWD:/scripts"`: `Variable reference is not valid` | PowerShell reads `$PWD:` as a scope | `"${PWD}:/scripts"` |
| k6 in Docker: `dial tcp: lookup hello-py.localhost ... no such host` | inside the container `*.localhost` isn't your laptop | `BASE_URL=http://host.docker.internal:8080` + `HOST_HEADER=...` |
| k6 in Docker gets 404 from Traefik | no or wrong `HOST_HEADER` | set it to the Ingress host (`hpa.localhost`, `throttle.localhost`) |
| k6 exits with code 99 | a threshold failed | expected under throttling; read which one has `✗` |
| `/burn` fast, no throttling | limit not applied (old pod) or different path | `kubectl -n apps get deploy shop-throttle -o yaml`, look at `limits.cpu` |
| OOM demo: no restart, request just fails | the app runs under gunicorn (worker killed, master survives) | use the manifest's `command:` (app as PID 1) |
| `ImagePullBackOff` on the demos | `shop-observability:1.0` not loaded into kind | Day 17: `kind load docker-image shop-observability:1.0 --name ai-ops-training` |
| agent log: `403` / `forbidden` | ClusterRoleBinding missing or wrong ServiceAccount | `helm upgrade --install otel-agent ...` again |
| agent log: `connection refused` to `otel-gateway...:4318` | the gateway is down | `kubectl -n observability get deploy otel-gateway` |
| query returns nothing | metric name differs in your version | run `01-metric-names.sql`, adjust the name / the table (gauge vs sum) |
| `06-pods-restarted-today` empty after an OOM | `k8s.container.restarts` is in `otel_metrics_sum` in your version, or the restart happened before the collectors were installed | check `01`; cause a new restart |
| everything slow, pods `Pending` | Docker memory full | Part A1: scale down; `kubectl describe pod` shows `Insufficient memory` |

---

# Part F: Cheat sheet

```powershell
# Layers
docker info --format 'Memory: {{.MemTotal}} CPUs: {{.NCPU}}'
kubectl get nodes -o custom-columns='NAME:.metadata.name,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory'
kubectl describe node | Select-String 'Allocated resources' -Context 0,8
# metrics-server / top
helm upgrade --install metrics-server metrics-server/metrics-server --version 3.14.0 -n kube-system -f day-18-monitoring-your-kubernetes-cluster\monitoring\metrics-server-values.yaml
kubectl top nodes;  kubectl top pods -A --sort-by=cpu;  kubectl top pods -n apps --containers
# Evidence
kubectl -n apps exec deploy/NAME -- cat /sys/fs/cgroup/cpu.stat                   # throttling
kubectl -n apps describe pod POD | Select-String 'Last State' -Context 0,4        # OOMKilled, 137
kubectl -n apps describe hpa hpa-demo | Select-String 'New size'                   # scaling decisions
# k6 (installed / Docker)
k6 run -e BASE_URL=http://hpa.localhost:8080 -e 'TARGET_PATH=/burn?ms=30' -e MAX_VUS=20 load.js
docker run --rm -i -v "${PWD}:/scripts" grafana/k6 run -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hpa.localhost /scripts/load.js
# Collectors
helm upgrade --install otel-agent   open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\agent-values.yaml
helm upgrade --install otel-cluster open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\cluster-values.yaml
kubectl -n observability logs ds/otel-agent --tail=20
# ClickHouse
. .\heyjobs-labs\day17\ch.ps1
Get-Content day-18-monitoring-your-kubernetes-cluster\monitoring\queries\01-metric-names.sql | ch
# HPA watch with timestamps
while ($true) { "{0:HH:mm:ss}  {1}" -f (Get-Date), (kubectl -n apps get hpa hpa-demo --no-headers); Start-Sleep 15 }
```
