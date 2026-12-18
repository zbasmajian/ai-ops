# Day 18 tutorial: monitoring your Kubernetes cluster (limits, layers, cluster metrics in ClickHouse)

A step-by-step walkthrough you can do from zero. Every manifest is explained line by line, and every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md) (still written for PowerShell). My reference notes are in
[`LEARNING.md`](LEARNING.md).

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
- install metrics-server and use `kubectl top`, and run k6 load tests from the Command Prompt
- cause and diagnose CPU throttling and an OOMKill, with the exact evidence
- watch a HorizontalPodAutoscaler scale a Deployment
- run an **agent** collector (one per node) and a **cluster** collector (one per cluster) and query
  their metrics in ClickHouse

**All commands are for the Windows Command Prompt (`cmd.exe`).** No PowerShell, no Git Bash. Open
it with **Start → type `cmd` → Command Prompt**. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Checked on 2026-12-18** on Windows 10 + Docker Desktop (WSL limit 6 GB, 3 CPUs), kind cluster
`kind-ai-ops-training`, in `cmd.exe`. **Run for real, outputs below are real:** Steps 1 to 10 and the
clean-up: metrics-server 3.14.0 (v0.9.0), the quota, k6 (in Docker), throttling, an OOMKill, the HPA
scaling 1 → 4 → 1, the agent and cluster collectors (chart 0.178.2 → collector 0.163.2), all ten
`.sql` files, and both pipeline breaks. **Step 11 (a second, 3-node cluster) failed on my laptop**:
3 CPUs are not enough to boot it next to the main cluster. What happened is in Step 11.

