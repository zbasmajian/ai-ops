# Day 17 tutorial: observability (logs, metrics and traces with OpenTelemetry and ClickHouse)

A step-by-step walkthrough you can do from zero. Every manifest is explained line by line, and every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md) (still written for PowerShell; `ch.cmd` here does what
its `ch` does). My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Until now, "is my app OK?" meant `kubectl logs` and guessing. Today you build a real **telemetry
pipeline**: an app that emits **structured logs** and **traces**, an **OpenTelemetry Collector**
that receives them, and **ClickHouse**, a fast column database, that stores them so you can answer
questions with SQL. This is the same shape as Datadog, Honeycomb, Grafana Cloud or an in-house stack
at any company: apps speak the open OTLP protocol, a collector is the single front door, and a store
answers "which requests failed, how slow is p95, what happened in *this one* request?". Afterwards
you can follow one failed request from its log line to its full trace, compute latency percentiles,
and tell which hop of the pipeline is broken from one collector log line.

What you'll be able to do:

- explain the three signals (logs, metrics, traces) and which question each answers best
- deploy ClickHouse and an OpenTelemetry Collector gateway on kind with Helm, secrets kept out of git
- prove a pipeline with synthetic data (telemetrygen) before any real app exists
- instrument a Flask app with the OpenTelemetry SDK and see how a `TraceId` joins logs and traces
- query logs and spans in ClickHouse: recent logs, errors per service, p50/p95/p99, one trace's tree
- break the pipeline on purpose and find the cause in the collector's log

**All commands are for the Windows Command Prompt (`cmd.exe`).** No PowerShell, no Git Bash. Open
it with **Start → type `cmd` → Command Prompt**. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Checked on 2026-12-17** on Windows 10 + Docker Desktop (WSL limit 6 GB), kind cluster
`kind-ai-ops-training`, in `cmd.exe`. **Run for real, outputs below are real:** every step, 1 to 10:
the Secret, ClickHouse 24.8, the gateway (chart 0.178.2 → collector 0.163.2), telemetrygen, the
shop built and loaded into kind, traffic, all eight `.sql` files, one request followed end to end
across two services, ClickHouse scaled to zero and back **with no data lost**, and the clean-up.

**Two problems in the course files, found and fixed (fixed copies in this folder):**

- **telemetrygen's Job fails**: its `logs` container exits with *`Error: unknown flag: --service`*
  (telemetrygen v0.115.0's `logs` command has no such flag), so the Job ends `Failed` and
  `kubectl wait` times out. Fix: [`telemetrygen-job.yaml`](telemetrygen-job.yaml) (Step 4).
- **The shop pods crash at start** with *`ModuleNotFoundError: No module named 'pkg_resources'`*:
  `opentelemetry-instrumentation 0.48b0` needs `pkg_resources`, which today's `setuptools` (84, in
  `python:3.12-slim`) no longer has. Fix: [`shop.Dockerfile`](shop.Dockerfile) pins
  `setuptools<81`, built from the course's own `shop` folder (Step 6).

