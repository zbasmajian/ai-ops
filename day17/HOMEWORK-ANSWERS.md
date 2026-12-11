# Day 17 homework: answers, in detail

Assignments: `day-17-observability/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). Commands are Windows PowerShell 5.1 and use the `ch` helper
([`ch.ps1`](ch.ps1); load it with `. .\heyjobs-labs\day17\ch.ps1`).

**Status (2026-12-11):** none of these were run against the cluster (it was shared with other work
today, and a local Docker rehearsal was stopped for lack of memory). The queries are written against
the column names the course's own queries use (`Timestamp`, `Duration`, `TraceId`, `LogAttributes`,
...); outputs are marked **expected**. Where your exporter version may differ, the answer says how
to check.

| # | Exercise | Deliverable | Status |
|---|---|---|---|
| 1 | Signals table | `signals.md` | model answer below (no cluster needed) |
| 2 | Percentiles | `percentiles.sql` + output | query below; run it and paste your output |
| 3 | Find the failing request | notes + the trace | commands below |
| 4 | Add a field | changed `app.py`, image 1.1, query | code + commands below |
| 5 | Retention | notes | explanation below; paste your TTL line |
| 6 | Break it differently | the log line | commands + expected lines below |

---

## Exercise 1: Signals table

> Write three questions about the shop app, one best answered by logs, one by metrics, one by
> traces, and justify each.

### Model answer

| Signal | Question | Why this signal |
|---|---|---|
| **Logs** | "Which error message did `shop-backend` return for the failed checkouts at 14:05, and for which customer?" | A log line is one **event** with its full detail (message text, fields like `path`, `status`, later `customer`). Metrics only count; traces show timing, not the message |
| **Metrics** | "Is the error rate (or memory of `shop-frontend`) higher today than at the same time last week?" | A **trend over a long time** is a few numbers per minute: cheap to keep for weeks and fast to compare. Doing it from logs or spans means scanning millions of rows (and they expire after 72 h here) |
| **Traces** | "When `/checkout` is slow, is the time spent in the frontend itself or in its call to `shop-backend /price`?" | Only a trace shows the **parent/child spans of one request across services** with their durations, so you see which hop holds the time |

A good rule: metrics tell you **that** something is wrong (and alert), traces tell you **where**,
logs tell you **why**.

---

## Exercise 2: Percentiles

> A ClickHouse query for p50, p95 and p99 latency of `shop-backend` over the last 30 minutes, split by
> minute.

### Solution: `percentiles.sql`

```sql
-- p50 / p95 / p99 of shop-backend's request spans, per minute, last 30 minutes (Duration is in ns).
SELECT toStartOfMinute(Timestamp) AS minute,
       count() AS requests,
       round(quantile(0.50)(Duration) / 1e6, 1) AS p50_ms,
       round(quantile(0.95)(Duration) / 1e6, 1) AS p95_ms,
       round(quantile(0.99)(Duration) / 1e6, 1) AS p99_ms
FROM otel.otel_traces
WHERE ServiceName = 'shop-backend'
  AND SpanKind IN ('Server', 'SPAN_KIND_SERVER')       -- only the requests it SERVED
  AND Timestamp > now() - INTERVAL 30 MINUTE
