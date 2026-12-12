# LEARNING: Dashboards as code, Grafana + ClickHouse (Day 19)

A reference for Day 19: **Grafana** provisioned entirely from files (plugin, datasource, dashboards),
dashboards **generated** from Python and loaded through labelled **ConfigMaps**, **k6** traffic to
keep them alive, and reading **RED** next to the platform. Companion to `day17`/`day18`
`LEARNING.md`. Written for future me.

---

## 0. The pieces

| Piece | Version / where | Notes |
|---|---|---|
| Grafana | chart `grafana-community/grafana` 14.3.1 → `grafana/grafana:13.3.0-distroless` | ns `grafana`, http://grafana.localhost:8080, no persistence |
| dashboard sidecar | `quay.io/kiwigrid/k8s-sidecar:2.14.3` | watches ConfigMaps labelled `grafana_dashboard=1`, folder from annotation `grafana_folder` |
| plugin | `grafana-clickhouse-datasource` (downloaded at start) | datasource uid `clickhouse`, native port 9000, user `otel` |
| generator | `tools/build_dashboards.py` | writes the 4 JSON files; run with `python`, not `python3` |
| load | `heyjobs-labs/day19/k6-loop.ps1` (fixed path) or `loadgen/k6-loop` Deployment | |

---

## 1. Mental model

```
 git: build_dashboards.py → *.json → kustomize → ConfigMaps ─▶ sidecar ─▶ Grafana (no disk)
 git: grafana-values.yaml → helm → plugin + datasource + sidecar config
 not git: Secrets grafana-admin, grafana-clickhouse (made by hand)
```

- **Delete the pod and nothing is lost** = proof it's code. UI edits are the thing you lose.
- RED = rate, errors, duration (p50/p95/p99). Put saturation (CPU/memory vs limit) beside it.
- errors↑ CPU flat → code/dependency; latency↑ CPU at limit → throttling; errors↑ restarts↑ → crash/OOM.

---

## 2. Key commands (PowerShell)

```powershell
python day-19-observability-dashboards\dashboards\tools\build_dashboards.py
kubectl apply -k day-19-observability-dashboards\dashboards
kubectl -n grafana logs deploy/grafana -c grafana-sc-dashboard --tail=10
$GF = 'http://127.0.0.1:8080'; $GF_H = @{ Host = 'grafana.localhost'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:$GF_PW")) }
(Invoke-RestMethod "$GF/api/search?type=dash-db" -Headers $GF_H) | Format-Table title, folderTitle, uid
Invoke-RestMethod "$GF/api/datasources/uid/clickhouse/health" -Headers $GF_H
.\heyjobs-labs\day19\k6-loop.ps1 -Rate 5 -Minutes 10
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3     # drill; 0 to stop
kubectl -n grafana delete pod -l app.kubernetes.io/name=grafana       # prove it's code
```

Grafana macros: `$__timeFilter(col)`, `$__timeInterval(col)`, `$__interval_s`, `$__conditionalAll(cond, $var)`,
`${var}` inside strings.

---

## 3. Gotchas

- The course's `loop.ps1` points to `..\..\monitoring\k6` (doesn't exist): use my `k6-loop.ps1`.
- `build_dashboards.py` on Windows writes **CRLF**; same JSON otherwise. Git normalises (`eol=lf`).
- `python3` on Windows may open the Store; use `python`.
- `Invoke-RestMethod` to `grafana.localhost` fails (no `*.localhost` for cmdlets): IP + `Host` header.
- Wrap `(Invoke-RestMethod ...)` before piping a JSON list.
- Env vars (`CLICKHOUSE_PASSWORD`) are read at **start**: after changing the Secret, restart Grafana.
- Grafana's first start needs internet (plugin). Pin `name@version@url` in real life.
- `kubectl patch -p '{"..."}'` breaks in PS 5.1; prefer scale/delete/apply.
- A Kubernetes/Infra panel empty ≠ broken dashboard: check Day 18's collectors and metric names.

---

## 4. Results (fill in)

| Thing | Mine |
|---|---|
| Grafana version (`/api/health`) | ... |
| Datasource health message | ... |
| Request rate / error % / p95 after 15 min of loop | ... / ... / ... |
| Drill 1 (errors): time to spot, which panel showed it first | ... |
| Drill 2 (latency): time to spot, which panel | ... |
| Pod deleted → dashboards back after | ... s |

## 5. What broke, and how I found it

- ...
