# Day 19 homework: answers, in detail

Assignments: `day-19-observability-dashboards/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). Commands are Windows PowerShell 5.1; `ch` from Day 17; `$GF`/`$GF_H`
from TUTORIAL Step 2.

**Status (2026-12-11):** Grafana was not installed (shared cluster), so screenshots and live outputs
are yours to capture. **Verified:** the Exercise 2–4 dashboard code
([`ex3_service_detail.py`](ex3_service_detail.py)) inserted into a copy of `build_dashboards.py`
generates a valid `service-detail.json` (7 panels: 2 rows + 5, one variable `service`) next to the
four originals. The SQL inside it is **not** run against ClickHouse.

| # | Exercise | Deliverable | Status |
|---|---|---|---|
| 1 | 15 minutes of data | 4 screenshots + 1 panel JSON | steps below |
| 2 | Three queries, three panels | 3 SQL + 3 panels | queries below + in `ex3_service_detail.py` |
| 3 | A dashboard with a variable | generator + kustomization change | code verified, apply steps below |
| 4 | App next to infra | 2 panels + paragraph | panels in the same file; paragraph below |
| 5 | Incident drill | 2 post-incident notes | template + model notes below |
| 6 | Prove it's code | notes | steps below |
| 7 | Break it | diagnosis | steps + expected lines below |
| 8 | (optional) Another UI | notes | pointers below |

---

## Exercise 1: Fifteen minutes of data

```powershell
.\heyjobs-labs\day19\k6-loop.ps1 -Rate 5 -Minutes 15      # one 15-minute round; Ctrl+C after it
```

Then in Grafana, time range **Last 15 minutes**, screenshot each of the four dashboards (Windows:
`Win+Shift+S`) into `heyjobs-labs\day19\screenshots\`. Panel JSON: on a panel, **menu (⋮) → Inspect →
Panel JSON**, copy, save as `heyjobs-labs\day19\panel-request-rate.json`.

What to point out in it: `datasource.uid = clickhouse` (the provisioned datasource), `targets[0].rawSql`
with the macros still in it (Grafana substitutes them per request), `format`/`queryType`, `gridPos`.
Compare it with the same panel in `grafana/service-overview-red.json`: they should match, which shows
the generator and the UI describe the same thing.

---

## Exercise 2: Three manual queries, three panels

Run by hand first (note: no Grafana macros here, real time filters):

```powershell
# 1. requests by HTTP route, per minute
ch "SELECT toStartOfMinute(Timestamp) AS minute, SpanName AS route, count() AS requests FROM otel.otel_traces WHERE ServiceName = 'shop-frontend' AND SpanKind IN ('Server', 'SPAN_KIND_SERVER') AND Timestamp > now() - INTERVAL 30 MINUTE GROUP BY minute, route ORDER BY minute, route"

# 2. error log volume by pod: first see which resource keys identify the pod in YOUR log rows
ch "SELECT DISTINCT arrayJoin(mapKeys(ResourceAttributes)) AS k FROM otel.otel_logs WHERE ServiceName = 'shop-frontend'"
ch "SELECT ResourceAttributes['service.instance.id'] AS pod, count() AS error_lines FROM otel.otel_logs WHERE SeverityText = 'ERROR' AND Timestamp > now() - INTERVAL 30 MINUTE GROUP BY pod ORDER BY error_lines DESC"