**Time:** about 3 hours (on my laptop the three images took ~7 minutes each to download).
**Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. ClickHouse](#step-1-clickhouse)
  - [Step 2. The `ch` helper](#step-2-ch)
  - [Step 3. The gateway collector](#step-3-gateway)
  - [Step 4. Prove the pipeline with telemetrygen](#step-4-telemetrygen)
  - [Step 5. The shop app, file by file](#step-5-shop-files)
  - [Step 6. Build, load, deploy the shop](#step-6-deploy-shop)
  - [Step 7. Make traffic](#step-7-traffic)
  - [Step 8. Ask questions with SQL](#step-8-queries)
  - [Step 9. One request, end to end](#step-9-one-request)
  - [Step 10. Break it](#step-10-break)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- The cluster `kind-ai-ops-training` with **Traefik** on host port 8080 (Day 7).
- `kubectl`, `helm`, `kind`, `docker` (`where kubectl helm kind docker` shows where each one is).
- `curl.exe` (ships with Windows 10).

## A1. Memory: what today adds, and what to switch off first

| New today | Requests → limit (from the manifests) |
|---|---|
| ClickHouse (`clickhouse-0`) | 512 Mi → **1.5 Gi**, plus a 5 Gi volume |
| Gateway collector (`otel-gateway`) | 128 Mi → 512 Mi |
| `shop-frontend` + `shop-backend` | 96 Mi → 256 Mi each |
| telemetrygen Job (Step 4, a minute) | small |

I measured the kind node going from **2.9 GB to 3.7 GB** with everything of today running (next to
Forgejo, its runner, Nexus, OPA and Day 16's OpenBao). If your machine is tight, switch off first:

```bat
kubectl -n platform scale deploy/forgejo-runner --replicas=0
kubectl -n platform scale deploy/nexus --replicas=0
kubectl -n apps get deploy
docker stats --no-stream
```

- the first line stops the Day 10 runner + Docker-in-Docker (up to 2 Gi);
- the second stops Nexus (Day 13; ~1 Gi);
- the third lists the Day 7 hello apps (scale them to 0 if they're running);
- `docker stats`: the kind node's `MEM USAGE` is your whole cluster.

(Undo any of them later with `--replicas=1`.)

## A2. The helpers in `heyjobs-labs\day17\cmd`

Put the folder on `PATH` **once per Command Prompt window**:

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd
```

| File | What it does |
|---|---|
| [`new-ch-secret.cmd`](cmd/new-ch-secret.cmd) | creates the Secret `clickhouse-credentials` with a random 36-character password, **printing nothing** (Step 1) |
| [`ch.cmd`](cmd/ch.cmd) | the course's `ch` alias: sends SQL to `clickhouse-client` in the pod (Step 2) |

## A3. Command Prompt rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `set NAME=value` (no spaces around `=`), read with `%NAME%`; `set NAME=` removes it | Bash's `NAME=$(...)` doesn't exist |
| 2 | Catch a command's output with `for /f %t in ('COMMAND') do @set NAME=%t` | Bash's `NAME=$(COMMAND)`. `@` stops cmd from echoing the `set` line. In a `.cmd` file: `%%t` |
| 3 | **Double quotes around the whole SQL**, single quotes for SQL strings: `ch "... WHERE ServiceName = 'shop-frontend'"` | cmd passes `'...'` through literally, and ClickHouse strings *are* single-quoted |
| 4 | `cat file.sql \| ch` → `ch < file.sql` | `<` feeds a file to stdin; `type file.sql \| ch` works too |
| 5 | `grep A\|B` → `findstr "A B"` (A **or** B); a phrase with a space → `findstr /c:"Exporting failed"`; `/i` = ignore case | no `grep` in cmd |
| 6 | `for i in $(seq 50); do ...; done` → `for /l %i in (1,1,50) do @...` | `(start,step,end)`; `@` = don't echo each command |
| 7 | `sleep 15` → `ping -n 16 127.0.0.1 > nul` (or `timeout /t 15` when typing) | `ping -n N` waits about N−1 seconds |
| 8 | `tail -n 4` → `kubectl logs ... --tail=20` (let kubectl cut) | no `tail` in cmd |
| 9 | `base64 -d` → `-o go-template="{{.data.KEY \| base64decode}}"` | kubectl decodes it itself |
| 10 | A `%` typed at the prompt is fine (`-w "%{http_code}"`); **in a `.cmd` file write `%%`** | in batch files `%` starts a variable |
| 11 | Long lines continue with `^` at the very end | Bash uses `\` |

---

# Part B: The ideas

## B1. Three signals

| Signal | What it is | Best for | Here |
|---|---|---|---|
| **Logs** | one event, with text and fields | *what exactly* happened (an error message, a customer id) | the shop's JSON log lines → `otel.otel_logs` |
| **Metrics** | numbers over time, cheap to keep | *how much / how often*, trends, alerts | Day 18's node and pod metrics → `otel.otel_metrics_*` |
| **Traces** | the tree of **spans** (timed steps) of one request across services | *where the time went*, which hop failed | frontend → backend spans → `otel.otel_traces` |

The glue is the **trace id**: a 32-hex-character id shared by every span of one request and stamped
on every log line written while handling it. With it you go from "an error log" to "the whole
request" in one query.

## B2. The pipeline

```
 shop-frontend ─┐ OTLP/HTTP :4318                          native TCP :9000
 shop-backend  ─┼──────────────▶  otel-gateway  ─────────────────────────▶  ClickHouse
 telemetrygen  ─┘ OTLP/gRPC :4317 (collector: receive →     (exporter        otel.otel_logs
                                  memory_limiter → batch →  creates the      otel.otel_traces
                                  export)                    tables)          otel.otel_metrics_*
```

| Box | Here | In a company |
|---|---|---|
| SDK in the app | OpenTelemetry Python SDK | the same SDKs (every language), or auto-instrumentation agents |
| Collector gateway | `otel/opentelemetry-collector-contrib` | the same, scaled out; or a vendor agent |
| Store | ClickHouse | ClickHouse (SigNoz, HyperDX/ClickStack), Elasticsearch, Loki + Tempo + Prometheus, a SaaS |

Why a gateway in the middle? Apps only need to know **one address**. Where the data goes, how it's
batched, retried, filtered, and the database password: all of that lives in one place you can change
without touching any app.

## B3. ClickHouse in one paragraph

A **column store**: each column is stored and compressed separately, so "p95 of `Duration` over 10
million spans" reads one column, fast. You talk to it with SQL. Tables here use the `MergeTree`
engine with a **TTL** (time to live): rows older than the TTL are deleted in the background. Maps
such as `LogAttributes` or `ResourceAttributes` hold the free-form key/value fields; read one key with
`LogAttributes['path']`.

---

# Part C: The walkthrough

## Step 1. ClickHouse

The password must exist **before** ClickHouse starts, and must never be in git. Put the helpers on
`PATH` (Part A2), then:

```bat
kubectl create namespace observability --dry-run=client -o yaml | kubectl apply -f -
new-ch-secret
kubectl -n observability get secret clickhouse-credentials
```

Output (real):

```
namespace/observability created
secret/clickhouse-credentials created
NAME                     TYPE     DATA   AGE
clickhouse-credentials   Opaque   1      1s
```

| Line | What it does |
|---|---|
| `kubectl create namespace X --dry-run=client -o yaml \| kubectl apply -f -` | "create if missing": `create` only prints the YAML, `apply` creates or leaves it. Safe to re-run |
| `new-ch-secret` | [`new-ch-secret.cmd`](cmd/new-ch-secret.cmd), below |
| `get secret` | shows the Secret exists and has one key (`DATA 1`), without its value |

What `new-ch-secret.cmd` does:

```bat
for /f %%p in ('docker exec ai-ops-training-control-plane sh -c "head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n'"') do set "CH_PW=%%p"
kubectl -n observability create secret generic clickhouse-credentials --from-literal=password=%CH_PW%
set "CH_PW="
```

| Piece | Bash equivalent | What it does |
|---|---|---|
| `docker exec ai-ops-training-control-plane sh -c "..."` | (none needed) | run a shell command in the kind node container, which is always there and has Linux tools. cmd has no good random source of its own (`%RANDOM%` is not for passwords) |
| `head -c 18 /dev/urandom \| od -An -tx1 \| tr -d ' \n'` | the course's `openssl rand -hex 18` | 18 cryptographically random bytes, printed as 36 hex characters: letters and digits only, so no quoting trouble anywhere |
| `for /f %%p in ('...') do set "CH_PW=%%p"` | `CH_PW=$(...)` | catch that output in a variable, never printed |
| `create secret generic NAME --from-literal=password=...` | same | a Secret with one key, `password` |
| `set "CH_PW="` + `setlocal` at the top | `unset` | the value stays only in the cluster |

You'll never type this password: `ch` (Step 2) uses it **inside** the pod. If you ever need it on
your machine (Secrets store values base64-encoded; kubectl can decode):

```bat
kubectl -n observability get secret clickhouse-credentials -o go-template="{{.data.password | base64decode}}"
```

File: `day-17-observability\observability\clickhouse.yaml`

```yaml
kind: Namespace
metadata: {name: observability}
---
kind: Service
metadata: {name: clickhouse, namespace: observability}
spec:
  selector: {app: clickhouse}
  ports:
    - {name: http, port: 8123, targetPort: 8123}     # HTTP interface (/ping, queries over HTTP)
    - {name: native, port: 9000, targetPort: 9000}   # native TCP protocol: the collector and Grafana use this
---
kind: StatefulSet                     # like a Deployment, but each pod has a stable name (clickhouse-0)
metadata: {name: clickhouse, namespace: observability}    # and its OWN volume: the right kind for a database
spec:
  serviceName: clickhouse
  replicas: 1
  template:
    spec:
      containers:
        - name: clickhouse
          image: clickhouse/clickhouse-server:24.8
          env:
            - {name: CLICKHOUSE_DB, value: otel}            # create database "otel" on first start
            - {name: CLICKHOUSE_USER, value: otel}          # and user "otel"
            - {name: CLICKHOUSE_DEFAULT_ACCESS_MANAGEMENT, value: "1"}   # that user may create tables, users...
            - name: CLICKHOUSE_PASSWORD                     # its password, from the Secret
              valueFrom: {secretKeyRef: {name: clickhouse-credentials, key: password}}
          readinessProbe: {httpGet: {path: /ping, port: 8123}, periodSeconds: 5, failureThreshold: 12}
          livenessProbe: {httpGet: {path: /ping, port: 8123}, initialDelaySeconds: 30, periodSeconds: 20}
          resources:
            requests: {cpu: 200m, memory: 512Mi}
            limits: {memory: 1536Mi}
          volumeMounts:
            - {name: data, mountPath: /var/lib/clickhouse}  # all table data lives here
  volumeClaimTemplates:                 # one 5 Gi PVC per pod, named data-clickhouse-0
    - metadata: {name: data}
      spec: {accessModes: ["ReadWriteOnce"], resources: {requests: {storage: 5Gi}}}
```

```bat
kubectl apply -f day-17-observability\observability\clickhouse.yaml
kubectl -n observability rollout status statefulset/clickhouse --timeout=600s
```

Output (real):

```
namespace/observability configured
service/clickhouse created
statefulset.apps/clickhouse created
Waiting for 1 pods to be ready...
partitioned roll out complete: 1 new pods have been updated...
```

- **`--timeout=600s`, not the lesson's 300 s.** The image download (~180 MB) took **7 minutes** on my
  laptop, so with 300 s I got `error: timed out waiting for the condition` while the pod was still
  `ContainerCreating`. If that happens to you, it's not broken: check with
  `kubectl -n observability describe pod clickhouse-0` (the Events say `Pulling image`) and run the
  `rollout status` line again.
- `RESTARTS 1` on `clickhouse-0` afterwards is normal on a slow machine: the liveness probe
  (`initialDelaySeconds: 30`) killed it once while its first start was still creating the database.
  It recovered by itself.

## Step 2. The `ch` helper

The course runs SQL with a Bash alias, `cat file.sql | ch`. In cmd it's
[`ch.cmd`](cmd/ch.cmd), on `PATH` since Part A2:

```bat
ch "SELECT version()"
```

```
   +-version()--+
1. | 24.8.14.39 |
   +------------+
```

What it runs, in one line:
`kubectl -n observability exec -i clickhouse-0 -c clickhouse -- sh -c "exec clickhouse-client --user otel --password $CLICKHOUSE_PASSWORD --database otel --multiquery --format PrettyCompactMonoBlock --output_format_pretty_grid_charset=ASCII"`,
with your SQL on its **stdin**.

| Piece | Why |
|---|---|
| SQL on **stdin** | with `ch < file.sql` the file goes straight in; with `ch "SQL"` the script first writes the SQL to a temporary file and feeds that. Either way the SQL is never a program argument, so `>`, `<`, `\|`, `&` and `!=` in it are safe (I tested all of them) |
| `sh -c "... $CLICKHOUSE_PASSWORD ..."` | cmd leaves `$` alone; the shell **inside the pod** expands it from the env var the StatefulSet set. The password never touches your laptop |
| `--multiquery` | a file may hold several statements separated by `;` |
| `--format PrettyCompactMonoBlock` | a readable table. Without it, non-interactive output is tab-separated |
| `--output_format_pretty_grid_charset=ASCII` | draw the table with `+ - \|`: the default Unicode box lines can come out garbled in a Windows console |
| `--param NAME VALUE` (ch option) | becomes `--param_NAME=VALUE` for queries with `{NAME:String}`. Two separate words because cmd splits batch arguments at `=` |
| `--format F` (ch option) | e.g. `Vertical` (one column per line, good for `SELECT *`) or `TabSeparated` (just the values) |

Usage:

```bat
ch "SHOW TABLES FROM otel"
ch < day-17-observability\observability\queries\02-recent-logs.sql
ch "SELECT count() FROM otel.otel_logs WHERE ServiceName = 'shop-frontend'"
ch --format Vertical "SELECT 1 AS one, 'two' AS two"
```

- line 1: a query, in double quotes;
- line 2: a file;
- line 3: single quotes **inside** for SQL strings;
- line 4: one column per line.

`ch` passes `clickhouse-client`'s exit code on: a bad query prints ClickHouse's error (e.g.
`Code: 62. DB::Exception: Syntax error ...`) and `echo %ERRORLEVEL%` shows `62`.

## Step 3. The gateway collector

File: `day-17-observability\observability\otel-gateway-values.yaml`

```yaml
mode: deployment                 # a normal Deployment (Day 18 adds a DaemonSet "agent")
replicaCount: 1
fullnameOverride: otel-gateway   # object names = "otel-gateway" → Service otel-gateway.observability
image:
  repository: otel/opentelemetry-collector-contrib   # "contrib" has the clickhouse exporter; the core image doesn't
extraEnvs:
  - name: CLICKHOUSE_PASSWORD    # the password, from the Day 17 Secret, as an env var
    valueFrom: {secretKeyRef: {name: clickhouse-credentials, key: password}}
ports:                           # open only OTLP; the chart enables old protocols by default
  otlp: {enabled: true}          #   4317 gRPC
  otlp-http: {enabled: true}     #   4318 HTTP
  jaeger-compact: {enabled: false}
  jaeger-thrift: {enabled: false}
  jaeger-grpc: {enabled: false}
  zipkin: {enabled: false}
resources:
  requests: {cpu: 50m, memory: 128Mi}
  limits: {memory: 512Mi}
config:                          # the collector's own config: receivers → processors → exporters
  receivers:
    jaeger: null                 # null = delete the chart's default receiver
    zipkin: null
    prometheus: null
    otlp:
      protocols:
        grpc: {endpoint: "0.0.0.0:4317"}
        http: {endpoint: "0.0.0.0:4318"}
  processors:
    memory_limiter:              # refuse data before the pod runs out of memory (protects the gateway)
      check_interval: 1s
      limit_percentage: 80       # of the container's memory limit
      spike_limit_percentage: 25
    batch:                       # collect up to 5000 items or 5 s, then send in one go (fewer, bigger inserts)
      timeout: 5s
      send_batch_size: 5000
  exporters:
    debug:
      verbosity: basic           # one summary line per batch in the pod log: "the pipeline is moving"
    clickhouse:
      endpoint: tcp://clickhouse.observability:9000?dial_timeout=10s   # the Service, native port
      database: otel
      username: otel
      password: ${env:CLICKHOUSE_PASSWORD}   # read from the env var above, at start
      create_schema: true        # create the tables if they don't exist
      ttl: 72h                   # delete rows older than 3 days (Exercise 5)
      timeout: 10s
      retry_on_failure: {enabled: true, initial_interval: 5s, max_interval: 30s, max_elapsed_time: 300s}
      sending_queue: {queue_size: 1000}       # buffer batches while ClickHouse is unreachable
      logs_table_name: otel_logs
      traces_table_name: otel_traces
  service:
    pipelines:                   # one pipeline per signal, all the same shape
      traces:  {receivers: [otlp], processors: [memory_limiter, batch], exporters: [debug, clickhouse]}
      logs:    {receivers: [otlp], processors: [memory_limiter, batch], exporters: [debug, clickhouse]}
      metrics: {receivers: [otlp], processors: [memory_limiter, batch], exporters: [debug, clickhouse]}
```

(The real file writes each pipeline on several lines; the content is the same.) `memory_limiter` is
first in the list on purpose: it should refuse data before anything else spends memory on it.

```bat
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo update open-telemetry
helm show values open-telemetry/opentelemetry-collector --version 0.178.2 | findstr /r "^mode: ^image: ^fullnameOverride: ^extraEnvs: ^config:"
helm upgrade --install otel-gateway open-telemetry/opentelemetry-collector --version 0.178.2 -n observability ^
  -f day-17-observability\observability\otel-gateway-values.yaml
kubectl -n observability rollout status deploy/otel-gateway --timeout=600s
kubectl -n observability get pods
```

Output (real, shortened):

```
fullnameOverride: ""
mode: ""
config:
image:
extraEnvs: []
Release "otel-gateway" does not exist. Installing it now.
NAME: otel-gateway
NAMESPACE: observability
STATUS: deployed
...
deployment "otel-gateway" successfully rolled out
NAME                            READY   STATUS    RESTARTS      AGE
clickhouse-0                    1/1     Running   1 (13m ago)   22m
otel-gateway-69d67b6d44-txh2n   1/1     Running   1 (24s ago)   8m7s
```

| Piece | Meaning |
|---|---|
| `helm show values CHART --version V \| findstr /r "^mode: ^image: ..."` | the chart's top-level keys you're about to override, with their defaults. `/r` = regular expressions, `^` = start of line, spaces separate alternatives (Bash: `grep -E '^(mode\|image\|...):'`). The chart's defaults are empty (`mode: ""`): our values file must set them |
| `helm upgrade --install REL CHART --version V -n NS -f FILE` | install or upgrade release `otel-gateway`, pinned to chart 0.178.2 (→ image `otel/opentelemetry-collector-contrib:0.163.2`) |
| `--timeout=600s` | the image download took 7 minutes here too |

Chart 0.178.2 creates ServiceAccount, ConfigMap, Service and Deployment, all named `otel-gateway`.
Beyond the config above, it adds a `health_check` extension on port 13133 (the pod's probes use it)
and the collector's own metrics on port 8888.

Again `RESTARTS 1`: the liveness probe on port 13133 killed the collector once during its slow
first start (`kubectl -n observability get events` shows *"failed liveness probe, will be
restarted"*). It recovered by itself.

## Step 4. Prove the pipeline with telemetrygen

Before any real app: send synthetic data and see it arrive. That way, if the shop later shows
nothing, you know the pipeline itself works.

**Use the fixed copy [`heyjobs-labs\day17\telemetrygen-job.yaml`](telemetrygen-job.yaml), not the
course file.** With the course file I got:

```
error: timed out waiting for the condition on jobs/telemetrygen
```

and `kubectl -n observability logs POD -c logs` showed **`Error: unknown flag: --service`**:
telemetrygen v0.115.0 knows `--service` for `traces` but not for `logs`. The `logs` container
failed, so the Job failed (twice, `backoffLimit: 1`), even though the `traces` container had sent its
spans. My copy changes only that line: the service name goes in as a **resource attribute**,
which is what `--service` does for traces anyway.

```yaml
kind: Job                                   # runs to completion once
metadata: {name: telemetrygen, namespace: observability}
spec:
  backoffLimit: 1                           # retry a failed pod at most once
  ttlSecondsAfterFinished: 600              # delete the finished Job after 10 minutes
  template:
    spec:
      restartPolicy: Never
      containers:                           # two containers, run side by side
        - name: traces
          image: ghcr.io/open-telemetry/opentelemetry-collector-contrib/telemetrygen:v0.115.0
          args: ["traces", "--otlp-endpoint", "otel-gateway.observability:4317", "--otlp-insecure",
                 "--service", "telemetrygen", "--traces", "20", "--child-spans", "2"]
                 # 20 traces, each a root span + 2 children, over gRPC without TLS
        - name: logs
          image: ghcr.io/open-telemetry/opentelemetry-collector-contrib/telemetrygen:v0.115.0
          args: ["logs", "--otlp-endpoint", "otel-gateway.observability:4317", "--otlp-insecure",
                 "--otlp-attributes", "service.name=\"telemetrygen\"", "--logs", "20", "--body", "hello from telemetrygen"]
                 # FIXED: --otlp-attributes service.name="telemetrygen" instead of --service telemetrygen
```

```bat
kubectl apply -f heyjobs-labs\day17\telemetrygen-job.yaml
kubectl -n observability wait --for=condition=complete job/telemetrygen --timeout=300s
kubectl -n observability logs deploy/otel-gateway --tail=20 | findstr "Traces Logs"
```

Output (real; each log line is long, shortened here):

```
job.batch/telemetrygen created
job.batch/telemetrygen condition met
2026-12-18T03:24:27.983Z  info  Traces  {"resource": {...}, "otelcol.component.id": "debug", ..., "resource spans": 1, "spans": 60}
2026-12-18T03:24:30.947Z  info  Logs    {"resource": {...}, "otelcol.component.id": "debug", ..., "resource logs": 20, "log records": 20}
```

| Piece | Meaning |
|---|---|
| `kubectl wait --for=condition=complete job/X` | block until the Job succeeded (or the timeout) |
| `--tail=20 \| findstr "Traces Logs"` | the debug exporter's summary lines among the last 20 (Bash: `grep -E 'Traces\|Logs' \| tail -n 4`). In `findstr`, a space means **or** |

If you ran the course file first, delete that Job before applying mine:
`kubectl -n observability delete job telemetrygen`.

20 traces × (1 root + 2 children) = **60 spans**. Now the store:

```bat
ch < day-17-observability\observability\queries\01-tables-and-schema.sql
ch "SELECT ServiceName, count() FROM otel.otel_traces GROUP BY ServiceName"
ch "SELECT ServiceName, count() FROM otel.otel_logs GROUP BY ServiceName"
```

Output (real; the two `DESCRIBE` tables shortened):

```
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
    +-name---------------+-type-----------------------------------+-...
 1. | Timestamp          | DateTime64(9)                          |
 2. | TraceId            | String                                 |
 ...
   +-ServiceName--+-count()-+
1. | telemetrygen |     180 |
   +--------------+---------+
   +-ServiceName--+-count()-+
1. | telemetrygen |      20 |
   +--------------+---------+
```

**180, not 60**, because the course Job had run twice before mine: each time its `traces` container
succeeded (60 spans) and only `logs` failed. 3 × 60 = 180. With only my Job you get 60.

`01-tables-and-schema.sql` runs `SHOW TABLES FROM otel` and `DESCRIBE` on both tables. **Read the
`DESCRIBE` output once.** The column names come from **your** exporter version, and all queries in
the course assume them:

- traces: `Timestamp`, `TraceId`, `SpanId`, `ParentSpanId`, `ServiceName`, `SpanName`, `SpanKind`,
  `Duration`, `StatusCode`, `SpanAttributes`, ...
- logs: `Timestamp`, `TraceId`, `SeverityText`, `Body`, `LogAttributes`, `ResourceAttributes`, ...

Collector 0.163.2 also adds `EventName` and a few `__otel_materialized_k8s.*` columns to the logs
table.

## Step 5. The shop app, file by file

Folder: `day-17-observability\observability\shop\`. One image, deployed **twice**: as
`shop-frontend` (which calls the backend) and `shop-backend`.

**`requirements.txt`**: Flask, gunicorn, requests, and the OpenTelemetry pieces, all pinned:
`opentelemetry-api/sdk 1.27.0` (the SDK), `opentelemetry-exporter-otlp-proto-http` (sends OTLP over
HTTP to port 4318), `opentelemetry-instrumentation-flask` and `-requests` (0.48b0: create spans
automatically for every incoming Flask request and every outgoing `requests` call).

**`Dockerfile`** (the course's; Step 6 uses my fixed copy, which adds one thing):

```dockerfile
FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1                       # print logs immediately (no buffering)
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt     # dependencies first: cached layer
COPY app.py telemetry.py gunicorn.conf.py ./
EXPOSE 8080
CMD ["gunicorn", "-c", "gunicorn.conf.py", "app:app"]  # gunicorn serves the Flask object "app" in app.py
```

**`gunicorn.conf.py`**:

```python
bind = "0.0.0.0:8080"
workers = 1
threads = 4
accesslog = None            # no gunicorn access log: the app writes its own structured request log

def post_fork(server, worker):   # runs in each worker process right after it is forked
    import telemetry
    telemetry.init()             # start OpenTelemetry HERE: exporter background threads don't survive a fork
```

**`telemetry.py`** (the setup, shortened):

```python
def init():
    if _initialised or not os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT"):
        return                       # no endpoint configured → no telemetry, the app still works
    resource = Resource.create({})   # reads OTEL_SERVICE_NAME and OTEL_RESOURCE_ATTRIBUTES from the env
    tracer_provider = TracerProvider(resource=resource)
    tracer_provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter()))   # spans → OTLP, in batches
    trace.set_tracer_provider(tracer_provider)
    logger_provider = LoggerProvider(resource=resource)
    logger_provider.add_log_record_processor(BatchLogRecordProcessor(OTLPLogExporter()))
    set_logger_provider(logger_provider)
    logging.getLogger().addHandler(LoggingHandler(level=logging.INFO, logger_provider=logger_provider))
                                     # every Python log record at INFO+ ALSO goes out as an OTLP log
    FlaskInstrumentor().instrument_app(app)   # a SERVER span per incoming request
    RequestsInstrumentor().instrument()       # a CLIENT span per outgoing call + the trace id in a header
```

The exporters find the collector through `OTEL_EXPORTER_OTLP_ENDPOINT` (standard variable): the
**manifest** decides where data goes, not the code.

**`app.py`** (the important parts):

```python
class JsonFormatter(logging.Formatter):          # one JSON object per line on STDOUT (kubectl logs)
    def format(self, record):
        ctx = trace.get_current_span().get_span_context()
        doc = {"ts": ..., "level": record.levelname, "service": SERVICE, "message": record.getMessage()}
        if ctx.is_valid:                         # inside a request: stamp the ids on the line
            doc["trace_id"] = format(ctx.trace_id, "032x")   # 32 hex chars
            doc["span_id"] = format(ctx.span_id, "016x")
        for key in ("path", "status", "duration_ms"):        # extra fields, if the log call passed them
            if hasattr(record, key):
                doc[key] = getattr(record, key)
        return json.dumps(doc)

@app.after_request                               # after EVERY request (except /healthz): one log line
def _log_request(resp):
    level = logging.ERROR if resp.status_code >= 500 else logging.INFO
    log.log(level, "request", extra={"path": request.path, "status": resp.status_code, "duration_ms": ms})
```

So each request produces **two** copies of the same event: a JSON line on stdout (for `kubectl logs`)
and an OTLP log record (for ClickHouse), where the message `request` is the **Body** and `path`,
`status`, `duration_ms` become **attributes**. Exercise 4 is about exactly that difference.

The endpoints:

| Path | What | Use |
|---|---|---|
| `/hello`, `/` | greeting | cheap traffic |
| `/healthz` | `{"status":"ok"}`, **not logged** (but it is traced: you'll see `GET /healthz` spans) | the readiness probe |
| `/checkout` | frontend: calls backend `/price`, then answers | a **2-service trace** |
| `/price` | backend: sleeps 5–30 ms, returns a price | |
| `/flaky?rate=0.3` | HTTP 500 for ~30% of calls, logs `injected failure in flaky` at ERROR | errors on demand |
| `/slow?ms=800` | sleeps, then answers | latency on demand |
| `/burn?ms=200`, `/alloc?mb=50`, `/free` | burn CPU / keep memory | Day 18 demos |

Environment variables `INJECT_ERROR_RATE` (0..1) and `INJECT_LATENCY_MS` add failures/latency to
`/checkout` and `/price` without a rebuild (`kubectl set env`): that's how Days 19–20 run drills.

## Step 6. Build, load, deploy the shop

File: `day-17-observability\observability\shop.yaml` (one of the two Deployments; the other is the same
with `shop-backend` and no `BACKEND_URL`):

```yaml
kind: Deployment
metadata: {name: shop-frontend, namespace: apps}
spec:
  template:
    spec:
      containers:
        - name: shop
          image: shop-observability:1.0
          imagePullPolicy: IfNotPresent            # use the image loaded into kind; don't try a registry
          env:
            - {name: OTEL_SERVICE_NAME, value: shop-frontend}            # → ServiceName column
            - {name: OTEL_EXPORTER_OTLP_ENDPOINT, value: "http://otel-gateway.observability:4318"}
            - {name: OTEL_RESOURCE_ATTRIBUTES, value: "deployment.environment=local,k8s.cluster.name=ai-ops-training"}
                                                   # → ResourceAttributes map on every log and span
            - {name: BACKEND_URL, value: "http://shop-backend"}         # the backend's Service (same namespace)
            - {name: INJECT_ERROR_RATE, value: "0"}                      # faults OFF
            - {name: INJECT_LATENCY_MS, value: "0"}
          readinessProbe: {httpGet: {path: /healthz, port: 8080}, initialDelaySeconds: 3, periodSeconds: 5}
          resources:
            requests: {cpu: 50m, memory: 96Mi}
            limits: {memory: 256Mi}
# + Services shop-frontend and shop-backend (port 80 → 8080)
# + Ingress: host shop.localhost → shop-frontend
```

`shop.yaml` also contains `kind: Namespace` `apps`: harmless when applying (the namespace already
exists, Day 7), dangerous when deleting (Part D).

**Build with my fixed Dockerfile.** With the course's, both pods went `Error` / `CrashLoopBackOff`
and `kubectl -n apps logs POD` ended with:

```
  File "/usr/local/lib/python3.12/site-packages/opentelemetry/instrumentation/dependencies.py", line 4, in <module>
    from pkg_resources import (
ModuleNotFoundError: No module named 'pkg_resources'
[ERROR] Reason: Worker failed to boot.
```

`opentelemetry-instrumentation 0.48b0` imports `pkg_resources`, which belongs to `setuptools`; the
`python:3.12-slim` image now installs setuptools **84.2.1**, which no longer contains it.
[`shop.Dockerfile`](shop.Dockerfile) is the course Dockerfile with one change:

```dockerfile
RUN pip install --no-cache-dir -r requirements.txt "setuptools<81"
```

It builds from the course's own `shop` folder (`-f` = which Dockerfile, the last argument = which
folder's files), so nothing in the course is copied or changed:

```bat
docker build -f heyjobs-labs\day17\shop.Dockerfile -t shop-observability:1.0 day-17-observability\observability\shop
kind load docker-image shop-observability:1.0 --name ai-ops-training
kubectl apply -f day-17-observability\observability\shop.yaml
kubectl -n apps rollout status deploy/shop-backend --timeout=300s
kubectl -n apps rollout status deploy/shop-frontend --timeout=300s
curl.exe -s http://shop.localhost:8080/checkout
```

Output (real; build output left out):

```
Image: "shop-observability:1.0" with ID "sha256:dde9aa2a..." not yet present on node "ai-ops-training-control-plane", loading...
namespace/apps configured
deployment.apps/shop-backend created
service/shop-backend created
deployment.apps/shop-frontend created
service/shop-frontend created
ingress.networking.k8s.io/shop created
deployment "shop-backend" successfully rolled out
deployment "shop-frontend" successfully rolled out
{"order":"ok","pod":"shop-frontend-556f5d9b46-9q5tr","price":{"item":"widget","pod":"shop-backend-6bfd7b4f56-zztkt","price":36.66}}
```

| Line | What it does |
|---|---|
| `docker build -f FILE -t NAME:TAG FOLDER` | build the image from `FILE`, with `FOLDER`'s files available to `COPY` |
| `kind load docker-image NAME:TAG --name ai-ops-training` | copy the image from your Docker into the kind node (the node has its own image store) |
| two `rollout status` lines | wait for each Deployment (the course gives both on one line; one per line is the safe form) |
| `curl.exe -s .../checkout` | one order: the frontend answered **and** reached the backend |

If you built with the course Dockerfile first: build with mine, `kind load` again, then
`kubectl -n apps rollout restart deploy/shop-backend deploy/shop-frontend` (same tag, so the pods
must be restarted to pick up the new image).

## Step 7. Make traffic

```bat
for /l %i in (1,1,50) do @curl.exe -s -o NUL http://shop.localhost:8080/checkout
for /l %i in (1,1,20) do @curl.exe -s -o NUL "http://shop.localhost:8080/flaky?rate=0.5"
for /l %i in (1,1,5) do @curl.exe -s -o NUL "http://shop.localhost:8080/slow?ms=600"
```

| Piece | Meaning |
|---|---|
| `for /l %i in (1,1,50) do ...` | run the command 50 times: from 1, step 1, to 50 (Bash: `for i in $(seq 50); do ...; done`) |
| `@curl.exe` | `@` = don't echo each of the 50 commands |
| `-o NUL` | throw the body away (`NUL` = Windows' `/dev/null`) |
| quotes around URLs with `?` | keeps the URL one piece |

Wait ~15 s (the SDK batches, then the gateway batches for up to 5 s), then check stdout and the
store:

```bat
kubectl -n apps logs deploy/shop-frontend --tail=3
ch "SELECT ServiceName, count() FROM otel.otel_logs GROUP BY ServiceName"
```

Output (real; one stdout line shown):

```
{"ts": "2026-12-18T03:44:01+0000", "level": "INFO", "service": "shop-frontend", "message": "request", "trace_id": "9d4a04188afbe8568afcd46e77a31305", "span_id": "23de9c60342bb882", "path": "/slow", "status": 200, "duration_ms": 601.7}
   +-ServiceName---+-count()-+
1. | shop-frontend |      88 |
2. | telemetrygen  |      20 |
3. | shop-backend  |      51 |
   +---------------+---------+
```

(Frontend: 51 `/checkout` + 20 `/flaky` + 5 `/slow` request lines, plus one extra
`injected failure in flaky` line per failure. Backend: one `/price` line per checkout.)

## Step 8. Ask questions with SQL

```bat
set Q=day-17-observability\observability\queries
ch < %Q%\02-recent-logs.sql
ch < %Q%\03-errors-by-service.sql
ch < %Q%\05-span-latency-by-service.sql
ch < %Q%\06-slowest-traces.sql
ch < %Q%\08-failed-spans.sql
```

| File | What it shows |
|---|---|
| `02-recent-logs.sql` | newest 20 log lines, any service |
| `03-errors-by-service.sql` | ERROR logs per service, last 15 min |
| `05-span-latency-by-service.sql` | count, p50/p95/p99 per service + span name |
| `06-slowest-traces.sql` | the 10 slowest root spans: pick a TraceId |
| `08-failed-spans.sql` | which StatusCode spellings exist, then failures per span |

`set Q=...` keeps the folder in a variable; `%Q%` fills it in (Bash: `Q=...` and `$Q`).

Output (real), `02` (first rows):

```
    +---------------------Timestamp-+-ServiceName---+-SeverityText-+-TraceId--------------------------+-body----------------------+
 1. | 2026-12-18 03:44:01.364789504 | shop-frontend | INFO         | 9d4a04188afbe8568afcd46e77a31305 | request                   |
 ...
 6. | 2026-12-18 03:43:56.931504896 | shop-frontend | ERROR        | e2b8cf1bfef6e52cade5cf5ea2245067 | request                   |
 7. | 2026-12-18 03:43:56.928824064 | shop-frontend | ERROR        | e2b8cf1bfef6e52cade5cf5ea2245067 | injected failure in flaky |
```

Rows 6 and 7: one failed request = **two** ERROR lines with the **same TraceId**.

`03`:

```
   +-ServiceName---+-errors-+
1. | shop-frontend |     24 |
   +---------------+--------+
```

`05`:

```
   +-ServiceName---+-SpanName------+-spans-+-p50_ms-+-p95_ms-+-p99_ms-+
1. | shop-frontend | GET /slow     |     5 |  602.9 |  606.8 |  607.5 |
2. | shop-frontend | GET /checkout |    51 |   53.1 |   91.8 |  100.1 |
3. | shop-frontend | GET           |    51 |   45.8 |   73.7 |   78.9 |   ← the CLIENT span: frontend calling backend
4. | shop-backend  | GET /price    |    51 |   26.3 |   40.5 |   56.8 |
5. | shop-frontend | GET /flaky    |    20 |    3.8 |   17.9 |   33.7 |
6. | shop-frontend | GET /healthz  |    31 |    3.6 |   16.2 |   22.8 |
7. | shop-backend  | GET /healthz  |    27 |    2.6 |   10.7 |   12.3 |
   +---------------+---------------+-------+--------+--------+--------+
```

`06` (first rows):

```
    +-TraceId--------------------------+-ServiceName---+-SpanName------+----ms-+-StatusCode-+
 1. | b110d21890857f506466b65b61fba682 | shop-frontend | GET /slow     | 607.6 | Unset      |
 ...
 6. | c4646e288862b21a3902b9b03e3e7a3a | shop-frontend | GET /checkout | 104.5 | Unset      |
```

`08`:

```
   +-StatusCode-+
1. | Unset      |
2. | Error      |
   +------------+
   +-ServiceName---+-SpanName---+-failed-+
1. | shop-frontend | GET /flaky |     12 |
   +---------------+------------+--------+
```

Read together: 12 of 20 `/flaky` calls failed (rate 0.5), and each wrote 2 ERROR lines: 24 in `03`.
Successful spans have status **`Unset`** (not `Ok`): OpenTelemetry only sets a status on errors.

| SQL piece | Meaning |
|---|---|
| `quantile(0.95)(Duration)` | the 95th percentile: 95% of spans were faster. ClickHouse's `quantile` is approximate (sampled), fine for monitoring |
| `/ 1e6` | `Duration` is in **nanoseconds**: ÷ 1,000,000 = ms |
| `ParentSpanId = ''` | a **root** span: the whole request as the first service saw it |
| `StatusCode IN ('Error', 'STATUS_CODE_ERROR')` | the spelling changed between exporter versions; this one writes `Error` |
| `SeverityText IN ('ERROR', 'Error', 'error')` | same idea for log levels |
| `WHERE Timestamp > now() - INTERVAL 15 MINUTE` | always filter on time first: the tables are sorted by it. **Queries `03` and `08` only look 15 minutes back**: run them soon after the traffic |

Why percentiles, not the average: an average of 20 ms hides that 1 request in 20 takes 600 ms. p95 and
p99 describe the users who wait the most.

## Step 9. One request, end to end

The flow you'll use in every incident: **an error log → its TraceId → the whole trace → its logs**.

**1. The newest ERROR log line that has a trace id:**

```bat
ch "SELECT Timestamp, ServiceName, TraceId, LogAttributes['path'] AS path FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' ORDER BY Timestamp DESC LIMIT 1"
```

```
   +---------------------Timestamp-+-ServiceName---+-TraceId--------------------------+-path---+
1. | 2026-12-18 03:43:56.931504896 | shop-frontend | e2b8cf1bfef6e52cade5cf5ea2245067 | /flaky |
   +-------------------------------+---------------+----------------------------------+--------+
```

**2. Keep the id in a variable** (TabSeparated: just the value, no table):

```bat
for /f %t in ('ch --format TabSeparated "SELECT TraceId FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' ORDER BY Timestamp DESC LIMIT 1"') do @set TID=%t
echo %TID%
```

```
e2b8cf1bfef6e52cade5cf5ea2245067
```

**3. Its span tree, and all its log lines:**

```bat
ch --param trace_id %TID% < %Q%\07-one-trace-tree.sql
ch --param trace_id %TID% < %Q%\04-logs-for-one-trace.sql
```

```
   +---------------------Timestamp-+-ServiceName---+-SpanName---+-SpanKind-+-SpanId-----------+-ParentSpanId-+---ms-+-StatusCode-+
1. | 2026-12-18 03:43:56.920420443 | shop-frontend | GET /flaky | Server   | 39abdd29d2b3d6cc |              | 12.7 | Error      |
   +-------------------------------+---------------+------------+----------+------------------+--------------+------+------------+
   +---------------------Timestamp-+-ServiceName---+-SeverityText-+-Body----------------------+
1. | 2026-12-18 03:43:56.928824064 | shop-frontend | ERROR        | injected failure in flaky |
2. | 2026-12-18 03:43:56.931504896 | shop-frontend | ERROR        | request                   |
   +-------------------------------+---------------+--------------+---------------------------+
```

| Piece | Meaning |
|---|---|
| `for /f %t in ('ch ...') do @set TID=%t` | run `ch` and put its one output word into `TID` (Bash: `TID=$(...)`). The command sits in **single** quotes; the SQL inside in double quotes, its strings in single quotes: cmd only strips the outer pair |
| `--param trace_id %TID%` | fills `{trace_id:String}` in the file: a **query parameter**, safe from SQL injection (Bash: `--param_trace_id=...`) |

A `/flaky` trace has one span: the frontend answered by itself. For a **two-service** trace, take
a `/checkout`:

```bat
for /f %t in ('ch --format TabSeparated "SELECT TraceId FROM otel.otel_traces WHERE SpanName = 'GET /checkout' ORDER BY Timestamp DESC LIMIT 1"') do @set CID=%t
ch --param trace_id %CID% < %Q%\07-one-trace-tree.sql
```

```
   +---------------------Timestamp-+-ServiceName---+-SpanName------+-SpanKind-+-SpanId-----------+-ParentSpanId-----+---ms-+-StatusCode-+
1. | 2026-12-18 03:43:50.720442944 | shop-frontend | GET /checkout | Server   | 132c7c8886f632f4 |                  | 86.3 | Unset      |
2. | 2026-12-18 03:43:50.730769998 | shop-frontend | GET           | Client   | f2185073558f01bd | 132c7c8886f632f4 | 72.7 | Unset      |
3. | 2026-12-18 03:43:50.761016857 | shop-backend  | GET /price    | Server   | ec805f0e57d250a4 | f2185073558f01bd | 37.2 | Unset      |
   +-------------------------------+---------------+---------------+----------+------------------+------------------+------+------------+
```

Follow the `ParentSpanId` column: row 3's parent is row 2, row 2's parent is row 1. The trace
**crossed a service boundary**, because `RequestsInstrumentor` put the trace id in a `traceparent`
header and the backend's Flask instrumentation picked it up. Of the 86 ms, 37 ms were spent in the
backend.

Where did the JSON fields go? One full log row, one column per line:

```bat
ch --format Vertical "SELECT * FROM otel.otel_logs WHERE ServiceName = 'shop-frontend' ORDER BY Timestamp DESC LIMIT 1"
```

```
Row 1:
──────
Timestamp:          2026-12-18 03:44:01.364789504
TraceId:            9d4a04188afbe8568afcd46e77a31305
SeverityText:       INFO
ServiceName:        shop-frontend
Body:               request
ResourceAttributes: {'deployment.environment':'local','k8s.cluster.name':'ai-ops-training','service.name':'shop-frontend','telemetry.sdk.language':'python',...}
LogAttributes:      {'code.filepath':'/app/app.py','code.function':'_log_request','code.lineno':'93','duration_ms':'601.7','path':'/slow','status':'200'}
...
```

`path`, `status` and `duration_ms` are in **`LogAttributes`** (as strings), the `OTEL_RESOURCE_ATTRIBUTES`
from the manifest are in **`ResourceAttributes`** (Exercise 4). The `──────` line under `Row 1:` is
ClickHouse's own; it may show as other characters in your console.

## Step 10. Break it

The skill: from the **collector's log**, know which hop broke. Try one break, then undo it.

**Scale ClickHouse to zero** (the store is gone; the Service still exists):

```bat
kubectl -n observability scale statefulset/clickhouse --replicas=0
kubectl -n observability wait --for=delete pod/clickhouse-0 --timeout=120s
for /l %i in (1,1,10) do @curl.exe -s -o NUL -w "%{http_code} " http://shop.localhost:8080/checkout
```

```
statefulset.apps/clickhouse scaled
pod/clickhouse-0 condition met
200 200 200 200 200 200 200 200 200 200
```

The app doesn't notice: it sends to the gateway, which is up. Wait 30 s, then read the gateway's
log:

```bat
kubectl -n observability logs deploy/otel-gateway --tail=30 | findstr /i /c:"Exporting failed" /c:"connection refused" /c:"no such host"
```

Output (real; each line is long, the important parts shown):

```
2026-12-18T03:45:30.962Z  info  internal/retry_sender.go:136  Exporting failed. Will retry the request after interval.  {..., "otelcol.component.id": "clickhouse", ..., "error": "dial tcp 10.96.191.56:9000: connect: connection refused", "interval": "20.552787526s"}
```

- **Which hop:** `"otelcol.component.id": "clickhouse"`: the exporter, the last hop.
- **Why:** `connection refused` on port 9000: the Service's IP answered, but no pod behind it.
  (`no such host` would mean the Service itself is gone; `Authentication failed`, a wrong password:
  Exercise 6.)
- **What it does about it:** `retry_on_failure`, with growing pauses (`interval` was already 20 s),
  for up to `max_elapsed_time: 300s`, buffering in `sending_queue`.

`findstr /c:"A" /c:"B"` = lines with phrase A **or** phrase B; `/i` = ignore case.

Bring ClickHouse back **within 5 minutes**, and check nothing was lost. Before the break there were
51 `GET /checkout` spans, and the 10 requests above add 10:

```bat
kubectl -n observability scale statefulset/clickhouse --replicas=1
kubectl -n observability rollout status statefulset/clickhouse --timeout=300s
ping -n 46 127.0.0.1 > nul
ch "SELECT count() AS checkout_spans FROM otel.otel_traces WHERE SpanName = 'GET /checkout'"
```

```
partitioned roll out complete: 1 new pods have been updated...
   +-checkout_spans-+
1. |             61 |
   +----------------+
```

**61: nothing was lost.** The batches waited in the gateway's queue and were written when ClickHouse
came back (the `ping` line just waits ~45 s for the next retry). Down longer than 5 minutes, those
batches are dropped, and the log says so. Two more breaks (wrong password, deleted Service) are
Exercise 6.

---

# Part D: Clean up

Days 18–21 build on all of this: **keep it running**. If you must free memory for a while:

```bat
kubectl -n apps scale deploy/shop-frontend deploy/shop-backend --replicas=0
kubectl -n observability scale deploy/otel-gateway --replicas=0
kubectl -n observability scale statefulset/clickhouse --replicas=0
```

ClickHouse's data stays on its PVC. Bring everything back with `--replicas=1`.

Remove everything (only when you're done with Days 17–21):

```bat
kubectl -n apps delete deploy,svc shop-frontend shop-backend & kubectl -n apps delete ingress shop
helm uninstall otel-gateway -n observability
kubectl delete ns observability
```

- line 1: only the shop (in cmd, `&` runs the second command after the first);
- `kubectl delete ns observability` removes ClickHouse, its PVC (= all telemetry) and the Secret.

> **Don't** use the lesson's `kubectl delete -f shop.yaml`: the file contains `kind: Namespace`
> `apps`, so that **deletes the whole `apps` namespace**, including the Day 7 hello apps and Day 16's
> objects. Line 1 above removes only the shop. (Tested: the hello apps stayed.)

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `'ch' is not recognized as an internal or external command` | `day17\cmd` isn't on `PATH` in this window | `set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd` |
| `rollout status ... error: timed out waiting for the condition`, pod `ContainerCreating` | the image is still downloading (7 min each here) | `kubectl -n observability describe pod POD` → Events `Pulling image`; wait, run `rollout status` again |
| `RESTARTS 1` on `clickhouse-0` or `otel-gateway` right after the first start | the liveness probe killed it during a slow first start | nothing: it recovered. If it keeps restarting: `kubectl -n observability get events` |
| `clickhouse-0` `CreateContainerConfigError` | the Secret `clickhouse-credentials` doesn't exist | `new-ch-secret` (Step 1), then `kubectl -n observability delete pod clickhouse-0` |
| `new-ch-secret`: `error: failed to create secret secrets "clickhouse-credentials" already exists` | it ran before | nothing to do: keep the existing one (ClickHouse was started with it) |
| `ch`: `Authentication failed` | password in the Secret ≠ the one ClickHouse started with (Secret recreated after first start: the user is created only on the **first** start, with an empty data volume) | put the original password back, or delete the StatefulSet **and** PVC `data-clickhouse-0` and start fresh |
| `ch`: `Syntax error ... near '"'` | you used `"` for a string in SQL | ClickHouse strings use **single** quotes: `ch "... = 'shop-frontend'"` |
| `ch "... LIKE '%flaky%'"` at the prompt finds nothing or looks odd | cmd tries `%flaky%` as a variable | put such SQL in a `.sql` file and use `ch < file.sql` |
| `kubectl wait ... job/telemetrygen` times out; Job `Failed`; logs `Error: unknown flag: --service` | the course's Job file | use [`telemetrygen-job.yaml`](telemetrygen-job.yaml) (Step 4) |
| shop pods `Error` / `CrashLoopBackOff`, log `No module named 'pkg_resources'` | the course's Dockerfile with today's setuptools | build with [`shop.Dockerfile`](shop.Dockerfile), `kind load`, `rollout restart` (Step 6) |
| `curl.exe http://shop.localhost:8080/...` → `no available server` | Traefik has the route but no ready pod behind it | `kubectl -n apps get pods`; fix the pods first |
| `curl.exe http://shop.localhost:8080` → 404 | the Ingress isn't there or the host is wrong | `kubectl -n apps get ingress shop` |
| gateway `CrashLoopBackOff`, log mentions the clickhouse exporter at start | ClickHouse not reachable / wrong password **at start-up** (the exporter creates the schema when it starts) | fix ClickHouse first, then `kubectl -n observability rollout restart deploy/otel-gateway` |
| gateway log: `connection refused` to `:9000` | ClickHouse down | `kubectl -n observability get pods` |
| gateway log: `no such host` | the `clickhouse` Service is missing or the name is wrong | `kubectl -n observability get svc` |
| no shop data, telemetrygen data fine | the app has no / a wrong `OTEL_EXPORTER_OTLP_ENDPOINT`, or the image wasn't reloaded | `kubectl -n apps get deploy shop-frontend -o yaml`; check the env |
| shop pods `ErrImageNeverPull` / `ImagePullBackOff` | image not in kind | `kind load docker-image shop-observability:1.0 --name ai-ops-training` |
| `docker build` fails with `NotFound: forwarding Ping: no such job ...` | a hiccup in Docker Desktop's build service (happened to me once) | run the same `docker build` again |
| `echo %TID%` prints `ECHO is on.` or `%TID%` | the `for /f` found no ERROR log with a trace id | make `/flaky?rate=0.5` traffic, wait 15 s, run the `for /f` line again |
| `03`/`08` show nothing | they only look at the last 15 minutes | make traffic again (Step 7) |
| `StatusCode` filter finds nothing | different spelling in your exporter version | run `08-failed-spans.sql`'s first query |

---

# Part F: Cheat sheet

```bat
rem once per window
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd
set Q=day-17-observability\observability\queries

rem Secret, ClickHouse, gateway
kubectl create namespace observability --dry-run=client -o yaml | kubectl apply -f -
new-ch-secret
kubectl apply -f day-17-observability\observability\clickhouse.yaml
helm upgrade --install otel-gateway open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f day-17-observability\observability\otel-gateway-values.yaml
kubectl apply -f heyjobs-labs\day17\telemetrygen-job.yaml

rem Shop
docker build -f heyjobs-labs\day17\shop.Dockerfile -t shop-observability:1.0 day-17-observability\observability\shop
kind load docker-image shop-observability:1.0 --name ai-ops-training
kubectl apply -f day-17-observability\observability\shop.yaml
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3
for /l %i in (1,1,50) do @curl.exe -s -o NUL http://shop.localhost:8080/checkout

rem SQL
ch "SHOW TABLES FROM otel"
ch < %Q%\05-span-latency-by-service.sql
for /f %t in ('ch --format TabSeparated "SELECT TraceId FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' ORDER BY Timestamp DESC LIMIT 1"') do @set TID=%t
ch --param trace_id %TID% < %Q%\07-one-trace-tree.sql
ch --format Vertical "SELECT * FROM otel.otel_logs ORDER BY Timestamp DESC LIMIT 1"

rem Pipeline health
kubectl -n observability logs deploy/otel-gateway --tail=30
kubectl -n observability get pods

rem Password, if you ever need it
kubectl -n observability get secret clickhouse-credentials -o go-template="{{.data.password | base64decode}}"
```

(`rem` starts a comment line in cmd. `INJECT_ERROR_RATE=0.3` turns faults on; `0` turns them off.)
