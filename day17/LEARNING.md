# LEARNING: Observability with OpenTelemetry and ClickHouse (Day 17)

A reference for Day 17: an app that emits **structured logs and traces** through the **OpenTelemetry
SDK**, a **collector gateway** as the single front door, and **ClickHouse** as the store I query with
SQL. Companion to `day18/LEARNING.md` (cluster metrics into the same store). Written for future me.

---

## 0. The pieces

| Piece | What it is | Where |
|---|---|---|
| **OpenTelemetry SDK** (Python 1.27) | library in the app: creates spans and log records, sends OTLP | `shop/telemetry.py` |
| **Instrumentation** (Flask, requests) | automatic spans for incoming requests and outgoing calls; passes the trace id in a `traceparent` header | same |
| **Collector** (`otel/opentelemetry-collector-contrib`, 0.163.2 via chart 0.178.2) | receive → process → export. Contrib image = has the clickhouse exporter | Deployment `otel-gateway`, ns `observability` |
| **ClickHouse 24.8** | column database; tables `otel.otel_logs`, `otel.otel_traces`, `otel.otel_metrics_*` | StatefulSet `clickhouse`, pod `clickhouse-0` |
| **telemetrygen** | sends fake traces/logs to prove the pipeline | Job, Step 4 |
| **`ch.ps1`** | my PowerShell `ch`: SQL on stdin → `clickhouse-client` inside the pod | `heyjobs-labs/day17/ch.ps1` |

Ports: OTLP **4317** gRPC / **4318** HTTP (collector); ClickHouse **9000** native TCP / **8123** HTTP.

---

## 1. Mental model

```
 app (SDK) ──OTLP──▶ collector: receivers → memory_limiter → batch → exporters ──▶ ClickHouse
                                                                  └─ debug (log line per batch)
```

- Logs = *what happened*; metrics = *how much / how often*; traces = *where the time went*.
- **TraceId joins logs and traces.** Error log → TraceId → span tree → all logs of that request.
- The app only knows one address (`OTEL_EXPORTER_OTLP_ENDPOINT`). Everything else (where data goes,
  batching, retries, the DB password) lives in the gateway.
- Prove the pipeline with synthetic data (telemetrygen) **before** blaming the app.

---

## 2. Key commands (PowerShell)

```powershell
. C:\Workspace\aiops-training\heyjobs-labs\day17\ch.ps1          # load ch, once per window
ch 'SHOW TABLES FROM otel'
Get-Content day-17-observability\observability\queries\05-span-latency-by-service.sql | ch
ch 'SELECT * FROM otel.otel_logs ORDER BY Timestamp DESC LIMIT 1' -Format Vertical
$TID = ch "SELECT TraceId FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' ORDER BY Timestamp DESC LIMIT 1" -Format TabSeparated
Get-Content day-17-observability\observability\queries\07-one-trace-tree.sql | ch -Param @{ trace_id = $TID }
kubectl -n observability logs deploy/otel-gateway --tail=30       # is the pipeline moving? what failed?
1..50 | ForEach-Object { curl.exe -s -o NUL http://shop.localhost:8080/checkout }   # traffic
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3                    # faults on, no rebuild
```

SQL I'll reuse:

| Want | SQL |
|---|---|
| ms from nanoseconds | `Duration / 1e6` |
| percentiles | `quantile(0.95)(Duration)` (approximate); `quantileExact` if it must be exact |
| per minute | `GROUP BY toStartOfMinute(Timestamp)` |
| root spans only | `ParentSpanId = ''` |
| one map key | `LogAttributes['path']`, `ResourceAttributes['k8s.cluster.name']` |
| all keys used | `SELECT DISTINCT arrayJoin(mapKeys(LogAttributes)) FROM otel.otel_logs` |
| retention | `SHOW CREATE TABLE otel.otel_logs` → the `TTL` line |

---

## 3. Gotchas

- **PowerShell 5.1 strips `"` from program arguments.** SQL goes to ClickHouse on **stdin** (that's
  why `ch` exists). SQL strings use single quotes anyway: `ch "... = 'x'"`.
- No `<` in PowerShell: `ch < file.sql` → `Get-Content file.sql | ch`.
- `--format Pretty...` draws Unicode boxes that a Windows console garbles: `ch` sets
  `output_format_pretty_grid_charset=ASCII`.
- The password never leaves the cluster: `ch` lets the pod's shell expand `$CLICKHOUSE_PASSWORD`.
- **Spellings drift between exporter versions**: `StatusCode` `Error` vs `STATUS_CODE_ERROR`,
  `SpanKind` `Server` vs `SPAN_KIND_SERVER`. Run `SELECT DISTINCT` first; trust `DESCRIBE`.
- gunicorn + OpenTelemetry: start the SDK in `post_fork` (exporter threads don't survive a fork).
- The app logs twice: JSON on stdout (for `kubectl logs`) and an OTLP record (for ClickHouse). In
  ClickHouse the message is the **Body** (`request`) and the `extra=` fields are **LogAttributes**.
- ClickHouse creates the `otel` user **only on the first start** with an empty volume. Changing the
  Secret later doesn't change the password; it just breaks every client.
- The gateway's clickhouse exporter creates the schema **when it starts**: if ClickHouse is down or
  the password is wrong at that moment, the collector may not start at all.
- `shop.yaml` contains `kind: Namespace apps`: `kubectl delete -f shop.yaml` deletes the **whole**
  `apps` namespace.
- `chart 0.178.2` → collector 0.163.2. Pin the chart version; the default receivers (jaeger, zipkin,
  prometheus) are removed with `null`.

---

## 4. Results (fill in)

| Thing | My result |
|---|---|
| ClickHouse version (`ch 'SELECT version()'`) | ... |
| Tables in `otel` after the gateway started | ... |
| telemetrygen spans counted | ... (expected 60) |
| `StatusCode` / `SpanKind` spellings in my data | ... |
| p95 of `GET /checkout` (shop-frontend) | ... ms |
| Where `path`/`status` ended up (LogAttributes or Body) | ... |
| TTL line from `SHOW CREATE TABLE otel.otel_logs` | ... |

## 5. What broke, and how I found it

- ...
- ...
