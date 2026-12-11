# Day 17 tutorial: observability (logs, metrics and traces with OpenTelemetry and ClickHouse)

A step-by-step walkthrough you can do from zero. Every manifest is explained line by line, and every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).
The PowerShell `ch` helper used everywhere is [`ch.ps1`](ch.ps1).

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

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8 GB, 4 CPUs), kind cluster
`kind-ai-ops-training`. **Honest status:** the cluster was shared with other work today, so **nothing
from this day was installed on it**, and a local Docker rehearsal of the pipeline (ClickHouse +
collector + shop in plain containers) was **stopped because the machine ran out of memory**, so it
produced no results. What I did run: `helm template` (renders locally, installs nothing) of
`open-telemetry/opentelemetry-collector` **0.178.2** with `otel-gateway-values.yaml`: it brings
collector **0.163.2** and the rendered configuration shown in Step 3 is real. I also checked that
every `.sql` file is plain ASCII (safe to pipe from PowerShell 5.1). **Every other output below is
marked expected (not run)**: what the course and the tools say you should see. Column names and
status spellings depend on the exporter version: the course itself says "trust `DESCRIBE` over this
course", and so do I.

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 3 hours. **Cost:** nothing.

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
- `kubectl`, `helm`, `kind`, `docker` (`Get-Command kubectl, helm, kind, docker`).
- `curl.exe` (ships with Windows 10).

## A1. Memory: what today adds, and what to switch off first

| New today | Requests → limit (from the manifests) |
|---|---|
| ClickHouse (`clickhouse-0`) | 512 Mi → **1.5 Gi**, plus a 5 Gi volume |
| Gateway collector (`otel-gateway`) | 128 Mi → 512 Mi |
| `shop-frontend` + `shop-backend` | 96 Mi → 256 Mi each |
| telemetrygen Job (Step 4, a minute) | small |