GROUP BY minute
ORDER BY minute;
```

Save it in `heyjobs-labs\day17\percentiles.sql`, make traffic, run it:

```powershell
1..200 | ForEach-Object { curl.exe -s -o NUL http://shop.localhost:8080/checkout }
Get-Content heyjobs-labs\day17\percentiles.sql | ch
```

Expected shape (not run): one row per minute, `p50_ms` around 15–20 (the backend sleeps 5–30 ms),
`p95_ms` near 30, `p99_ms` close to the 30 ms ceiling.

### Things to notice

- `SpanKind` filter: without it you'd mix in any internal/client spans of the service. For
  `shop-backend` there's only the SERVER span, but for `shop-frontend` it matters (it has CLIENT spans).
- A minute with very few requests has unreliable p99 (with 10 requests, p99 is basically the max). Keep
  `count()` in the output so you can see it.
- `quantile` is approximate (reservoir sampling); `quantileExact` is exact and slower. For monitoring,
  approximate is fine.
- With faults: `kubectl -n apps set env deploy/shop-backend INJECT_LATENCY_MS=300`, wait 2 minutes,
  run again: all three percentiles jump by ~300 ms. Set it back to `0`.

---

## Exercise 3: Find the failing request

> Generate failures with `/flaky?rate=0.5`. From the logs alone, find a TraceId of a failed request,
> then fetch its span tree.

### Solution

```powershell
1..30 | ForEach-Object { curl.exe -s -o NUL "http://shop.localhost:8080/flaky?rate=0.5" }
# wait ~10 s for the batches

# 1. from the LOGS only: error lines with a trace id
ch "SELECT Timestamp, ServiceName, TraceId, Body, LogAttributes['path'] AS path, LogAttributes['status'] AS status FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' AND Timestamp > now() - INTERVAL 15 MINUTE ORDER BY Timestamp DESC LIMIT 5"

# 2. keep one id
$TID = ch "SELECT TraceId FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND TraceId != '' ORDER BY Timestamp DESC LIMIT 1" -Format TabSeparated
$TID

# 3. the span tree, and every log line of that request
Get-Content day-17-observability\observability\queries\07-one-trace-tree.sql | ch -Param @{ trace_id = $TID }
Get-Content day-17-observability\observability\queries\04-logs-for-one-trace.sql | ch -Param @{ trace_id = $TID }
```

### Expected (not run)

Each failed `/flaky` call writes **two** ERROR log lines with the same TraceId: `injected failure in
flaky` (from `_maybe_fail`) and `request` with `status` 500 (from `after_request`). The span tree is
one SERVER span `GET /flaky` of `shop-frontend` with an error `StatusCode` (Flask instrumentation
marks 5xx server spans as errors). `/flaky` doesn't call the backend, so it's a one-span trace; for a
richer tree, fail a checkout: `kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.5`,
call `/checkout`, and the tree shows the frontend SERVER span, its CLIENT span and the failing
backend SERVER span. Set the rate back to `0`.

### Things to notice

- If the `LogAttributes['status']` column is empty, the fields went elsewhere: see Exercise 4's
  `SELECT * ... -Format Vertical`.
- Why `TraceId != ''`: log lines written outside a request (start-up) have no trace.
- Using `-Param` (a query parameter) instead of pasting the id into the SQL string is the habit that
  prevents SQL injection.

---

## Exercise 4: Add a field

> Add a `customer` field to the JSON log of `/checkout` (read it from a query parameter). Rebuild as
> `shop-observability:1.1`, redeploy, and query for it.

### Solution

Work on a copy, so the course folder stays clean:

```powershell
Copy-Item -Recurse day-17-observability\observability\shop heyjobs-labs\day17\shop
```

Two edits in `heyjobs-labs\day17\shop\app.py`:

```python
# 1. JsonFormatter: also print "customer" on stdout when present
        for key in ("path", "status", "duration_ms", "customer"):

# 2. _log_request: pass it as an extra field on /checkout
@app.after_request
def _log_request(resp):
    if request.path != "/healthz":
        ms = round((time.perf_counter() - request.environ.get("t0", time.perf_counter())) * 1000, 1)
        level = logging.ERROR if resp.status_code >= 500 else logging.INFO
        extra = {"path": request.path, "status": resp.status_code, "duration_ms": ms}
        if request.path == "/checkout":
            extra["customer"] = request.args.get("customer", "anonymous")
        log.log(level, "request", extra=extra)
    return resp
```

Build, load, switch the frontend to 1.1 (container name in `shop.yaml` is `shop`):

```powershell
docker build -t shop-observability:1.1 heyjobs-labs\day17\shop
kind load docker-image shop-observability:1.1 --name ai-ops-training
kubectl -n apps set image deploy/shop-frontend shop=shop-observability:1.1
kubectl -n apps rollout status deploy/shop-frontend
1..5 | ForEach-Object { curl.exe -s -o NUL "http://shop.localhost:8080/checkout?customer=ada" }
kubectl -n apps logs deploy/shop-frontend --tail=2          # stdout JSON now has "customer": "ada"
```

Find out where it landed in ClickHouse, then query it:

```powershell
ch 'DESCRIBE TABLE otel.otel_logs'
ch "SELECT * FROM otel.otel_logs WHERE ServiceName = 'shop-frontend' ORDER BY Timestamp DESC LIMIT 1" -Format Vertical
ch "SELECT Timestamp, Body, LogAttributes['customer'] AS customer, TraceId FROM otel.otel_logs WHERE LogAttributes['customer'] = 'ada' ORDER BY Timestamp DESC LIMIT 5"
```

### Expected (not run)

With this SDK (Python `LoggingHandler`), the OTLP record's **Body** is the message (`request`) and
every `extra=` field becomes an **attribute**, so `customer` is in **`LogAttributes['customer']`**
(next to `path`, `status`, `duration_ms` and the SDK's `code.*` attributes). It is **not** in `Body`:
the JSON line you see in `kubectl logs` is only the stdout formatter and is never sent to the
collector. A log shipper that read stdout instead (Fluent Bit, the collector's `filelog` receiver)
would put the whole JSON line in `Body`, and you'd need `JSONExtractString(Body, 'customer')`. That's
the point of the hint.

### Things to notice

- `kubectl set image` changes the running Deployment only; `shop.yaml` still says 1.0. In a real repo
  you'd change the manifest and commit (Day 11 GitOps).
- A customer id is **personal data** in many companies: think about whether it belongs in logs, and
  for how long (Exercise 5).

---

## Exercise 5: Retention

> Run `SHOW CREATE TABLE otel.otel_logs`, find the TTL, explain what it deletes and when, and what
> happens to disk at 365 days.

### Solution

```powershell
ch 'SHOW CREATE TABLE otel.otel_logs' -Format TSVRaw
Get-Content day-18-monitoring-your-kubernetes-cluster\monitoring\queries\09-storage-and-ttl.sql | ch   # disk per table
```

(`TSVRaw` prints the statement with real line breaks instead of `\n`.) Look for a line like
`TTL toDateTime(Timestamp) + toIntervalHour(72)` (the exact form depends on the exporter version; it
comes from `ttl: 72h` in `otel-gateway-values.yaml`). Paste yours: `...`.

### Model answer

- **What:** every row whose `Timestamp` is more than 72 hours old.
- **When:** not at that exact second. ClickHouse applies TTL during background **merges** of data
  parts (and the tables are partitioned by day, so it can often drop a whole old part cheaply). Rows
  may linger a little past 72 h; `OPTIMIZE TABLE otel.otel_logs FINAL` forces it.
- **Why it exists:** telemetry grows with traffic, every day, forever. TTL makes disk use roughly
  *constant*: "3 days of data", not "everything since install".
- **At 365 days:** disk grows ~**120 times** larger (365 / 3) at the same traffic before it
  stabilises. On this lab's **5 Gi PVC** that fills the disk: inserts fail, the gateway's queue fills
  and **drops** telemetry, and ClickHouse may stop accepting writes for all tables. Bigger parts also
  make queries without a tight time filter slower. In a company: keep raw logs/traces short (days to
  weeks), keep **aggregates** (metrics, per-minute rollups) long, move old parts to cheap storage
  (ClickHouse TTL `TO VOLUME`/`TO DISK`), and check legal rules (GDPR: personal data like `customer`
  must not be kept longer than needed).
- Changing it: either `ttl:` in the gateway values (applies when the exporter **creates** the table,
  not to an existing one), or `ALTER TABLE otel.otel_logs MODIFY TTL ...` on the live table.

---

## Exercise 6: Break it differently

> Break the pipeline another way (wrong password in the Secret, or delete the Service). Record the
> exact collector log line that identified the cause.

### a) Wrong password

```powershell
$GOOD = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n observability get secret clickhouse-credentials -o jsonpath='{.data.password}')))
kubectl -n observability create secret generic clickhouse-credentials --from-literal=password=wrong `
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n observability rollout restart deploy/otel-gateway     # env vars are read only at start
kubectl -n observability logs deploy/otel-gateway --tail=30 | Select-String -Pattern 'clickhouse|516|Authentication'
```