# 3. memory growth per pod: first vs last working set in the window
ch "SELECT ResourceAttributes['k8s.pod.name'] AS pod, round(argMin(Value, TimeUnix) / 1048576, 1) AS first_mib, round(argMax(Value, TimeUnix) / 1048576, 1) AS last_mib, round((argMax(Value, TimeUnix) - argMin(Value, TimeUnix)) / 1048576, 1) AS growth_mib FROM otel.otel_metrics_gauge WHERE MetricName = 'k8s.pod.memory.working_set' AND TimeUnix > now() - INTERVAL 1 HOUR AND ResourceAttributes['k8s.namespace.name'] = 'apps' GROUP BY pod ORDER BY growth_mib DESC"
```

Caveat for query 2: the shop's OTLP logs carry `service.name` and whatever the SDK adds; there is **no
`k8s.pod.name`** on them (the app doesn't set it and the gateway has no `k8s_attributes`). If the
`mapKeys` output shows no per-pod key, the honest panel is "error log volume by **service**", or add
`k8s.pod.name` yourself: `OTEL_RESOURCE_ATTRIBUTES` can't read the pod name, but the Downward API can
(`env: - name: POD_NAME valueFrom: fieldRef: fieldPath: metadata.name`, then
`OTEL_RESOURCE_ATTRIBUTES=k8s.pod.name=$(POD_NAME),...`). That's a good finding to write down.

The panel versions (with macros) are panels 1–3 of [`ex3_service_detail.py`](ex3_service_detail.py).

---

## Exercise 3: A dashboard with a variable

Work on a copy so the course folder stays clean:

```powershell
Copy-Item -Recurse day-19-observability-dashboards\dashboards heyjobs-labs\day19\dashboards
notepad heyjobs-labs\day19\dashboards\tools\build_dashboards.py
#   1. paste the build_service_detail() function from heyjobs-labs\day19\ex3_service_detail.py above the final loop
#   2. add  ("service-detail.json", build_service_detail),  to the loop's list
python heyjobs-labs\day19\dashboards\tools\build_dashboards.py
#  wrote service-overview-red.json ... wrote service-detail.json          ← verified on a copy, 2026-12-11
```

Add it to the copy's `kustomization.yaml` (under `configMapGenerator:`):

```yaml
  - name: dashboard-service-detail
    files: [grafana/service-detail.json]
    options: {annotations: {grafana_folder: "Applications"}}
```

```powershell
kubectl kustomize heyjobs-labs\day19\dashboards | Select-String 'name: dashboard-'     # preview: 5 ConfigMaps
kubectl apply -k heyjobs-labs\day19\dashboards
(Invoke-RestMethod "$GF/api/search?query=Service%20detail" -Headers $GF_H) | Format-Table title, uid, folderTitle
```

Pattern copied from the generator: `qvar("service", ..., multi=False, include_all=False)` builds a
**single-select** query variable from `SELECT DISTINCT ServiceName ...`; panels use
`ServiceName = '${service}'` (single value) instead of `$__conditionalAll(... IN ($service), ...)`
(multi-value). The metric panels match pods by prefix: `k8s.pod.name LIKE '${service}-%'` works
because Deployment pods are named `<deployment>-<hash>-<hash>`.

---

## Exercise 4: App next to infra

Panels 4 and 5 of the same dashboard: **error rate by endpoint** (left) and **pod CPU** of the same
service (right), same height and row, shared crosshair (`graphTooltip: 1` in the generator) so a
moment lines up across both.

**What each mismatch tells you:**
(a) **Errors up, CPU flat**: the pods aren't working harder, so the failures aren't load; look at the
code path or a **dependency** (the backend, a database): the trace shows which child span fails.
(b) **Latency up, CPU at its limit**: the container is **throttled**; requests wait for CPU time, so
raise/remove the CPU limit or scale out before touching the code. (c) **Errors up, restarts up**: pods
are **crashing or being OOMKilled**, and the errors are requests that hit a dying or starting pod;
check `kubectl describe pod` (Last State, exit 137) and memory vs limit. The general rule: if app and
platform move together, start with the platform; if only the app moves, start with the app.

---

## Exercise 5: The incident drill

Run each variant from TUTORIAL Step 8 for ~5 minutes while the loop runs; someone else flips the
switch if possible, so you don't know which one it is.

### Post-incident note template (`drill-1.md`, `drill-2.md`)

```markdown
# Drill N: <title>
- Start (fault on): HH:MM   Detected: HH:MM   Mitigated: HH:MM   (time to detect / to mitigate)
- What users saw: ...
- How it was detected (which panel, which value): ...
- Evidence (query/trace id/log line): ...
- Cause: ...
- Mitigation: ...
- What would have made it faster (alert? panel? runbook?): ...
```

### Model notes (expected, not run)

| | Drill 1: `INJECT_ERROR_RATE=0.3` on shop-backend | Drill 2: `INJECT_LATENCY_MS=400` on shop-backend |
|---|---|---|
| Users saw | ~30% of checkouts fail with HTTP 502 | checkouts take ~0.4 s longer |
| Detected by | RED **Error rate** for `shop-frontend` and `shop-backend` jumps to ~20–30%; **Top error messages** | **Latency p95/p99** for `/checkout`; **Slowest requests** |
| Evidence | top messages: `injected failure in price` (shop-backend), `backend call failed: ...` (shop-frontend); a failed trace's backend span has the error status | the slowest trace: frontend SERVER ≈ CLIENT ≈ backend SERVER ≈ 400+ ms, the backend span holds the time; pod CPU flat (sleeping) |
| Cause | the backend fails (fault injection) and the frontend turns it into 502 | the backend is slow; the frontend just waits |
| Mitigation | `kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0` (in real life: roll back) | `... INJECT_LATENCY_MS=0` |
| Better next time | an error-rate alert (Day 20 has it: > 5% for 5 min) | a p95 alert on `/checkout` (Day 20: > 300 ms) |

Notice the **symptom vs cause** split: users feel it on the frontend; the cause is in the backend.
Alert on the symptom, debug toward the cause.

---

## Exercise 6: Prove it is code

```powershell
# 1. the pod has no disk
kubectl -n grafana delete pod -l app.kubernetes.io/name=grafana
kubectl -n grafana rollout status deploy/grafana
(Invoke-RestMethod "$GF/api/search?type=dash-db" -Headers $GF_H) | Format-Table title, folderTitle