**Time:** about 3 hours (the load tests are 4½ minutes each). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The layers that limit a container](#step-1-the-layers)
  - [Step 2. metrics-server and `kubectl top`](#step-2-metrics-server)
  - [Step 3. Requests, limits and a quota](#step-3-requests-limits-and-a-quota)
  - [Step 4. k6: a smoke test](#step-4-k6-a-smoke-test)
  - [Step 5. CPU throttling, on purpose](#step-5-cpu-throttling-on-purpose)
  - [Step 6. An OOMKill, on purpose](#step-6-an-oomkill-on-purpose)
  - [Step 7. The autoscaler](#step-7-the-autoscaler)
  - [Step 8. The agent and cluster collectors](#step-8-the-agent-and-cluster-collectors)
  - [Step 9. Cluster metrics in ClickHouse](#step-9-cluster-metrics-in-clickhouse)
  - [Step 10. Break the pipeline](#step-10-break-the-pipeline)
  - [Step 11. Optional: a multi-node cluster](#step-11-optional-a-multi-node-cluster)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- **Day 17 is running**: namespace `observability` with `clickhouse-0` and the `otel-gateway`
  collector, namespace `apps` with `shop-frontend` and `shop-backend`, and the image
  `shop-observability:1.0` loaded into kind (Day 17, Steps 1 to 6). Today reuses that image for the
  demos. Check:

  ```bat
  kubectl -n observability get pods
  kubectl -n apps get deploy shop-frontend shop-backend
  ```

- `helm`, `kubectl`, `kind`, `docker` (check with `where helm kubectl kind docker`).
- **k6**, the load-test tool. This tutorial runs it **from Docker**, with nothing to install (Step 4).
  If you prefer it installed: `winget install k6 --source winget`, open a new window, `k6 version`;
  then replace each `docker run ... grafana/k6 run ... /scripts/X.js` with `k6 run ... X.js` (and the
  `BASE_URL` with the `*.localhost` address, see Step 4).

## A1. Memory: what today adds, and what to switch off first

| New today | Requests → limit (from the manifests) | Notes |
|---|---|---|
| metrics-server | small (16 Mi in use) | stays installed for Days 19–21 |
| `otel-agent` (DaemonSet, 1 pod) | 96 Mi → 256 Mi | 90 Mi in use |
| `otel-cluster` (1 pod) | 96 Mi → 256 Mi | |
| `shop-throttle` | 96 Mi → 256 Mi | delete after Step 5 |
| `shop-oom` | 48 Mi → 64 Mi | delete after Step 9 |
| `hpa-demo` | 96 Mi → 256 Mi **per replica, up to 4** | delete after Step 7 |
| k6 in Docker | ~100–300 Mi while it runs | |
| Optional 3-node cluster (Step 11) | **+1.5 to 2.5 GB**, and CPU | see Step 11 |

With Day 17 and all of this running, my kind node used **3.0–3.3 GB of 5.8 GB**. Switch off first
(each line is undone with `--replicas=1`):

```bat
kubectl -n platform scale deploy/forgejo-runner --replicas=0
kubectl -n platform scale deploy/nexus --replicas=0
docker stats --no-stream
```

- line 1: the Day 10 runner + its Docker-in-Docker (limit 2 Gi);
- line 2: Nexus (Day 13, ~1 Gi);
- `docker stats`: the kind node's `MEM USAGE` is your whole cluster. Press nothing: `--no-stream`
  prints once and returns.

> Memory pressure on a laptop cluster looks like *every* pod getting slow at once, image pulls
> timing out and `kubectl` hanging. If that happens, scale things down before you debug anything else.

## A2. Helpers and files in `heyjobs-labs\day18`

Put the Day 17 and Day 18 helpers on `PATH` **once per Command Prompt window**:

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd;C:\Workspace\aiops-training\heyjobs-labs\day18\cmd
```

| File | What it does |
|---|---|
| [`..\day17\cmd\ch.cmd`](../day17/cmd/ch.cmd) | Day 17's `ch`: sends SQL to ClickHouse (Step 9) |
| [`cmd\watch-hpa.cmd`](cmd/watch-hpa.cmd) | the course's `watch kubectl get hpa`: one line every 15 s, with the time (Step 7) |
| [`quota-big-pod.yaml`](quota-big-pod.yaml), [`quota-big-cpu-pod.yaml`](quota-big-cpu-pod.yaml) | the two "too big" pods of Step 3, as files (the course writes them as inline JSON) |
| [`queries\02-pod-memory-over-time-param.sql`](queries/02-pod-memory-over-time-param.sql) | query 02 with the pod prefix as a parameter, so you don't edit the file (Step 9) |

## A3. Command Prompt rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `set NAME=value` (no spaces around `=`), read with `%NAME%` | Bash's `NAME=value` doesn't exist |
| 2 | `grep X` → `findstr X`; several words = **or**: `findstr "A B"`; a phrase: `findstr /c:"Last State"`; `/i` = ignore case | no `grep` in cmd |
| 3 | `grep -A8` (lines after a match) has no `findstr` equivalent | match the lines you want instead (several `/c:` work together) |
| 4 | `cat file \| program` → `program < file` | `<` feeds a file to stdin |
| 5 | `watch CMD` → a helper like [`watch-hpa.cmd`](cmd/watch-hpa.cmd), or `kubectl get ... -w` | no `watch` in cmd |
| 6 | `sleep 10` → `ping -n 11 127.0.0.1 > nul` (or `timeout /t 10` when typing) | `ping -n N` waits about N−1 seconds |
| 7 | Inline JSON (`--overrides='{"spec":...}'`) → a YAML **file** and `kubectl apply -f FILE` | cmd has no `'...'` quoting; `"{\"spec\":...}"` works but is unreadable |
| 8 | A `%` typed at the prompt is fine (`-w "%{time_total}"`); **in a `.cmd` file write `%%`** | in batch files `%` starts a variable |
| 9 | `$PWD` → `%CD%` (the current folder) | for `docker run -v "%CD%:/scripts"` |
| 10 | Long lines continue with `^` at the very end | Bash uses `\` |
| 11 | Two things at once (a load test **and** a watch) = **two Command Prompt windows** | each window runs one command at a time |

---

# Part B: The ideas

## B1. Five layers of limits

```
 Windows host            16 GB RAM, 4 CPUs              (systeminfo, %NUMBER_OF_PROCESSORS%)
  └─ WSL2 VM             6 GB, 3 CPUs                   (%USERPROFILE%\.wslconfig: memory=, processors=)
      └─ Docker Desktop  what `docker info` reports     (the VM's numbers: Docker can't use more)
          └─ kind node   a Docker CONTAINER             (no Docker limit by default: it sees the whole VM)
              └─ pod / container   requests + limits    (cgroups inside the node)
```

Each layer can only hand out what the layer above gave it. The kind node reports the VM's memory as
its **capacity**; the scheduler hands out **allocatable** (capacity minus a reserve, which kind sets
to zero). A pod that requests more than any node has free stays **Pending** forever.

## B2. Requests and limits

| | Request | Limit |
|---|---|---|
| Used by | the **scheduler**: "find a node with this much free" | the **kernel** (cgroups) while the container runs |
| CPU | a guaranteed share | a hard ceiling: above it the container is **paused** for the rest of each 100 ms period (**CFS throttling**): slow, not dead |
| Memory | a reservation | a hard ceiling: above it the kernel **kills** the process (**OOMKill**, exit code 137) |
| HPA | utilisation % = usage ÷ **request** | not used |

CPU is *compressible* (you can give less and things run slower). Memory is not (you can't take
memory back from a process without killing it). That one sentence explains Steps 5 and 6.

## B3. Two ways to see resource use

| | metrics-server + `kubectl top` | the collectors → ClickHouse (Step 8) |
|---|---|---|
| What | the latest CPU/memory per node and pod | node, pod, container metrics **and** cluster state (restarts, replicas, phases) |
| History | none: only "now" | as long as the TTL (3 days on Day 17's tables) |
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

```bat
systeminfo | findstr /c:"Total Physical Memory"
echo %NUMBER_OF_PROCESSORS%
type %USERPROFILE%\.wslconfig
docker info --format "Memory: {{.MemTotal}} bytes, CPUs: {{.NCPU}}"
docker inspect ai-ops-training-control-plane --format "Memory={{.HostConfig.Memory}} NanoCpus={{.HostConfig.NanoCpus}}"
```

Output (real):

```
Total Physical Memory:     16,276 MB
4
[wsl2]
memory=6GB
processors=3
swap=4GB
[experimental]
autoMemoryReclaim=gradual
Memory: 6216765440 bytes, CPUs: 3
Memory=0 NanoCpus=0
```

| Line | What it shows |
|---|---|
| `systeminfo \| findstr /c:"Total Physical Memory"` | the host's RAM (`systeminfo` takes a few seconds: it gathers everything, `findstr` keeps one line) |
| `echo %NUMBER_OF_PROCESSORS%` | the host's logical CPUs (Windows sets this variable for you) |
| `type %USERPROFILE%\.wslconfig` | the WSL2 VM's limits. **No file = WSL's default** (half your RAM, all CPUs). Mine: 6 GB, 3 CPUs |
| `docker info --format "..."` | a Go template: only those two fields. 6216765440 bytes = 5.79 GiB: the VM's 6 GB minus what its own kernel keeps |
| `docker inspect NODE --format "..."` | the Docker limit on the kind node container. **0 = none**: the node sees the whole VM |

Then what Kubernetes thinks:

```bat
kubectl get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.capacity.cpu,MEM:.status.capacity.memory,ALLOC_CPU:.status.allocatable.cpu,ALLOC_MEM:.status.allocatable.memory
kubectl describe node ai-ops-training-control-plane | findstr /c:"Allocated resources" /c:"Resource " /c:"  cpu  " /c:"  memory  "
kubectl -n apps get pod -l app=shop-frontend -o custom-columns=POD:.metadata.name,REQ_CPU:.spec.containers[*].resources.requests.cpu,REQ_MEM:.spec.containers[*].resources.requests.memory,LIM_MEM:.spec.containers[*].resources.limits.memory
```

Output (real):

```
NAME                            CPU   MEM         ALLOC_CPU   ALLOC_MEM
ai-ops-training-control-plane   3     6071060Ki   3           6071060Ki
Allocated resources:
  Resource           Requests      Limits
  cpu                1450m (48%)   0 (0%)
  memory             1762Mi (29%)  4180Mi (70%)
POD                              REQ_CPU   REQ_MEM   LIM_MEM
shop-frontend-6d99dc7d45-44swb   50m       96Mi      256Mi
```

| Piece | Meaning |
|---|---|
| `-o custom-columns=NAME:.path,...` | build your own table from JSON paths. No spaces and no quotes needed, so it's one plain argument |
| `capacity` vs `allocatable` | what the node has vs what the scheduler may hand out. Equal here: kind reserves nothing |
| `describe node \| findstr /c:"..." /c:"..."` | the course's `grep -A8 'Allocated resources'`: `findstr` can't show "the lines after", so ask for the four lines by their content |
| `Requests 1762Mi (29%)` | what pods have **reserved**: the scheduler's view |
| `Limits 4180Mi (70%)` | what they **may** use. Limits can add up to more than 100% (overcommit): fine until they all use it at once |

The node's memory capacity (6071060 Ki = 5.79 GiB) is the VM's 6 GB minus the VM kernel's share. CPU
is 3 at every layer below the host: nothing narrows it until a pod's own limit.

## Step 2. metrics-server

`kubectl top` and the HPA need **metrics-server**, which kind doesn't ship.

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\metrics-server-values.yaml`

```yaml
args:
  - --kubelet-insecure-tls        # kind's kubelets use self-signed certificates: don't verify them.
                                  # LOCAL ONLY. Real clusters have kubelet certificates signed by the
                                  # cluster CA, and production never turns this check off.
```

```bat
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/
helm repo update metrics-server
helm show values metrics-server/metrics-server --version 3.14.0 | findstr /r /c:"^defaultArgs" /c:"^args" /c:"^  - --"
helm upgrade --install metrics-server metrics-server/metrics-server --version 3.14.0 -n kube-system ^
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\metrics-server-values.yaml
kubectl -n kube-system rollout status deploy/metrics-server --timeout=600s
```

Output (real, shortened):

```
"metrics-server" has been added to your repositories
...Successfully got an update from the "metrics-server" chart repository
defaultArgs:
  - --cert-dir=/tmp
  - --kubelet-preferred-address-types=InternalIP,ExternalIP,Hostname
  - --kubelet-use-node-status-port
  - --metric-resolution=15s
args: []
Release "metrics-server" does not exist. Installing it now.
STATUS: deployed
  Chart version: 3.14.0
  App version:   0.9.0
deployment "metrics-server" successfully rolled out
```

| Piece | Meaning |
|---|---|
| `helm repo add NAME URL` / `helm repo update NAME` | register the chart repository, download its index |
| `helm show values CHART --version V` | print the chart's default settings (read them before you override them) |
| `findstr /r /c:"^defaultArgs" /c:"^args" /c:"^  - --"` | `/r` = the strings are regular expressions, `^` = start of line. The third keeps the indented `- --flag` lines (the course's `grep -A5`) |
| `helm upgrade --install REL CHART ... -f FILE` | install, or upgrade if it's already there (safe to re-run) |
| `^` at the end of a line | the command continues on the next line |
| `-n kube-system` | metrics-server traditionally lives there |

The chart **adds** your `args` to its `defaultArgs`, so the final command line has all five flags.
Wait about a minute (it needs two scrapes), then:

```bat
kubectl top nodes
kubectl top pods -A --sort-by=memory
kubectl top pods -n apps --containers
```

Output (real, `top pods -A` shortened):

```
NAME                            CPU(cores)   CPU(%)   MEMORY(bytes)   MEMORY(%)
ai-ops-training-control-plane   461m         15%      2763Mi          46%
NAMESPACE       NAME                                           CPU(cores)   MEMORY(bytes)
kube-system     kube-apiserver-ai-ops-training-control-plane   76m          462Mi
observability   clickhouse-0                                   137m         296Mi
platform        forgejo-5cdbd6d6b5-wm827                       2m           126Mi
observability   otel-gateway-69d67b6d44-r4hsk                  2m           100Mi
...
kube-system     metrics-server-995d47bd7-r6bks                 9m           16Mi
POD                              NAME   CPU(cores)   MEMORY(bytes)
shop-backend-86899d75cf-2r4bk    shop   2m           60Mi
shop-frontend-6d99dc7d45-44swb   shop   2m           48Mi
```

`error: Metrics API not available` in the first minute is normal. `m` = millicores (1000m = 1 CPU).
`--containers` splits each pod into its containers (the shop pods have one, `shop`).

> `kubectl top` shows the **working set** memory: what the kernel counts against the limit (it
> includes some file cache). That's the number that decides an OOMKill, so it's the right one to watch.

## Step 3. Requests, limits and a quota

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\quota-demo.yaml`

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

```bat
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\quota-demo.yaml
kubectl -n quota-demo describe resourcequota compute
```

Output (real):

```
namespace/quota-demo created
resourcequota/compute created
limitrange/defaults created
Name:            compute
Namespace:       quota-demo
Resource         Used  Hard
--------         ----  ----
limits.memory    0     1Gi
pods             0     5
requests.cpu     0     500m
requests.memory  0     512Mi
```

Now a pod that asks for too much. The course writes it as `kubectl run ... --overrides='{"spec":...}'`:
cmd has no single-quote quoting, so the pods are **files** here (rule 7).
[`quota-big-pod.yaml`](quota-big-pod.yaml) asks for 2 Gi of memory:

```yaml
apiVersion: v1
kind: Pod
metadata: {name: big, namespace: quota-demo}
spec:
  restartPolicy: Never
  containers:
    - name: big
      image: busybox:1.36
      command: ["sleep", "3600"]
      resources: {requests: {memory: 2Gi}}     # no limit given: the LimitRange will add 128Mi
```

```bat
kubectl apply -f heyjobs-labs\day18\quota-big-pod.yaml
```

Output (real):

```
The Pod "big" is invalid: spec.containers[0].resources.requests: Invalid value: "2Gi": must be less than or equal to memory limit of 128Mi
```

**Not** the quota message the course shows. The LimitRange gave the container its default memory
*limit* (128 Mi) first, and a request above its own limit is invalid, so the pod is refused before
the quota is even checked. Either way, nothing was created. To see the quota's own refusal, ask for
too much **CPU**, with a matching limit (the LimitRange has no CPU max):
[`quota-big-cpu-pod.yaml`](quota-big-cpu-pod.yaml), the same pod with
`resources: {requests: {cpu: "1"}, limits: {cpu: "1"}}`.

```bat
kubectl apply -f heyjobs-labs\day18\quota-big-cpu-pod.yaml
kubectl -n quota-demo get pods
kubectl delete ns quota-demo
```

Output (real):

```
Error from server (Forbidden): error when creating "heyjobs-labs\\day18\\quota-big-cpu-pod.yaml": pods "big-cpu" is forbidden: exceeded quota: compute, requested: requests.cpu=1, used: requests.cpu=0, limited: requests.cpu=500m
No resources found in quota-demo namespace.
namespace "quota-demo" deleted
```

Read it as: *requested* 1 CPU + *used* 0 > *limited* 500m. Both refusals happen at the API server,
**before** anything is scheduled.

## Step 4. k6: a smoke test

k6 runs a JavaScript file that describes "virtual users" (VUs) making requests, and prints a summary
with **thresholds** (pass/fail rules). The course has five scripts in
`day-18-monitoring-your-kubernetes-cluster\monitoring\k6\`:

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

The target is the Day 7 app `hello-py`. If you scaled it to 0 earlier, start it first:

```bat
kubectl -n apps scale deploy/hello-py --replicas=1
kubectl -n apps rollout status deploy/hello-py --timeout=300s
```

Then, from Docker:

```bat
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
docker run --rm -i -v "%CD%:/scripts" grafana/k6 run -q -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hello-py.localhost /scripts/smoke.js
echo exit code %ERRORLEVEL%
cd /d C:\Workspace\aiops-training
```

| Piece | Meaning |
|---|---|
| `-v "%CD%:/scripts"` | mount this folder (`%CD%` = the current folder) in the container at `/scripts` |
| `grafana/k6 run ... /scripts/smoke.js` | the k6 image's entry point is `k6`, so `run` is k6's subcommand. The first time, Docker downloads the image (~30 s) |
| `-q` | quiet: no progress bar. Without it k6 prints a `running (0m01.0s)...` line **every second** |
| `-e NAME=value` (after `run`) | a k6 environment variable, read in the script as `__ENV.NAME` |
| `BASE_URL=http://host.docker.internal:8080` | inside a container, `*.localhost` is the *container* itself, not your laptop. `host.docker.internal` is Docker Desktop's name for your laptop, where Traefik listens on 8080 |
| `HOST_HEADER=hello-py.localhost` | sent as the `Host` header, which is what Traefik routes on |
| `echo exit code %ERRORLEVEL%` | k6's exit code: **0** = all thresholds passed, **99** = at least one failed |

Output (real):

```
  █ THRESHOLDS

    checks
    ✓ 'rate>0.99' rate=100.00%

    http_req_duration
    ✓ 'p(95)<500' p(95)=114.24ms

    http_req_failed
    ✓ 'rate<0.01' rate=0.00%

  █ TOTAL RESULTS

    checks_total.......: 60      1.952188/s
    checks_succeeded...: 100.00% 60 out of 60
    checks_failed......: 0.00%   0 out of 60

    ✓ status is 200
    ✓ has a message

    HTTP
    http_req_duration..............: avg=22.35ms min=4.51ms med=9.03ms max=178.93ms p(90)=37.43ms p(95)=114.24ms
    http_req_failed................: 0.00%  0 out of 30
    http_reqs......................: 30     0.976094/s
exit code 0
```

How to read it: 30 requests in 30 s (1 VU, `sleep(1)` each), 2 checks each = 60 checks, all passed.
The `✓`/`✗` in front of each threshold is pass/fail.

**What failing looks like (real, my first try):** I ran it while `hello-py` was still scaled to 0.

```
    checks
    ✗ 'rate>0.99' rate=0.00%
    http_req_failed
    ✗ 'rate<0.01' rate=100.00%
time="..." level=error msg="thresholds on metrics 'checks, http_req_failed' have been crossed"
exit code 99
```

Every request failed (Traefik answered `503`: no pod behind the Service), and the exit code is 99.
That's how CI turns a load test into a red build: `if errorlevel 1` after the `docker run` line.

The course's other form works in cmd unchanged, because cmd has `<`: the script goes in on stdin
(`-` = "script on stdin"), with no folder mounted:

```bat
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
docker run --rm -i grafana/k6 run -q -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hello-py.localhost - < smoke.js
cd /d C:\Workspace\aiops-training
```

> The `✓`/`✗` and `█` may show as other characters in an old console font. Cosmetic: run
> `chcp 65001` once in the window, or ignore it.

## Step 5. CPU throttling, on purpose

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\throttle-demo.yaml` (the important part):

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

```bat
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\throttle-demo.yaml
kubectl -n apps rollout status deploy/shop-throttle --timeout=300s
curl.exe -s -w "  %{time_total}s\n" "http://throttle.localhost:8080/burn?ms=100"
```

Output (real):

```
deployment.apps/shop-throttle created
service/shop-throttle created
ingress.networking.k8s.io/shop-throttle created
deployment "shop-throttle" successfully rolled out
{"burned_ms":100}
  0.348993s
```

| Piece | Meaning |
|---|---|
| `-w "  %{time_total}s\n"` | after the body, print the total request time. curl itself turns `\n` into a newline |
| `"...?ms=100"` in double quotes | keeps cmd from reading `?` or `&` in a URL |

0.35 s for 100 ms of work, with nothing else going on. **Why not the ~1 s the course predicts:**
`/burn` (in the shop's `app.py`) loops until 100 ms of **wall-clock** time have passed, not until it
has had 100 ms of CPU. A pause from throttling still counts towards those 100 ms, so one request
only gets a few pauses longer. The real damage shows **under load**, when many requests share the
10 ms per 100 ms. Load it (5 VUs is plenty), in this window:

```bat
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
docker run --rm -i -v "%CD%:/scripts" grafana/k6 run -q -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=throttle.localhost -e "TARGET_PATH=/burn?ms=100" -e MAX_VUS=5 /scripts/load.js
echo exit code %ERRORLEVEL%
cd /d C:\Workspace\aiops-training
```

(`-e "TARGET_PATH=/burn?ms=100"`: the whole `NAME=value` in double quotes, for the `?`.)

While it runs (4½ minutes), open a **second Command Prompt** (`cd /d C:\Workspace\aiops-training`)
for the evidence. Wait a minute for the ramp-up, then:

```bat
kubectl -n apps exec deploy/shop-throttle -- cat /sys/fs/cgroup/cpu.stat
kubectl top pod -n apps -l app=shop-throttle
ping -n 11 127.0.0.1 > nul
kubectl -n apps exec deploy/shop-throttle -- cat /sys/fs/cgroup/cpu.stat
curl.exe -s -w "  %{time_total}s\n" "http://throttle.localhost:8080/burn?ms=100"
```

Output (real, about 75 s into the run):

```
usage_usec 5531486
user_usec 4061212
system_usec 1470273
nice_usec 0
nr_periods 756
nr_throttled 422
throttled_usec 28562820
nr_bursts 0
burst_usec 0
NAME                             CPU(cores)   MEMORY(bytes)
shop-throttle-74cb6556d9-4kqnk   78m          44Mi
usage_usec 7211059
...
nr_periods 927
nr_throttled 577
throttled_usec 41281837
...
{"burned_ms":100}
  0.638122s
```

`cpu.stat` is the kernel's own counter for this container's cgroup (cgroup v2, which Docker Desktop
uses). Compare the two readings, about 17 s apart:

| Counter | First | Second | Difference | Meaning |
|---|---|---|---|---|
| `nr_periods` | 756 | 927 | **171** | 100 ms periods in which the container wanted CPU |
| `nr_throttled` | 422 | 577 | **155** | periods in which it hit the limit and was **paused**: 155 of 171 = **91%** |
| `throttled_usec` | 28.6 s | 41.3 s | **12.7 s** | total time spent paused in those 17 s |
| `usage_usec` | 5.53 s | 7.21 s | **1.68 s** | CPU actually used: 1.68 s in ~17 s ≈ **100m**, the limit |

`kubectl top` shows 78m because it averages over its own window; the cgroup counters are exact.
The same `/burn?ms=100` now takes 0.64 s instead of 0.35 s. k6's summary when it ends (real):

```
  █ THRESHOLDS

    http_req_duration
    ✗ 'p(95)<500' p(95)=1.15s

    http_req_failed
    ✓ 'rate<0.01' rate=0.00%

  █ TOTAL RESULTS

    checks_succeeded...: 100.00% 1285 out of 1285
    ✓ status is 200
    http_req_duration..............: avg=577.21ms min=113.96ms med=484.15ms max=8.36s p(90)=934.85ms p(95)=1.15s
    http_req_failed................: 0.00%  0 out of 1285
time="..." level=error msg="thresholds on metrics 'http_req_duration' have been crossed"
exit code 99
```

**CPU at the limit + latency up (p95 1.15 s) + no errors (0 of 1285 failed) = throttling.** The fix
is one of: raise (or remove) the CPU limit, make the code cheaper, or scale out. Many teams set CPU
**requests** but no CPU **limits** for exactly this reason.

```bat
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\throttle-demo.yaml
```

## Step 6. An OOMKill, on purpose

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\oom-demo.yaml`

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

```bat
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\oom-demo.yaml
kubectl -n apps rollout status deploy/shop-oom --timeout=300s
```

There's no Ingress, so call it from **inside** the cluster: the shop-frontend pod has Python.

```bat
kubectl -n apps exec deploy/shop-frontend -- python -c "import urllib.request as u; print(u.urlopen('http://shop-oom/alloc?mb=100', timeout=10).read())"
```

(Double quotes around the Python code for cmd, single quotes inside it for Python: no escaping.)

Output (real, the traceback shortened):

```
Traceback (most recent call last):
  File "<string>", line 1, in <module>
  ...
http.client.RemoteDisconnected: Remote end closed connection without response
command terminated with exit code 1
```

The process that was answering was killed mid-request, so the connection just closed. The evidence:

```bat
kubectl -n apps get pods -l app=shop-oom
kubectl -n apps describe pod -l app=shop-oom | findstr /c:"Last State" /c:"Reason" /c:"Exit Code"
kubectl get events -n apps --sort-by=.lastTimestamp | findstr shop-oom
```

Output (real, 5 s after the kill, events shortened):

```
NAME                       READY   STATUS      RESTARTS   AGE
shop-oom-58f5f868d-rc6s4   0/1     OOMKilled   0          32s
    Last State:     Terminated
      Reason:       OOMKilled
      Exit Code:    137
  Type     Reason     Age               From               Message
9s    Warning   Unhealthy   pod/shop-oom-...   Readiness probe failed: ... connection reset by peer
6s    Normal    Pulled      pod/shop-oom-...   Container image "shop-observability:1.0" already present on machine ...
3s    Normal    Created     pod/shop-oom-...   Container created
2s    Normal    Started     pod/shop-oom-...   Container started
```

And 30 s later `kubectl -n apps get pods -l app=shop-oom`:

```
NAME                       READY   STATUS    RESTARTS      AGE
shop-oom-58f5f868d-rc6s4   1/1     Running   1 (33s ago)   58s
```

| Evidence | Meaning |
|---|---|
| `STATUS OOMKilled`, then `Running` with `RESTARTS 1` | the container died and the kubelet started it again in the **same** pod (same name) |
| `Last State: Terminated`, `Reason: OOMKilled` | the kernel killed it for crossing the memory limit |
| `Exit Code: 137` | 128 + 9: killed by signal 9 (SIGKILL). The process never got to say anything |
| events: `Readiness probe failed` | while it was dead, the probe couldn't reach it |
| the `findstr /c:"Reason"` line `Type Reason Age...` | the header of the Events table: `findstr` matches any line with the word |

If you repeat the call quickly the status may show `CrashLoopBackOff`: Kubernetes waits longer
between each restart. **Restarts + `OOMKilled` + exit 137 = memory limit.** The fix: raise the limit
if the app legitimately needs it, or find the leak / unbounded allocation.

**Keep `shop-oom` until Step 9**: you'll kill it once more there, while the collectors watch.

## Step 7. The autoscaler

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml` (the HPA part):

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
`desired = ceil(current × currentUtilisation / target)`. Example: 1 pod at 236% → `ceil(1 × 236/60) = 4`.

```bat
kubectl apply -f day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml
kubectl -n apps rollout status deploy/hpa-demo --timeout=300s
kubectl -n apps get hpa hpa-demo
```

Output (real):

```
deployment.apps/hpa-demo created
service/hpa-demo created
ingress.networking.k8s.io/hpa-demo created
horizontalpodautoscaler.autoscaling/hpa-demo created
deployment "hpa-demo" successfully rolled out
NAME       REFERENCE             TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
hpa-demo   Deployment/hpa-demo   cpu: <unknown>/60%   1         4         1          78s
```

`<unknown>` for the first minute or so: metrics-server hasn't measured the new pod yet.

**Second window**: the watch, with timestamps.

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day18\cmd
watch-hpa
```

What [`watch-hpa.cmd`](cmd/watch-hpa.cmd) does (stop it with **Ctrl+C**, then `Y`):

```bat
:loop
for /f "delims=" %%l in ('kubectl -n %NS% get hpa %HPA% --no-headers') do echo %time:~0,8%  %%l
ping -n 16 127.0.0.1 > nul
goto loop
```

| Piece | Meaning |
|---|---|
| `:loop` ... `goto loop` | repeat forever. cmd reads each line again on every pass, so `%time%` is the time **now** (in a one-line `for /l` loop it would be the same time on every line) |
| `for /f "delims=" %%l in ('...') do` | run the command, and for each line of its output... `"delims="` = keep the whole line |
| `%time:~0,8%` | the first 8 characters of the time: `10:47:15` |
| `ping -n 16 127.0.0.1 > nul` | wait ~15 s |
| `watch-hpa NAME NAMESPACE` | another HPA (the defaults are `hpa-demo` and `apps`) |

**First window**: the load (20 VUs on a CPU-heavy path), 4½ minutes:

```bat
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
docker run --rm -i -v "%CD%:/scripts" grafana/k6 run -q -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hpa.localhost -e "TARGET_PATH=/burn?ms=30" -e MAX_VUS=20 /scripts/load.js
echo exit code %ERRORLEVEL%
cd /d C:\Workspace\aiops-training
```

The watch window (real; the load started at about 10:46:50):

```
10:45:53  hpa-demo   Deployment/hpa-demo   cpu: <unknown>/60%   1     4     1     85s
10:46:09  hpa-demo   Deployment/hpa-demo   cpu: 4%/60%   1     4     1     101s
10:46:42  hpa-demo   Deployment/hpa-demo   cpu: 6%/60%   1     4     1     2m14s
10:46:58  hpa-demo   Deployment/hpa-demo   cpu: 236%/60%   1     4     1     2m30s
10:47:15  hpa-demo   Deployment/hpa-demo   cpu: 448%/60%   1     4     4     2m47s
10:47:32  hpa-demo   Deployment/hpa-demo   cpu: 144%/60%   1     4     4     3m4s
10:48:05  hpa-demo   Deployment/hpa-demo   cpu: <unknown>/60%   1     4     4     3m39s
10:48:39  hpa-demo   Deployment/hpa-demo   cpu: <unknown>/60%   1     4     4     4m11s
10:48:55  hpa-demo   Deployment/hpa-demo   cpu: 14%/60%   1     4     4     4m27s
10:49:11  hpa-demo   Deployment/hpa-demo   cpu: 325%/60%   1     4     4     4m43s
10:50:30  hpa-demo   Deployment/hpa-demo   cpu: 370%/60%   1     4     4     6m2s
10:51:17  hpa-demo   Deployment/hpa-demo   cpu: 221%/60%   1     4     4     6m49s
10:51:33  hpa-demo   Deployment/hpa-demo   cpu: 25%/60%   1     4     4     7m4s
10:52:04  hpa-demo   Deployment/hpa-demo   cpu: 4%/60%   1     4     4     7m38s
10:52:39  hpa-demo   Deployment/hpa-demo   cpu: 4%/60%   1     4     2     8m11s
10:53:11  hpa-demo   Deployment/hpa-demo   cpu: 2%/60%   1     4     1     8m42s
```

How to read it:

- **10:46:58**: one pod at 236% of its request. `ceil(1 × 236/60) = 4`, so the next line shows
  **4 replicas** (the maximum) within 17 s.
- **10:48:05 to 10:48:39**: `<unknown>`. The four pods were so busy that their readiness probes timed
  out (see below), and the HPA ignores pods that aren't Ready.
- **10:49 to 10:51**: 4 pods share the load at 290–370% of *their request* each. The HPA would like
  more (`ceil(4 × 370/60) = 25`) but `maxReplicas: 4` stops it. One node with 3 CPUs can't give more
  anyway.
- **10:51:33**: the load ramps down; CPU drops to 25%, then 4%.
- **10:52:39 → 10:53:11**: after the 60 s stabilisation window, 4 → 2 → 1.

The HPA's own reasons (real):

```bat
kubectl -n apps describe hpa hpa-demo | findstr /c:"New size"
```

```
  Normal   SuccessfulRescale  6m30s  horizontal-pod-autoscaler  New size: 4; reason: cpu resource utilization (percentage of request) above target
  Normal   SuccessfulRescale  74s    horizontal-pod-autoscaler  New size: 2; reason: All metrics below target
  Normal   SuccessfulRescale  42s    horizontal-pod-autoscaler  New size: 1; reason: All metrics below target
```

k6's summary (real):

```
    http_req_duration
    ✗ 'p(95)<500' p(95)=1.58s
    http_req_failed
    ✗ 'rate<0.01' rate=3.70%
    ✗ status is 200
      ↳  96% — ✓ 6270 / ✗ 241
exit code 99
```

**241 requests failed (3.7%).** The events say why:

```bat
kubectl -n apps get events --sort-by=.lastTimestamp | findstr hpa-demo | findstr "Unhealthy Failed"
```

```
Warning   Unhealthy                pod/hpa-demo-...-d5wln   Readiness probe failed: Get "http://10.244.0.48:8080/healthz": context deadline exceeded (Client.Timeout exceeded while awaiting headers)
Warning   Unhealthy                pod/hpa-demo-...-2bgkj   Readiness probe failed: ... context deadline exceeded ...
Warning   Unhealthy                pod/hpa-demo-...-7cld4   Readiness probe failed: ... context deadline exceeded ...
Warning   Unhealthy                pod/hpa-demo-...-cbpgl   Readiness probe failed: ... context deadline exceeded ...
Warning   FailedGetResourceMetric  horizontalpodautoscaler/hpa-demo   failed to get cpu utilization: did not receive metrics for targeted pods (pods might be unready)
```

All four pods failed their readiness probe (1 s timeout) at the same moment, around 10:48, so for a
short time **no** pod was Ready: Traefik had nowhere to send requests and answered with errors. That's
a real lesson: **a probe that shares the CPU with the work fails exactly when the work is heavy**,
and scaling doesn't help when every pod is on one full node. Real fixes: a longer probe timeout,
more nodes, a CPU limit that leaves room, or a cheaper `/burn`.

Stop the watch window with **Ctrl+C**, `Y`. Then delete the demo:

```bat
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml
```

Why scaling isn't instant: metrics-server measures every 15 s, the HPA decides every 15 s, a new pod
needs a few seconds to become Ready, and scale-down waits for the stabilisation window.

## Step 8. The agent and cluster collectors

Both use the Day 17 chart. **They send to the Day 17 gateway**, which writes to ClickHouse.

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\otel\agent-values.yaml`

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

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\otel\cluster-values.yaml`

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

```bat
helm upgrade --install otel-agent open-telemetry/opentelemetry-collector --version 0.178.2 -n observability ^
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\agent-values.yaml
helm upgrade --install otel-cluster open-telemetry/opentelemetry-collector --version 0.178.2 -n observability ^
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\cluster-values.yaml
kubectl -n observability rollout status ds/otel-agent --timeout=600s
kubectl -n observability rollout status deploy/otel-cluster --timeout=600s
kubectl -n observability get pods
```

Output (real, shortened):

```
Release "otel-agent" does not exist. Installing it now.
STATUS: deployed
NOTES:
[DEPRECATION] Exporter 'otlphttp' has been renamed to 'otlp_http'. Your config has been automatically rewritten for this release. ...
[DEPRECATION] Pipeline 'metrics' references renamed exporter 'otlphttp'. It has been automatically rewritten to 'otlp_http' ...
Release "otel-cluster" does not exist. Installing it now.
STATUS: deployed
(the same two notes)
daemon set "otel-agent" successfully rolled out
deployment "otel-cluster" successfully rolled out
NAME                            READY   STATUS    RESTARTS   AGE
clickhouse-0                    1/1     Running   0          28m
otel-agent-2zj94                1/1     Running   0          31s
otel-cluster-5fccbfc6c8-9hqsf   1/1     Running   0          24s
otel-gateway-69d67b6d44-r4hsk   1/1     Running   0          26m
```

The `[DEPRECATION]` notes are the chart telling you that the collector renamed `otlphttp` to
`otlp_http`. It rewrites the name for you **this time**, so nothing is broken; in the logs and the
rendered config you'll see `otlp_http/gateway`. (The presets also put the processor
`k8s_attributes` first in the list.) The objects each release creates:

| Release | Objects |
|---|---|
| agent | ServiceAccount `otel`, ConfigMap `otel-agent`, ClusterRole `otel`, ClusterRoleBinding **`otel`**, DaemonSet `otel-agent` |
| cluster | ServiceAccount, ConfigMap, ClusterRole, ClusterRoleBinding, Service and Deployment, all `otel-cluster` |

Check that metrics flow, at each hop. Wait a minute, then:

```bat
kubectl -n observability logs ds/otel-agent --tail=3
kubectl -n observability logs deploy/otel-cluster --tail=3
kubectl -n observability logs deploy/otel-gateway --tail=20 | findstr Metrics
ch "SHOW TABLES FROM otel"
```

Output (real; one log line of each, the `resource` part cut):

```
2026-12-18T18:54:50.156Z  info  Metrics  {... "otelcol.component.id": "debug", "otelcol.signal": "metrics", "resource metrics": 52, "metrics": 561, "data points": 722}
2026-12-18T18:54:56.189Z  info  Metrics  {... "otelcol.component.id": "debug", "otelcol.signal": "metrics", "resource metrics": 98, "metrics": 226, "data points": 226}
2026-12-18T18:54:50.894Z  info  Metrics  {... "k8s.pod.name": "otel-gateway-69d67b6d44-r4hsk", ... "data points": 722}
   +-name-------------------------------+
1. | otel_logs                          |
2. | otel_metrics_exponential_histogram |
3. | otel_metrics_gauge                 |
4. | otel_metrics_histogram             |
5. | otel_metrics_sum                   |
6. | otel_metrics_summary               |
7. | otel_traces                        |
8. | otel_traces_trace_id_ts            |
9. | otel_traces_trace_id_ts_mv         |
   +------------------------------------+
```

| Hop | What the line says |
|---|---|
| agent, every 10 s | 722 data points (CPU, memory, filesystem, network... of the node, 50 pods and their containers) |
| cluster, every 20 s | 226 data points (one per object: pod phases, restarts, replicas, node conditions) |
| gateway | the **same** batches arrive (722): the hop agent → gateway works |
| `SHOW TABLES` | the gateway's ClickHouse exporter created the `otel_metrics_*` tables on Day 17; they're filling now |

## Step 9. Cluster metrics in ClickHouse

The metric tables have one row per **data point**: `MetricName`, `Value`, `TimeUnix`, and two maps,
`ResourceAttributes` (who: cluster, node, namespace, pod, container) and `Attributes` (details of
the point). A **gauge** is a value at a time (memory now); a **sum** is a counter or total.

**First, kill `shop-oom` once more**, now that the collectors are watching (the Step 6 restart
happened before they existed, and query 06 counts only restarts it saw):

```bat
kubectl -n apps exec deploy/shop-frontend -- python -c "import urllib.request as u; print(u.urlopen('http://shop-oom/alloc?mb=100', timeout=10).read())" 2>nul
```

(`2>nul` hides the traceback this time.) Wait a minute or two for the next scrapes. Which table a
metric lands in depends on the receiver version, so **list the names first**:

```bat
set Q=day-18-monitoring-your-kubernetes-cluster\monitoring\queries
ch < %Q%\01-metric-names.sql
```

Output (real, 85 rows, shortened):

```
    +-tbl---+-MetricName----------------------------+-points-+
 1. | gauge | system.cpu.load_average.1m            |     19 |
 3. | gauge | k8s.namespace.phase                   |     88 |
 8. | gauge | k8s.pod.memory.working_set            |    229 |
11. | gauge | k8s.hpa.desired_replicas              |      8 |
19. | gauge | k8s.deployment.available              |    136 |
20. | gauge | k8s.node.cpu.usage                    |      9 |
28. | gauge | k8s.node.condition_ready              |      8 |
29. | gauge | k8s.pod.phase                         |    184 |
42. | gauge | k8s.pod.cpu.usage                     |    206 |
53. | gauge | k8s.deployment.desired                |    136 |
61. | gauge | k8s.container.restarts                |    184 |
...
70. | sum   | k8s.pod.cpu.time                      |    229 |
73. | sum   | system.cpu.time                       |    152 |
85. | sum   | k8s.node.cpu.time                     |     10 |
    +-tbl---+-MetricName----------------------------+-points-+
```

Every later query uses a name confirmed here: `k8s.pod.cpu.usage`, `k8s.pod.memory.working_set`,
`k8s.container.restarts` and `k8s.deployment.desired/available` are all in **gauge** in this version.
(If `k8s.pod.cpu.usage` were missing but `k8s.pod.cpu.utilization` existed, you'd have an older
receiver and would change the queries.) Then the rest, one by one (each file's first comment line
says what it answers):

```bat
ch < %Q%\02-pod-memory-over-time.sql
ch < %Q%\03-top-memory-pods.sql
ch < %Q%\04-node-cpu-per-minute.sql
ch < %Q%\05-top5-pods-cpu-15m.sql
ch < %Q%\06-pods-restarted-today.sql
ch < %Q%\07-replicas-desired-vs-available.sql
ch < %Q%\08-filter-by-cluster.sql
ch < %Q%\09-storage-and-ttl.sql
```

Output (real, about 4 minutes after the collectors started, so only a few minutes of history):

```
   +--------------minute-+-memory_mib-+                                  ← 02: shop-frontend's memory
1. | 2026-12-18 18:54:00 |       48.7 |
2. | 2026-12-18 18:55:00 |         49 |
3. | 2026-12-18 18:56:00 |       50.1 |
4. | 2026-12-18 18:57:00 |       50.1 |
   +---------------------+------------+
    +-namespace-----+-pod---------------------------------------------------+-memory_mib-+   ← 03
 1. | kube-system   | kube-apiserver-ai-ops-training-control-plane          |      467.2 |
 2. | observability | clickhouse-0                                          |      441.1 |
 3. | platform      | forgejo-5cdbd6d6b5-wm827                              |      121.3 |
 ...
10. | apps          | shop-backend-86899d75cf-2r4bk                         |       58.1 |
   +--------------minute-+-node--------------------------+-cpu_cores-+   ← 04: node CPU, in cores
1. | 2026-12-18 18:54:00 | ai-ops-training-control-plane |     1.177 |
 ...
4. | 2026-12-18 18:57:00 | ai-ops-training-control-plane |     1.039 |
   +-namespace-----+-pod------------------------------------------+-avg_cores-+-p95_cores-+   ← 05
1. | observability | clickhouse-0                                 |     0.278 |     0.381 |
2. | kube-system   | kube-apiserver-ai-ops-training-control-plane |     0.133 |     0.166 |
3. | openbao       | openbao-0                                    |     0.108 |     0.155 |
4. | apps          | shop-oom-58f5f868d-rc6s4                     |     0.016 |     0.082 |
5. | kube-system   | etcd-ai-ops-training-control-plane           |     0.075 |     0.082 |
   +-namespace-+-pod----------------------+-container-+-restarts_today-+   ← 06: the kill from above
1. | apps      | shop-oom-58f5f868d-rc6s4 | shop      |              1 |
    +--------------minute-+-deployment----+-MetricName---------------+-replicas-+   ← 07 (42 rows)
13. | 2026-12-18 18:54:00 | hello-py      | k8s.deployment.available |        1 |
14. | 2026-12-18 18:54:00 | hello-py      | k8s.deployment.desired   |        1 |
19. | 2026-12-18 18:54:00 | hpa-demo      | k8s.deployment.available |        1 |
 ...
   +-cluster---------+-points_last_hour-+-----------last_seen-+   ← 08
1. | ai-ops-training |             6297 | 2026-12-18 18:57:01 |
   +-table-------------------+-on_disk---+-rows-+   ← 09: storage...
1. | otel_metrics_gauge      | 58.58 KiB | 6297 |
2. | otel_metrics_sum        | 44.87 KiB | 3854 |
3. | otel_traces             | 39.56 KiB |  760 |
4. | otel_traces_trace_id_ts | 17.67 KiB |  706 |
5. | otel_logs               | 11.53 KiB |   60 |
   ...and the table's CREATE statement, ending in:
TTL toDateTime(TimeUnix) + toIntervalDay(3)
```

What to notice:

- **06** found the restart: `max(Value) - min(Value)` of the restart counter today = 1. (The pod's
  counter is really 2; the first restart happened before the collectors existed, so it's in both
  `max` and `min`.)
- **07** shows `hpa-demo` at 1/1 only: its scaling (Step 7) happened before Step 8. To see the
  scaling in ClickHouse, do Step 7 **after** Step 8 (07 looks back 30 minutes). The times are UTC
  (18:54), while `watch-hpa` showed local time (10:54).
- **09**: the `TTL ... + toIntervalDay(3)` line is why history lasts 3 days.

A few patterns to learn from these files:

| Pattern | Meaning |
|---|---|
| `ResourceAttributes['k8s.pod.name']` | read one key from the map (who sent this point) |
| `LIKE 'shop-frontend%'` | pod names have random suffixes: match the prefix |
| `argMax(Value, TimeUnix)` | "the Value at the latest TimeUnix": the current value of a gauge |
| `max(Value) - min(Value)` on a counter | how much it went up in the window ("restarts today") |
| `quantile(0.95)(Value)` | the 95th percentile of the samples: "p95-ish" CPU |
| `round(x / 1048576, 1)` | bytes → MiB |

**Another pod in 02**, without editing the file:
[`queries\02-pod-memory-over-time-param.sql`](queries/02-pod-memory-over-time-param.sql) is the same
query with `LIKE concat({pod:String}, '%')`, and `ch --param` fills it in:

```bat
ch --param pod clickhouse < heyjobs-labs\day18\queries\02-pod-memory-over-time-param.sql
```

Output (real):

```
   +--------------minute-+-memory_mib-+
1. | 2026-12-18 18:54:00 |      433.1 |
2. | 2026-12-18 18:55:00 |      474.7 |
3. | 2026-12-18 18:56:00 |      448.2 |
4. | 2026-12-18 18:57:00 |      441.1 |
   +---------------------+------------+
```

**Query 10** (`10-simulated-second-cluster.sql`) copies the last 10 minutes of points and relabels
them `heyjob-simulated-b`, so `08` shows two clusters. It's fake data: delete it afterwards with the
command in its header comment:

```bat
ch < %Q%\10-simulated-second-cluster.sql
ch < %Q%\08-filter-by-cluster.sql
ch "ALTER TABLE otel.otel_metrics_gauge DELETE WHERE ResourceAttributes['k8s.cluster.name'] = 'heyjob-simulated-b'"
ch < %Q%\08-filter-by-cluster.sql
```

Output (real):

```
   +-cluster------------+-points_last_hour-+-----------last_seen-+
1. | ai-ops-training    |             6526 | 2026-12-18 18:57:11 |
2. | heyjob-simulated-b |             6526 | 2026-12-18 18:57:11 |
   +--------------------+------------------+---------------------+
   +-cluster---------+-points_last_hour-+-----------last_seen-+
1. | ai-ops-training |             6526 | 2026-12-18 18:57:11 |
   +-----------------+------------------+---------------------+
```

The `ALTER` line is SQL with single quotes inside cmd's double quotes, given to `ch` as its argument
(Day 17, rule 3). Done with the OOM demo:

```bat
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\oom-demo.yaml
```

## Step 10. Break the pipeline

The point: know which **log line** tells you which hop is broken. Two breaks to try.

**a) The gateway is gone.**

```bat
kubectl -n observability scale deploy/otel-gateway --replicas=0
ping -n 41 127.0.0.1 > nul
kubectl -n observability logs ds/otel-agent --since=40s | findstr /c:"Exporting failed"
kubectl -n observability scale deploy/otel-gateway --replicas=1
kubectl -n observability rollout status deploy/otel-gateway --timeout=300s
```

Output (real; 14 lines like this one in 40 s, the `resource` part cut):

```
deployment.apps/otel-gateway scaled
2026-12-18T18:57:40.350Z  info  internal/retry_sender.go:136  Exporting failed. Will retry the request after interval.  {... "error": "failed to make an HTTP request: Post \"http://otel-gateway.observability:4318/v1/metrics\": dial tcp 10.96.134.44:4318: connect: connection refused", "interval": "3.888542479s"}
...
deployment.apps/otel-gateway scaled
deployment "otel-gateway" successfully rolled out
```

| Piece of the line | Meaning |
|---|---|
| `retry_sender` ... `Will retry` | the agent **keeps** the batch and tries again: a short outage loses nothing |
| `Post "http://otel-gateway.observability:4318/v1/metrics"` | which hop: agent → gateway, OTLP/HTTP, metrics |
| `dial tcp 10.96.134.44:4318: connect: connection refused` | the name resolved (the Service still exists) but no pod is behind it |
| `"interval": "3.88..."` | it waits longer after each failure (back-off). A long outage fills the queue and drops data |

**b) The agent loses its permissions.** The agent's ClusterRoleBinding is named **`otel`** (not
`otel-agent`, see Step 8):

```bat
kubectl get clusterrolebinding otel
kubectl delete clusterrolebinding otel
kubectl -n observability rollout restart ds/otel-agent
kubectl -n observability rollout status ds/otel-agent --timeout=300s
ping -n 46 127.0.0.1 > nul
kubectl -n observability logs ds/otel-agent --tail=40 | findstr /i "forbidden failed"
```

Output (real, shortened):

```
NAME   ROLE               AGE
otel   ClusterRole/otel   4m46s
clusterrolebinding.rbac.authorization.k8s.io "otel" deleted
daemonset.apps/otel-agent restarted
daemon set "otel-agent" successfully rolled out
E1218 18:59:07.635347  1 reflector.go:227] "Failed to watch" err="failed to list *v1.Pod: pods is forbidden: User \"system:serviceaccount:observability:otel\" cannot list resource \"pods\" in API group \"\" at the cluster scope" ...
E1218 18:59:22.205151  1 reflector.go:227] "Failed to watch" err="failed to list *v1.PartialObjectMetadata: namespaces \"kube-system\" is forbidden: User \"system:serviceaccount:observability:otel\" cannot list resource \"namespaces\" ..."
2026-12-18T18:59:23.196Z  error  kubeletstatsreceiver@v0.163.0/scraper.go:108  call to /stats/summary endpoint failed  {...}
2026-12-18T18:59:23.199Z  error  scraperhelper@v0.163.0/obs_metrics.go:61  Error scraping metrics  {...}
```

Two different components complain: `k8s_attributes` can't list pods and namespaces (**forbidden**,
from the API server), and `kubeletstats` can't read `/stats/summary` from the kubelet. Both say the
same thing: **the ServiceAccount `observability:otel` has no permissions**. Restore it with Helm,
which puts back everything the release should have:

```bat
helm upgrade --install otel-agent open-telemetry/opentelemetry-collector --version 0.178.2 -n observability ^
  -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\agent-values.yaml
kubectl get clusterrolebinding otel
kubectl -n observability rollout restart ds/otel-agent
kubectl -n observability rollout status ds/otel-agent --timeout=300s
kubectl -n observability logs ds/otel-agent --tail=2
```

Output (real, shortened):

```
Release "otel-agent" has been upgraded. Happy Helming!
REVISION: 2
NAME   ROLE               AGE
otel   ClusterRole/otel   1s
daemon set "otel-agent" successfully rolled out
2026-12-18T19:00:16.953Z  info  Metrics  {... "data points": 722}
```

The binding is back (`AGE 1s`) and the agent sends again. Why not "save the YAML and apply it back"?
`kubectl get -o yaml` includes `resourceVersion` and `uid`; applying that to an object that no longer
exists fails with *"resourceVersion should not be set on objects to be created"*. Helm owns this
object, so let Helm put it back.

## Step 11. Optional: a multi-node cluster

Only with memory **and CPU** to spare: each node is a full container with its own kubelet and
containerd, and all of them boot at the same moment.

File: `day-18-monitoring-your-kubernetes-cluster\monitoring\kind-config-multinode.yaml`

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: heyjob-multi          # a DIFFERENT cluster: ai-ops-training is untouched
nodes:
  - role: control-plane
  - role: worker
  - role: worker            # no extraPortMappings: no Traefik on 8080, use port-forward
```

```bat
docker stats --no-stream --format "{{.Name}} {{.MemUsage}}" > %TEMP%\stats-before.txt
kind create cluster --config day-18-monitoring-your-kubernetes-cluster\monitoring\kind-config-multinode.yaml
kubectl --context kind-heyjob-multi get nodes
kubectl --context kind-heyjob-multi create deployment spread --image=nginx:1.27-alpine --replicas=6
kubectl --context kind-heyjob-multi rollout status deploy/spread --timeout=600s
kubectl --context kind-heyjob-multi get pods -o wide
type %TEMP%\stats-before.txt
docker stats --no-stream --format "{{.Name}} {{.MemUsage}}"
kind delete cluster --name heyjob-multi
kubectl config use-context kind-ai-ops-training
```

What it should do: three nodes `Ready`; the control plane runs no app pods (it has a taint), so the
6 nginx pods land 3 + 3 on the two workers (the `NODE` column of `get pods -o wide`); the second
`docker stats` shows three more containers. `--context kind-heyjob-multi` makes each command talk to
the new cluster; `kind create` also switches your default context to it, hence the last line.

**What happened on my laptop (real; 3 CPUs, with the main cluster running):** it failed, twice:

```
Creating cluster "heyjob-multi" ...
 ✓ Ensuring node image (kindest/node:v1.37.0)
 ✗ Preparing nodes 📦 📦 📦
Deleted nodes: ["heyjob-multi-control-plane" "heyjob-multi-worker2" "heyjob-multi-worker"]
ERROR: failed to create cluster: could not find a log line that matches "Reached target .*Multi-User System.*|detected cgroup v1"
```

kind gives each new node a fixed time to boot. With `--retain` (keep the nodes when it fails) and
`docker logs heyjob-multi-worker`, the nodes were still busy with
`Job ldconfig.service/start running (19s / no limit)`, and all three **did** reach
`Multi-User System` about 30 s later, after kind had given up. It wasn't the inotify limit (the
usual cause; it was 8192 here). A **2-node** cluster (1 worker) booted, but then
`kubeadm init` failed: the new control plane didn't become healthy in time. Both are the same
problem: **not enough CPU** for a second cluster while the first one is busy.

If yours fails the same way, the options are: more CPUs for WSL (`processors=` in
`%USERPROFILE%\.wslconfig`, then `wsl --shutdown` and restart Docker Desktop), or skip this step:
the ideas (DaemonSet = one pod per node, the scheduler spreads pods, a taint keeps them off the
control plane) are what matter. Afterwards, check that nothing was left behind:

```bat
kind delete cluster --name heyjob-multi
kind get clusters
kubectl config current-context
```

`kind get clusters` should list `ai-ops-training` (and any other cluster you already had), and the
context should be `kind-ai-ops-training`.

---

# Part D: Clean up

```bat
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml --ignore-not-found
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\throttle-demo.yaml --ignore-not-found
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\oom-demo.yaml --ignore-not-found
kubectl delete ns quota-demo --ignore-not-found
kind delete cluster --name heyjob-multi
kubectl config use-context kind-ai-ops-training
```

`--ignore-not-found`: no error for what you already deleted in the steps, so the block is safe to
run any time. (Tested: the Day 7 hello apps and the shop stayed.)

**Keep** metrics-server and the two collectors: Days 19 and 20 read their metrics. To remove them
later: `helm uninstall otel-agent otel-cluster -n observability` and
`helm uninstall metrics-server -n kube-system`. Bring back what you scaled down in Part A when you
need it (`kubectl -n platform scale deploy/forgejo-runner --replicas=1`, the same for `nexus`).

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `error: Metrics API not available` | metrics-server not ready yet, or not installed | wait a minute; `kubectl -n kube-system logs deploy/metrics-server` |
| metrics-server log: `x509: cannot validate certificate` | `--kubelet-insecure-tls` missing | install with `metrics-server-values.yaml` |
| HPA `TARGETS` `<unknown>/60%` | no metrics yet, the pods have **no CPU request**, or the pods aren't Ready | wait; check `resources.requests.cpu`; `kubectl -n apps get pods` |
| `Invalid value: "2Gi": must be less than or equal to memory limit of 128Mi` | the LimitRange's default limit, applied before the quota | expected (Step 3); use the CPU pod to see the quota message |
| `findstr` finds nothing in a multi-word search | `findstr "A B"` means A **or** B; a phrase needs `/c:` | `findstr /c:"Last State"` |
| k6 in Docker: `dial tcp: lookup hello-py.localhost ... no such host` | inside the container `*.localhost` isn't your laptop | `BASE_URL=http://host.docker.internal:8080` + `HOST_HEADER=...` |
| k6 in Docker: every request fails, `http_req_failed 100%` | the target has no pods (e.g. `hello-py` scaled to 0) or a wrong `HOST_HEADER` | `kubectl -n apps get deploy`; set `HOST_HEADER` to the Ingress host |
| k6 prints a line every second | no `-q` | add `-q` after `run` |
| k6 exits with code 99 | a threshold failed | expected under throttling and in Step 7; read which one has `✗` |
| `/burn` fast, no throttling under load | limit not applied (old pod) or different path | `kubectl -n apps get deploy shop-throttle -o yaml \| findstr cpu` |
| Step 7: some requests fail, pods `Unhealthy` | readiness probes time out on a full CPU | expected on one small node (Step 7); fewer VUs, or a smaller `ms=` |
| `watch-hpa` is not recognized | the `day18\cmd` folder isn't on `PATH` in this window | Part A2 |
| OOM demo: no restart, request just fails | the app runs under gunicorn (worker killed, master survives) | use the manifest's `command:` (app as PID 1) |
| `ImagePullBackOff` on the demos | `shop-observability:1.0` not loaded into kind | Day 17: `kind load docker-image shop-observability:1.0 --name ai-ops-training` |
| agent log: `forbidden` / `/stats/summary endpoint failed` | ClusterRoleBinding `otel` missing or wrong ServiceAccount | `helm upgrade --install otel-agent ...` again (Step 10b) |
| agent log: `connection refused` to `otel-gateway...:4318` | the gateway is down | `kubectl -n observability get deploy otel-gateway` |
| query returns nothing | metric name differs in your version, or too little history yet | run `01-metric-names.sql`, adjust the name / the table (gauge vs sum); wait a few minutes |
| `06-pods-restarted-today` empty after an OOM | the restart happened before the collectors were installed | kill it again after Step 8 (Step 9) |
| `kind create cluster`: `could not find a log line that matches "Reached target..."` | the new nodes boot too slowly (CPU) | Step 11: more CPUs for WSL, or skip the step |
| everything slow, pods `Pending` | Docker memory full | Part A1: scale down; `kubectl describe pod` shows `Insufficient memory` |

---

# Part F: Cheat sheet

```bat
rem Once per window
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd;C:\Workspace\aiops-training\heyjobs-labs\day18\cmd

rem Layers
type %USERPROFILE%\.wslconfig
docker info --format "Memory: {{.MemTotal}} CPUs: {{.NCPU}}"
kubectl get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory
kubectl describe node | findstr /c:"Allocated resources" /c:"  cpu  " /c:"  memory  "

rem metrics-server / top
helm upgrade --install metrics-server metrics-server/metrics-server --version 3.14.0 -n kube-system -f day-18-monitoring-your-kubernetes-cluster\monitoring\metrics-server-values.yaml
kubectl top nodes
kubectl top pods -A --sort-by=cpu
kubectl top pods -n apps --containers

rem Evidence
kubectl -n apps exec deploy/NAME -- cat /sys/fs/cgroup/cpu.stat
kubectl -n apps describe pod -l app=NAME | findstr /c:"Last State" /c:"Reason" /c:"Exit Code"
kubectl -n apps describe hpa hpa-demo | findstr /c:"New size"
watch-hpa

rem k6 from Docker (run it from the k6 folder)
cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6
docker run --rm -i -v "%CD%:/scripts" grafana/k6 run -q -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=hpa.localhost -e "TARGET_PATH=/burn?ms=30" -e MAX_VUS=20 /scripts/load.js
echo exit code %ERRORLEVEL%
cd /d C:\Workspace\aiops-training

rem Collectors
helm upgrade --install otel-agent   open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\agent-values.yaml
helm upgrade --install otel-cluster open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f day-18-monitoring-your-kubernetes-cluster\monitoring\otel\cluster-values.yaml
kubectl -n observability logs ds/otel-agent --tail=20

rem ClickHouse
ch < day-18-monitoring-your-kubernetes-cluster\monitoring\queries\01-metric-names.sql
ch --param pod clickhouse < heyjobs-labs\day18\queries\02-pod-memory-over-time-param.sql
```

(`rem` starts a comment line in cmd; you can paste the whole block, the `rem` lines do nothing.)