Expected (not run): the clickhouse exporter fails to authenticate, with ClickHouse's error 516, e.g.
`code: 516, message: otel: Authentication failed: password is incorrect, or there is no user with such name`.
Because the exporter creates its schema at start-up, the new gateway pod may **fail to start**
(`CrashLoopBackOff`) while the **old** pod keeps running (a rolling update waits for the new pod to
be ready), so data keeps flowing through the old one. That's a nice lesson: a bad config rolled out
safely. ClickHouse's own side: `kubectl -n observability logs clickhouse-0 --tail=50` (or
`kubectl -n observability exec clickhouse-0 -- tail -n 50 /var/log/clickhouse-server/clickhouse-server.err.log`
if the image logs to files) shows the failed login for user `otel`.

Restore:

```powershell
kubectl -n observability create secret generic clickhouse-credentials --from-literal=password=$GOOD `
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n observability rollout restart deploy/otel-gateway
Remove-Variable GOOD
```

ClickHouse itself was never affected: it keeps the password it was **created** with (first start).

### b) Delete the Service

```powershell
kubectl -n observability delete svc clickhouse
1..10 | ForEach-Object { curl.exe -s -o NUL http://shop.localhost:8080/checkout }
kubectl -n observability logs deploy/otel-gateway --tail=30 | Select-String 'Exporting failed|no such host'
#  expected (not run): ... "Exporting failed. Will retry the request after interval." ...
#                      ... dial tcp: lookup clickhouse.observability on 10.96.0.10:53: no such host
kubectl apply -f day-17-observability\observability\clickhouse.yaml           # recreates the Service (the rest is unchanged)
```

### Things to notice

| Break | Key words in the log | Meaning |
|---|---|---|
| ClickHouse pod down | `connection refused` | the name resolves, nothing listens |
| Service deleted | `no such host` | DNS can't find the name |
| wrong password | `516` / `Authentication failed` | reached ClickHouse, rejected |
| gateway down (seen from the app) | the app's exporter logs `Connection refused` to `:4318` | the front door is gone |

Each log line points to one hop. And the retry/queue settings decide **how long** you can be broken
without losing data (here up to 300 s and 1000 batches).