# 2. a change through the generator only (on your copy from Exercise 3)
#    in heyjobs-labs\day19\dashboards\tools\build_dashboards.py change, e.g.
#    panel(1, "Request rate (req/s)", ...  →  panel(1, "Request rate (req/s), from git", ...
python heyjobs-labs\day19\dashboards\tools\build_dashboards.py
kubectl apply -k heyjobs-labs\day19\dashboards
kubectl -n grafana logs deploy/grafana -c grafana-sc-dashboard --tail=5      # the sidecar rewrote the file
(Invoke-RestMethod "$GF/api/dashboards/uid/service-overview-red" -Headers $GF_H).dashboard.panels |
  Where-Object id -eq 1 | Select-Object title
#  title: Request rate (req/s), from git          ← expected within ~1 minute, no click in the UI
```

Note for the write-up: with `allowUiUpdates: false`, trying to save a UI change says the dashboard
is provisioned and can't be saved: that's the guard rail. The only lasting way to change it is git.

---

## Exercise 7: Break it

```powershell
$GOOD = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n grafana get secret grafana-clickhouse -o jsonpath='{.data.CLICKHOUSE_PASSWORD}')))
kubectl -n grafana create secret generic grafana-clickhouse --from-literal=CLICKHOUSE_PASSWORD=wrong `
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n grafana rollout restart deploy/grafana
kubectl -n grafana rollout status deploy/grafana
Invoke-RestMethod "$GF/api/datasources/uid/clickhouse/health" -Headers $GF_H     # may throw: read the message
kubectl -n grafana logs deploy/grafana -c grafana --tail=50 | Select-String -Pattern 'clickhouse|516|auth'
kubectl -n observability logs clickhouse-0 --tail=100 | Select-String -Pattern 'Authentication failed|516'
```

Expected (not run):

- Grafana: every panel shows an error; the datasource health check and the Grafana log contain
  ClickHouse's `code: 516` / `Authentication failed: password is incorrect, or there is no user with
  such name` for user `otel`.
- ClickHouse: a matching failed login for `otel` from the Grafana pod's IP. If `kubectl logs
  clickhouse-0` shows little, the server log is a file:
  `kubectl -n observability exec clickhouse-0 -- tail -n 50 /var/log/clickhouse-server/clickhouse-server.err.log`.
- Diagnosis: the Secret changed, the pod restarted, the env var `CLICKHOUSE_PASSWORD` now holds the
  wrong value; ClickHouse is fine (the collector still writes, `ch` still works).

Restore:

```powershell
kubectl -n grafana create secret generic grafana-clickhouse --from-literal=CLICKHOUSE_PASSWORD=$GOOD `
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n grafana rollout restart deploy/grafana
Remove-Variable GOOD
```

Lesson: a broken **datasource** looks like "all dashboards broken" but the data is safe. Check the
datasource health first, then the store, before suspecting the pipeline.

---

## Exercise 8 (optional): Compare with another UI

Pointers, not run: **HyperDX / ClickStack** and **SigNoz** are built on ClickHouse and the
OpenTelemetry exporter schema, so they come closest, but each expects its own database/table names
and versions (check their docs; often you point their collector at your apps instead of reusing
these tables). **Metabase / Superset** connect to any ClickHouse with a driver and let you build
charts from the same SQL, without trace views. Memory: any of them is 0.5–2 GB more; scale Grafana to
0 first. What to write: what each shows out of the box (service map, trace waterfall, log search),
what needed configuration, and which you'd hand to developers vs to platform engineers.