Expect roughly **0.8 to 1.5 GB more in use**. With Forgejo and its runner already running on ~8 GB,
switch off first:

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0   # the Day 10 runner + Docker-in-Docker (up to 2 Gi)
kubectl -n platform get deploy                                 # nexus should already be 0/0
kubectl -n apps get deploy                                     # the Day 7 hello apps: scale to 0 if tight
docker stats --no-stream                                       # the kind node's MEM USAGE = your whole cluster
```

(Undo any of them later with `--replicas=1`.)

## A2. PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `$NAME = value`, never `NAME=$(...)` | Bash syntax gives *"The term 'NAME=...' is not recognized"* |
| 2 | **`curl.exe`**, never `curl` | `curl` is `Invoke-WebRequest` in Windows PowerShell |
| 3 | Never pass SQL, JSON or jq filters **with `"` inside** as a program argument | Windows PowerShell 5.1 strips inner double quotes. That's why `ch` sends SQL on **stdin** |
| 4 | `cat file \| ch` → `Get-Content file \| ch`; `ch < file` → `Get-Content file \| ch`; `grep` → `Select-String`; `tail -n 4` → `Select-Object -Last 4` | no `<` redirect in PowerShell |
| 5 | Decode Kubernetes secrets with `[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(...))` | there's no `base64 -d` |
| 6 | Long lines continue with a **backtick** at the very end | Bash uses `\` |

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
`LogAttributes['customer']`.

---

# Part C: The walkthrough

## Step 1. ClickHouse

The password must exist **before** ClickHouse starts, and must never be in git. Generate one and
create the Secret:

```powershell
cd C:\Workspace\aiops-training
kubectl create namespace observability --dry-run=client -o yaml | kubectl apply -f -
$b = New-Object byte[] 18
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
$CH_PW = -join ($b | ForEach-Object { $_.ToString('x2') })       # 36 random hex characters
kubectl -n observability create secret generic clickhouse-credentials --from-literal=password=$CH_PW
Remove-Variable CH_PW, b                                        # forget it in this window; it's in the Secret
```

| Line | Bash equivalent | What it does |
|---|---|---|
| `kubectl create namespace X --dry-run=client -o yaml \| kubectl apply -f -` | same | "create if missing": `create` only prints the YAML, `apply` creates or leaves it. Safe to re-run |
| `New-Object byte[] 18` + `RandomNumberGenerator ... GetBytes($b)` | `tr -dc ... < /dev/urandom` | 18 cryptographically random bytes |
| `-join ($b \| ForEach-Object { $_.ToString('x2') })` | `head -c 24` | each byte as two hex digits, joined: letters and digits only, so no quoting trouble anywhere |
| `create secret generic NAME --from-literal=password=...` | same | a Secret with one key, `password` |
| `Remove-Variable` | `unset` | the value stays only in the cluster |

You'll never type this password: the `ch` helper (Step 2) uses it **inside** the pod. If you ever
need it on your machine:

```powershell
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n observability get secret clickhouse-credentials -o jsonpath='{.data.password}')))
```

(Secrets store values base64-encoded; that line is PowerShell's `| base64 -d`.)

File: `day-17-observability/observability/clickhouse.yaml`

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

```powershell
kubectl apply -f day-17-observability\observability\clickhouse.yaml
kubectl -n observability rollout status statefulset/clickhouse --timeout=300s
```

Expected (the course's output):

```
namespace/observability unchanged
service/clickhouse created
statefulset.apps/clickhouse created
partitioned roll out complete: 1 new pods have been updated...
```

The first start pulls a ~300 MB image; give it a few minutes.

## Step 2. The `ch` helper

The course runs SQL with a Bash alias, `cat file.sql | ch`. In PowerShell use the function in
[`ch.ps1`](ch.ps1). Load it once per window (the leading `. ` = **dot-source**: keep the function
after the script finishes):

```powershell
. C:\Workspace\aiops-training\heyjobs-labs\day17\ch.ps1
ch 'SELECT version()'
#  expected: a one-cell table with 24.8.x
```

What it does, in one line: pipes your SQL into
`kubectl -n observability exec -i clickhouse-0 -- sh -c "exec clickhouse-client --user otel --password $CLICKHOUSE_PASSWORD --database otel --multiquery --format PrettyCompactMonoBlock --output_format_pretty_grid_charset=ASCII"`.

| Piece | Why |
|---|---|
| SQL on **stdin** (`$sql \| kubectl exec -i ...`) | PowerShell never passes it as an argument, so its quotes survive (rule 3) |
| `sh -c "... $CLICKHOUSE_PASSWORD ..."` with a backtick before `$` in the .ps1 | PowerShell leaves `$CLICKHOUSE_PASSWORD` alone; the shell **inside the pod** expands it from the env var the StatefulSet set. The password never touches your laptop |
| `--multiquery` | a file may hold several statements separated by `;` |
| `--format PrettyCompactMonoBlock` | a readable table. Without it, non-interactive output is tab-separated |
| `--output_format_pretty_grid_charset=ASCII` | draw the table with `+ - \|`: the default Unicode box lines come out garbled in a Windows console |
| `-Param @{ trace_id = $T }` | becomes `--param_trace_id=...` for queries with `{trace_id:String}` |
| `-Format Vertical` | one column per line: good for `SELECT *` |

Usage:

```powershell
ch 'SHOW TABLES FROM otel'                                                   # a query (single quotes around it)
Get-Content day-17-observability\observability\queries\02-recent-logs.sql | ch   # a file
ch "SELECT count() FROM otel.otel_logs WHERE ServiceName = 'shop-frontend'"      # single quotes INSIDE: use double outside
```

> If loading it says *"running scripts is disabled on this system"*:
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once.

## Step 3. The gateway collector

File: `day-17-observability/observability/otel-gateway-values.yaml`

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

```powershell
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo update
helm show values open-telemetry/opentelemetry-collector --version 0.178.2 | Select-String '^(mode|image|fullnameOverride|extraEnvs|config):'
helm upgrade --install otel-gateway open-telemetry/opentelemetry-collector --version 0.178.2 -n observability `
  -f day-17-observability\observability\otel-gateway-values.yaml
kubectl -n observability rollout status deploy/otel-gateway --timeout=180s
```

| Piece | Meaning |
|---|---|
| `helm show values CHART --version V \| Select-String '^(mode\|image\|...):'` | list the chart's top-level keys you're about to override, with their defaults (Bash: `grep -n -E`) |
| `helm upgrade --install REL CHART --version V -n NS -f FILE` | install or upgrade release `otel-gateway`, pinned to chart 0.178.2 |

Expected (the course's output):

```
Release "otel-gateway" does not exist. Installing it now.
NAME: otel-gateway
STATUS: deployed
deployment "otel-gateway" successfully rolled out
```

**What I verified** (`helm template` with this file, 2026-12-11): chart 0.178.2 runs image
`otel/opentelemetry-collector-contrib:0.163.2`, creates ServiceAccount, ConfigMap, Service and
Deployment all named `otel-gateway`, and the rendered config is exactly the one above plus two things
the chart adds itself: a `health_check` extension on port 13133 (the pod's probes use it) and the
collector's own metrics on port 8888.

## Step 4. Prove the pipeline with telemetrygen

Before any real app: send synthetic data and see it arrive. That way, if the shop later shows
nothing, you know the pipeline itself works.

File: `day-17-observability/observability/telemetrygen-job.yaml`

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
                 "--service", "telemetrygen", "--logs", "20", "--body", "hello from telemetrygen"]
```

```powershell
kubectl apply -f day-17-observability\observability\telemetrygen-job.yaml
kubectl -n observability wait --for=condition=complete job/telemetrygen --timeout=120s
kubectl -n observability logs deploy/otel-gateway | Select-String 'Traces|Logs' | Select-Object -Last 4
```

| Piece | Meaning |
|---|---|
| `kubectl wait --for=condition=complete job/X` | block until the Job succeeded (or the timeout) |
| `\| Select-String 'Traces\|Logs' \| Select-Object -Last 4` | the debug exporter's summary lines, last four (Bash: `grep -E ... \| tail -n 4`) |

Expected (not run), lines like:

```
... info  Traces  {"otelcol.component.kind": "exporter", "otelcol.component.id": "debug", ..., "resource spans": 1, "spans": 60}
... info  Logs    {"otelcol.component.kind": "exporter", "otelcol.component.id": "debug", ..., "resource logs": 1, "log records": 20}
```

20 traces × (1 root + 2 children) = **60 spans**. Now the store:

```powershell
Get-Content day-17-observability\observability\queries\01-tables-and-schema.sql | ch
ch "SELECT ServiceName, count() FROM otel.otel_traces GROUP BY ServiceName"
#  telemetrygen   60          ← expected
```

`01-tables-and-schema.sql` runs `SHOW TABLES FROM otel` and `DESCRIBE` on both tables. **Read the
`DESCRIBE` output once**: the column names (`Timestamp`, `TraceId`, `SpanId`, `ParentSpanId`,
`ServiceName`, `SpanName`, `SpanKind`, `Duration`, `StatusCode`, `SpanAttributes`, ... for traces;
`Timestamp`, `TraceId`, `SeverityText`, `Body`, `LogAttributes`, `ResourceAttributes`, ... for logs)
come from **your** exporter version. All queries in the course assume them.

## Step 5. The shop app, file by file

Folder: `day-17-observability/observability/shop/`. One image, deployed **twice**: as
`shop-frontend` (which calls the backend) and `shop-backend`.

**`requirements.txt`**: Flask, gunicorn, requests, and the OpenTelemetry pieces, all pinned:
`opentelemetry-api/sdk 1.27.0` (the SDK), `opentelemetry-exporter-otlp-proto-http` (sends OTLP over
HTTP to port 4318), `opentelemetry-instrumentation-flask` and `-requests` (0.48b0: create spans
automatically for every incoming Flask request and every outgoing `requests` call).

**`Dockerfile`**:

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
| `/healthz` | `{"status":"ok"}`, **not logged** | the readiness probe |
| `/checkout` | frontend: calls backend `/price`, then answers | a **2-service trace** |
| `/price` | backend: sleeps 5–30 ms, returns a price | |
| `/flaky?rate=0.3` | HTTP 500 for ~30% of calls, logs `injected failure in flaky` at ERROR | errors on demand |
| `/slow?ms=800` | sleeps, then answers | latency on demand |
| `/burn?ms=200`, `/alloc?mb=50`, `/free` | burn CPU / keep memory | Day 18 demos |

Environment variables `INJECT_ERROR_RATE` (0..1) and `INJECT_LATENCY_MS` add failures/latency to
`/checkout` and `/price` without a rebuild (`kubectl set env`): that's how Days 19–20 run drills.

## Step 6. Build, load, deploy the shop

File: `day-17-observability/observability/shop.yaml` (one of the two Deployments; the other is the same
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

`shop.yaml` also contains `kind: Namespace` `apps`: harmless, the namespace already exists (Day 7).

```powershell
cd day-17-observability\observability
docker build -t shop-observability:1.0 shop
kind load docker-image shop-observability:1.0 --name ai-ops-training
kubectl apply -f shop.yaml
kubectl -n apps rollout status deploy/shop-backend --timeout=180s
kubectl -n apps rollout status deploy/shop-frontend --timeout=180s
cd C:\Workspace\aiops-training
```

| Line | What it does |
|---|---|
| `docker build -t NAME:TAG shop` | build the image from the `shop` folder's Dockerfile |
| `kind load docker-image NAME:TAG --name ai-ops-training` | copy the image from your Docker into the kind node (the node has its own image store) |
| two `rollout status` lines | wait for each Deployment (the course gives both on one line; one per line is the safe form) |

```powershell
curl.exe -s http://shop.localhost:8080/checkout
#  {"order":"ok","pod":"shop-frontend-...","price":{"item":"widget","pod":"shop-backend-...","price":23.41}}   ← expected
```

## Step 7. Make traffic

```powershell
1..50 | ForEach-Object { curl.exe -s -o NUL http://shop.localhost:8080/checkout }
1..20 | ForEach-Object { curl.exe -s -o NUL "http://shop.localhost:8080/flaky?rate=0.5" }
1..5  | ForEach-Object { curl.exe -s -o NUL "http://shop.localhost:8080/slow?ms=600" }
```

| Piece | Meaning |
|---|---|
| `1..50 \| ForEach-Object { ... }` | run the block 50 times (Bash: `for i in $(seq 50); do ...; done`) |
| `-o NUL` | throw the body away (`NUL` = Windows' `/dev/null`) |
| quotes around URLs with `?` | keeps the URL one piece |

Wait ~10 s (the SDK batches, then the gateway batches for up to 5 s), then check stdout and the store:

```powershell
kubectl -n apps logs deploy/shop-frontend --tail=3
#  {"ts": "...", "level": "INFO", "service": "shop-frontend", "message": "request", "trace_id": "4bf9...", "span_id": "00f0...", "path": "/checkout", "status": 200, "duration_ms": 21.3}
ch "SELECT ServiceName, count() FROM otel.otel_logs GROUP BY ServiceName"
```

## Step 8. Ask questions with SQL

```powershell
$Q = 'day-17-observability\observability\queries'
Get-Content $Q\02-recent-logs.sql | ch              # newest 20 log lines, any service
Get-Content $Q\03-errors-by-service.sql | ch        # ERROR logs per service, last 15 min
Get-Content $Q\05-span-latency-by-service.sql | ch  # count, p50/p95/p99 per service + span name
Get-Content $Q\06-slowest-traces.sql | ch           # the 10 slowest root spans: pick a TraceId
Get-Content $Q\08-failed-spans.sql | ch             # which StatusCode spellings exist, then failures per span
```

Reading `05` (expected shape, not run):

```
+-ServiceName---+-SpanName-------+-spans-+-p50_ms-+-p95_ms-+-p99_ms-+
| shop-frontend | GET /slow      |     5 |  601.2 |  603.0 |  603.4 |
| shop-frontend | GET /checkout  |    50 |   24.0 |   41.5 |   55.0 |
| shop-backend  | GET /price     |    50 |   19.1 |   31.2 |   33.0 |
| shop-frontend | GET            |    50 |   21.3 |   38.0 |   50.2 |   ← the CLIENT span: frontend calling backend
+---------------+----------------+-------+--------+--------+--------+
```

| SQL piece | Meaning |
|---|---|
| `quantile(0.95)(Duration)` | the 95th percentile: 95% of spans were faster. ClickHouse's `quantile` is approximate (sampled), fine for monitoring |
| `/ 1e6` | `Duration` is in **nanoseconds**: ÷ 1,000,000 = ms |
| `ParentSpanId = ''` | a **root** span: the whole request as the first service saw it |
| `StatusCode IN ('Error', 'STATUS_CODE_ERROR')` | the spelling changed between exporter versions; `08` lists yours first |
| `SeverityText IN ('ERROR', 'Error', 'error')` | same idea for log levels |
| `WHERE Timestamp > now() - INTERVAL 15 MINUTE` | always filter on time first: the tables are sorted by it |

Why percentiles, not the average: an average of 20 ms hides that 1 request in 20 takes 600 ms. p95 and
p99 describe the users who wait the most.

## Step 9. One request, end to end

The flow you'll use in every incident: **an error log → its TraceId → the whole trace → its logs**.

```powershell
# 1. the newest ERROR log line that has a trace id
ch "SELECT Timestamp, ServiceName, TraceId, LogAttributes['path'] AS path FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' ORDER BY Timestamp DESC LIMIT 1"
# 2. keep the id in a variable (TabSeparated: just the value, no table)
$TID = ch "SELECT TraceId FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' ORDER BY Timestamp DESC LIMIT 1" -Format TabSeparated
$TID                                   # 32 hex characters
# 3. its span tree, and all its log lines
Get-Content $Q\07-one-trace-tree.sql | ch -Param @{ trace_id = $TID }
Get-Content $Q\04-logs-for-one-trace.sql | ch -Param @{ trace_id = $TID }
```

| Piece | Meaning |
|---|---|
| `$TID = ch "..." -Format TabSeparated` | capture the output in a variable (Bash: `TID=$(...)`); TabSeparated prints only the value |
| `-Param @{ trace_id = $TID }` | fills `{trace_id:String}` in the file: a **query parameter**, safe from SQL injection (Bash: `--param_trace_id=...`) |

Expected for a `/checkout` trace (not run): three spans, `shop-frontend GET /checkout` (SERVER, root),
`shop-frontend GET` (CLIENT, its child) and `shop-backend GET /price` (SERVER, the client span's
child): the trace **crossed a service boundary**, because `RequestsInstrumentor` put the trace id in
a `traceparent` header and the backend's Flask instrumentation picked it up.

If `LogAttributes['path']` is empty in your data, `DESCRIBE otel.otel_logs` and a
`ch 'SELECT * FROM otel.otel_logs ORDER BY Timestamp DESC LIMIT 1' -Format Vertical` show where the
fields went (Exercise 4).

## Step 10. Break it

The skill: from the **collector's log**, know which hop broke. Try one break, then undo it.

**Scale ClickHouse to zero** (the store is gone; the Service still exists):

```powershell
kubectl -n observability scale statefulset/clickhouse --replicas=0
1..10 | ForEach-Object { curl.exe -s -o NUL http://shop.localhost:8080/checkout }
kubectl -n observability logs deploy/otel-gateway --tail=20 | Select-String 'error|Exporting failed'
#  expected (not run): ... "Exporting failed. Will retry the request after interval." ... "clickhouse" ...
#                      ... dial tcp 10.96.x.y:9000: connect: connection refused
kubectl -n observability scale statefulset/clickhouse --replicas=1
```

The app doesn't notice (it sends to the gateway, which is up), the debug exporter keeps printing,
and the clickhouse exporter retries with back-off for up to `max_elapsed_time: 300s`, buffering in
`sending_queue`. Bring ClickHouse back within 5 minutes and nothing is lost; later than that, those
batches are dropped (the log says so). Two more breaks (wrong password, deleted Service) are
Exercise 6.

---

# Part D: Clean up

Days 18–21 build on all of this: **keep it running**. If you must free memory for a while:

```powershell
kubectl -n apps scale deploy/shop-frontend deploy/shop-backend --replicas=0
kubectl -n observability scale deploy/otel-gateway --replicas=0
kubectl -n observability scale statefulset/clickhouse --replicas=0      # data stays on the PVC
```

Remove everything (only when you're done with Days 17–21):

```powershell
kubectl delete -f day-17-observability\observability\shop.yaml --ignore-not-found   # careful: also deletes namespace apps!
helm uninstall otel-gateway -n observability
kubectl delete ns observability          # ClickHouse, its PVC (= all telemetry) and the Secret
```

> `shop.yaml` contains `kind: Namespace` `apps`, so `kubectl delete -f shop.yaml` **deletes the whole
> `apps` namespace**, including the Day 7 hello apps. To remove only the shop:
> `kubectl -n apps delete deploy,svc shop-frontend shop-backend; kubectl -n apps delete ingress shop`.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `clickhouse-0` `CreateContainerConfigError` | the Secret `clickhouse-credentials` doesn't exist | create it (Step 1), then `kubectl -n observability delete pod clickhouse-0` |
| `ch`: `running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `ch`: `The term 'ch' is not recognized` | not loaded in this window, or loaded without the leading `. ` | `. C:\...\day17\ch.ps1` |
| `ch`: `Authentication failed` | password in the Secret ≠ the one ClickHouse started with (Secret recreated after first start: the user is created only on the **first** start, with an empty data volume) | put the original password back, or delete the StatefulSet **and** PVC `data-clickhouse-0` and start fresh |
| `ch` prints `?` instead of a character | PowerShell 5.1 sends stdin as ASCII | keep SQL ASCII (all course files are) |
| `Syntax error ... near '"'` in SQL you typed | you used `"` for a string in SQL | ClickHouse strings use **single** quotes: `ch "... = 'shop-frontend'"` |
| gateway `CrashLoopBackOff`, log mentions the clickhouse exporter at start | ClickHouse not reachable / wrong password **at start-up** (the exporter creates the schema when it starts) | fix ClickHouse first, then `kubectl -n observability rollout restart deploy/otel-gateway` |
| gateway log: `connection refused` to `:9000` | ClickHouse down | `kubectl -n observability get pods` |
| gateway log: `no such host` | the `clickhouse` Service is missing or the name is wrong | `kubectl -n observability get svc` |
| no shop data, telemetrygen data fine | the app has no / a wrong `OTEL_EXPORTER_OTLP_ENDPOINT`, or the image wasn't reloaded | `kubectl -n apps get deploy shop-frontend -o yaml`; check the env |
| shop pods `ErrImageNeverPull` / `ImagePullBackOff` | image not in kind | `kind load docker-image shop-observability:1.0 --name ai-ops-training` |
| `curl.exe http://shop.localhost:8080` → 404 | the Ingress isn't there or the host is wrong | `kubectl -n apps get ingress shop` |
| `$TID` is empty | no ERROR log with a trace id yet | make `/flaky?rate=0.5` traffic, wait 10 s |
| `StatusCode` filter finds nothing | different spelling in your exporter version | run `08-failed-spans.sql`'s first query |
| PowerShell: `A parameter cannot be found that matches parameter name 's'` | `curl` instead of `curl.exe` | `curl.exe` |

---

# Part F: Cheat sheet

```powershell
# Secret, ClickHouse, gateway
kubectl -n observability create secret generic clickhouse-credentials --from-literal=password=$CH_PW
kubectl apply -f day-17-observability\observability\clickhouse.yaml
helm upgrade --install otel-gateway open-telemetry/opentelemetry-collector --version 0.178.2 -n observability -f day-17-observability\observability\otel-gateway-values.yaml
kubectl apply -f day-17-observability\observability\telemetrygen-job.yaml
# Shop
docker build -t shop-observability:1.0 day-17-observability\observability\shop
kind load docker-image shop-observability:1.0 --name ai-ops-training
kubectl apply -f day-17-observability\observability\shop.yaml
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3      # faults on (0 = off)
# SQL
. .\heyjobs-labs\day17\ch.ps1
ch 'SHOW TABLES FROM otel'
Get-Content day-17-observability\observability\queries\05-span-latency-by-service.sql | ch
Get-Content day-17-observability\observability\queries\07-one-trace-tree.sql | ch -Param @{ trace_id = $TID }
ch 'SELECT * FROM otel.otel_logs ORDER BY Timestamp DESC LIMIT 1' -Format Vertical
# Pipeline health
kubectl -n observability logs deploy/otel-gateway --tail=30
kubectl -n observability get pods
# Password, if you ever need it
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n observability get secret clickhouse-credentials -o jsonpath='{.data.password}')))
```
