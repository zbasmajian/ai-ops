# Day 19 tutorial: dashboards as code with Grafana and ClickHouse

A step-by-step walkthrough you can do from zero. Every file is explained, and every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md). The load loop is
[`k6-loop.ps1`](k6-loop.ps1).

## Purpose

Days 17 and 18 put logs, traces and cluster metrics into ClickHouse, but SQL in a terminal is not
how a team watches a system. Today you install **Grafana** and give it four dashboards: the app's
**RED** signals (rate, errors, duration), logs and traces with click-through from a slow request to
its trace, the Kubernetes infrastructure, and a "home" page that puts app and platform side by side.
The twist is that **everything is code**: the datasource, the plugin and the dashboards come from
files in git, and the Grafana pod has no disk, so deleting it loses nothing. That's how teams keep
dashboards reviewable, reproducible across environments, and safe from "someone edited prod by
hand". Afterwards you can generate dashboard JSON from Python, load it through ConfigMaps, feed it
with steady synthetic traffic, and use it in an incident drill.

What you'll be able to do:

- install Grafana with Helm with the ClickHouse plugin, datasource and dashboards provisioned from files
- read a dashboard's JSON and the generator that writes it; add a panel or a dashboard with a template variable
- keep dashboards fed with k6, from your laptop or from inside the cluster
- read RED panels and say whether a problem is the app or the platform
- prove dashboards survive a pod deletion, and diagnose a broken datasource from the logs

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8 GB, 4 CPUs), kind cluster
`kind-ai-ops-training`. **Honest status:** the cluster was shared with other work today, so Grafana
was **not installed** and no dashboard was seen live. What I ran: `helm template` of
`grafana-community/grafana` **14.3.1** with `grafana-values.yaml` (renders locally, installs
nothing): it runs `grafana/grafana:13.3.0-distroless` plus the dashboard sidecar
`quay.io/kiwigrid/k8s-sidecar:2.14.3`, Deployment/Service/Ingress named `grafana`. I ran
`build_dashboards.py` on a copy: on Windows it writes the **same JSON** as the committed files, but
with **CRLF line endings** (see Step 3). I found and fixed a path bug in the course's `loop.ps1`
(Step 5). Everything else is marked **expected (not run)**.

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 2.5 hours, plus the 15-minute traffic run. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Two Secrets](#step-1-secrets)
  - [Step 2. Grafana with Helm](#step-2-grafana)
  - [Step 3. The generator and the dashboards](#step-3-generator)
  - [Step 4. Load the dashboards](#step-4-load)
  - [Step 5. Traffic: from the laptop or from the cluster](#step-5-traffic)
  - [Step 6. Read the dashboards](#step-6-read)
  - [Step 7. The queries behind them](#step-7-queries)
  - [Step 8. An incident drill](#step-8-drill)
  - [Step 9. Prove it's code](#step-9-code)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 17 running (ClickHouse, `otel-gateway`, the shop) and Day 18's two collectors (for the
  Kubernetes dashboard; without them that one dashboard is empty, the others still work).
- `ch` loaded: `. .\heyjobs-labs\day17\ch.ps1`.
- `helm`, `kubectl`, `python` (3.12 here; on Windows the command is `python`, **not** `python3`,
  which may open the Microsoft Store).
- **Internet** on Grafana's first start: it downloads the ClickHouse plugin from grafana.com.

## A1. Memory

| New today | Requests → limit |
|---|---|
| Grafana (+ sidecar) | 192 Mi → 512 Mi (+ the sidecar's own small amount) |
| k6 loop in the cluster (Step 5b) | 64 Mi → 256 Mi, plus a CronJob burst every 15 min |
| or k6 in Docker on the laptop (Step 5a) | ~100–300 Mi while it runs |

ClickHouse works harder with Grafana open (every panel is a query, refreshed every 30 s). If memory is
tight, before anything else:

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0
kubectl -n apps delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml --ignore-not-found
docker stats --no-stream
```

Run **one** traffic source at a time (laptop loop *or* in-cluster loop), and close dashboard tabs you
aren't looking at.

## A2. PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `$NAME = value` | not `NAME=$(...)` |
| 2 | Talk to Grafana's API with `Invoke-RestMethod http://127.0.0.1:8080/...` plus `-Headers @{ Host = 'grafana.localhost' }` | Windows doesn't resolve `*.localhost` for PowerShell cmdlets (browsers and `curl.exe` do) |
| 3 | Passwords: `Read-Host -AsSecureString` | nothing in history |
| 4 | Decode secrets: `[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(...))` | no `base64 -d` |
| 5 | Run `.sh` scripts? No: `bash` in PowerShell starts **WSL's** bash | use the `.ps1` versions |
| 6 | `python`, not `python3` | Windows' Python launcher name |

---

# Part B: The ideas

## B1. Dashboards as code

```
 build_dashboards.py  ──python──▶  grafana/*.json  ──kustomize──▶  ConfigMaps (label grafana_dashboard=1)
   (SQL in Python)                (what Grafana loads)               │
                                                                     ▼
 grafana-values.yaml ──helm──▶ Grafana pod: [sidecar watches ConfigMaps → writes files] → Grafana loads them
   (plugin, datasource, sidecar)            no disk: delete the pod, it all comes back from git
```

| Where it lives | What |
|---|---|
| `grafana-values.yaml` | the plugin, the ClickHouse **datasource** (uid `clickhouse`), the sidecar settings, the Ingress |
| `tools/build_dashboards.py` | the **source** of the four dashboards (SQL kept readable) |
| `grafana/*.json` | the generated dashboards (also committed: it's what Grafana loads) |
| `kustomization.yaml` | turns each JSON into a labelled ConfigMap with a folder annotation |
| Secrets `grafana-admin`, `grafana-clickhouse` | created by hand, never in git |

## B2. RED and the golden signals

| Signal | Question | Panel here |
|---|---|---|
| **R**ate | how many requests per second? | `count() / $__interval_s` of SERVER spans |
| **E**rrors | what share fails? | `100 * countIf(StatusCode error) / count()` |
| **D**uration | how slow, for most and for the worst? | p50 / p95 / p99 of `Duration` |
| (+ **Saturation**) | how full are the resources? | pod CPU vs limit, memory vs limit (Kubernetes / Infra) |

Put app signals **next to** platform signals: "latency up + CPU at limit" is a different incident
from "latency up + CPU flat" (Exercise 4).

## B3. Grafana macros used in the SQL

The ClickHouse plugin replaces these before sending the query:

| Macro | Becomes |
|---|---|
| `$__timeFilter(Timestamp)` | `Timestamp >= <from> AND Timestamp <= <to>` (the dashboard's time range) |
| `$__timeInterval(Timestamp)` | the time rounded down to the panel's interval (one point per bucket) |
| `$__interval_s` | that interval in seconds (so `count() / $__interval_s` = per second) |
| `$service`, `${trace_id}` | the value of a dashboard variable |
| `$__conditionalAll(cond, $service)` | `cond` if specific values are picked, `1=1` if "All" |

---

# Part C: The walkthrough

## Step 1. Two Secrets

```powershell
kubectl create namespace grafana --dry-run=client -o yaml | kubectl apply -f -

# 1. the admin login, typed by you, never shown or stored in history
$GF_PW = [Net.NetworkCredential]::new('', (Read-Host "new Grafana admin password" -AsSecureString)).Password
kubectl -n grafana create secret generic grafana-admin --from-literal=admin-user=admin --from-literal=admin-password=$GF_PW

# 2. the ClickHouse password, copied from Day 17's Secret
$CH_PW = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n observability get secret clickhouse-credentials -o jsonpath='{.data.password}')))
kubectl -n grafana create secret generic grafana-clickhouse --from-literal=CLICKHOUSE_PASSWORD=$CH_PW
Remove-Variable CH_PW
```

| Piece | Meaning |
|---|---|
| `Read-Host -AsSecureString` + `[Net.NetworkCredential]::new('', ...).Password` | type a password hidden, get it back as plain text in `$GF_PW` (keep it for the API calls below) |
| `--from-literal=admin-user=admin --from-literal=admin-password=...` | two keys; the values file names them (`userKey`, `passwordKey`) |
| `kubectl get secret ... -o jsonpath='{.data.password}'` | the base64 value; `FromBase64String` + `UTF8.GetString` decodes it (Bash: `\| base64 -d`) |
| key `CLICKHOUSE_PASSWORD` | `envFromSecret` turns every key into an **env var** of the same name |

Avoid `"` in the Grafana password (awkward to pass to programs in Windows PowerShell).

## Step 2. Grafana with Helm

File: `day-19-observability-dashboards/dashboards/grafana-values.yaml`

```yaml
fullnameOverride: grafana          # objects named "grafana"
replicas: 1
admin:
  existingSecret: grafana-admin    # the login comes from Step 1's Secret
  userKey: admin-user
  passwordKey: admin-password
envFromSecret: grafana-clickhouse  # → env var CLICKHOUSE_PASSWORD inside Grafana
plugins:
  - grafana-clickhouse-datasource  # downloaded from grafana.com at start (needs internet). Pin it in
                                   #   real life: name@version@url (the chart documents the form)
datasources:
  datasources.yaml:                # becomes /etc/grafana/provisioning/datasources/datasources.yaml
    apiVersion: 1
    datasources:
      - name: ClickHouse
        uid: clickhouse            # the dashboards point at this uid
        type: grafana-clickhouse-datasource
        isDefault: true
        editable: false            # can't be changed in the UI: git is the source of truth
        jsonData:
          host: clickhouse.observability   # the Day 17 Service
          port: 9000
          protocol: native
          secure: false
          username: otel
          defaultDatabase: otel
        secureJsonData:
          password: $CLICKHOUSE_PASSWORD   # Grafana expands env vars in provisioning files
sidecar:
  dashboards:
    enabled: true                  # a second container that watches ConfigMaps...
    label: grafana_dashboard       # ...with this label...
    labelValue: "1"
    folderAnnotation: grafana_folder   # ...and puts each in the folder named by this annotation
    searchNamespace: grafana
    provider:
      foldersFromFilesStructure: true
      allowUiUpdates: false        # UI edits can't be saved over provisioned dashboards
      disableDelete: false
persistence:
  enabled: false                   # NO disk, on purpose: everything must come back from git
resources:
  requests: {cpu: 50m, memory: 192Mi}
  limits: {memory: 512Mi}
ingress:
  enabled: true
  ingressClassName: traefik
  hosts: [grafana.localhost]       # http://grafana.localhost:8080
  path: /
grafana.ini:
  analytics: {reporting_enabled: false, check_for_updates: false}   # no phoning home
  users: {default_theme: light}
```

```powershell
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo update
helm upgrade --install grafana grafana-community/grafana --version 14.3.1 -n grafana `
  -f day-19-observability-dashboards\dashboards\grafana-values.yaml
kubectl -n grafana rollout status deploy/grafana --timeout=300s
```

The course uses the **`grafana-community`** repository: the older `grafana/grafana` chart says it's
moving there. Expected (not run): `STATUS: deployed`, then `deployment "grafana" successfully rolled
out` after the plugin download (a minute or two).

Check it, from the browser (<http://grafana.localhost:8080>, user `admin`) and from PowerShell:

```powershell
$GF   = 'http://127.0.0.1:8080'
$GF_H = @{
  Host          = 'grafana.localhost'
  Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:$GF_PW"))
}
Invoke-RestMethod "$GF/api/health" -Headers @{ Host = 'grafana.localhost' }
#  database : ok    version : 13.3.0 ...                 ← expected
Invoke-RestMethod "$GF/api/datasources/uid/clickhouse/health" -Headers $GF_H
#  status : OK    message : Data source is working      ← expected (exact text depends on the plugin)
```

| Piece | Meaning |
|---|---|
| `http://127.0.0.1:8080` + `Host = 'grafana.localhost'` | reach Traefik by IP and tell it which app (rule 2) |
| `Authorization = 'Basic ' + base64("admin:password")` | basic auth, what `curl -u admin:...` builds |
| `/api/health` | no login needed: is Grafana up, is its DB ok |
| `/api/datasources/uid/clickhouse/health` | Grafana tests the datasource for you (= "Save & test" in the UI) |

## Step 3. The generator and the dashboards

File: `day-19-observability-dashboards/dashboards/tools/build_dashboards.py` (521 lines; the patterns
that matter):

```python
DS = {"type": "grafana-clickhouse-datasource", "uid": "clickhouse"}   # every panel points at the datasource uid
ERR_STATUS = "('Error', 'STATUS_CODE_ERROR')"       # both spellings (exporter versions differ)
SERVER_KIND = "('Server', 'SPAN_KIND_SERVER')"
SVC = "$__conditionalAll(ServiceName IN ($service), $service)"   # filter by the "service" variable, or all

def target(sql, kind="timeseries"):                  # one query of a panel
    fmt = {"timeseries": 0, "table": 1, "logs": 2}[kind]
    return {"datasource": DS, "editorType": "sql", "format": fmt, "queryType": kind,
            "rawSql": " ".join(sql.split()), "refId": "A"}   # SQL squeezed onto one line

def panel(pid, title, ptype, x, y, w, h, sql, kind="timeseries", unit=None, ...):
    # gridPos: x, y, width, height on Grafana's 24-column grid
    ...

def qvar(name, label, sql, multi=True, include_all=True):   # a dashboard variable filled by a query
    ...

SERVICE_VAR = qvar("service", "Service",
    "SELECT DISTINCT ServiceName FROM otel.otel_traces WHERE $__timeFilter(Timestamp) ORDER BY 1")

RATE = f"""SELECT $__timeInterval(Timestamp) AS time, ServiceName, count() / $__interval_s AS rps
 FROM otel.otel_traces WHERE $__timeFilter(Timestamp) AND SpanKind IN {SERVER_KIND} AND {SVC}
 GROUP BY time, ServiceName ORDER BY time"""

def trace_link():   # a column override: clicking a TraceId opens the Logs & Traces dashboard for it
    ... "url": "/d/logs-and-traces?var-trace_id=${__value.raw}&${__url_time_range}" ...

for fname, build in [("service-overview-red.json", build_red), ("logs-and-traces.json", build_logs_traces),
                     ("kubernetes-infra.json", build_infra), ("golden-signals-home.json", build_home)]:
    (OUT / fname).write_text(json.dumps(build(), indent=2) + "\n")
```

The four dashboards:

| uid / file | Folder | Variables | What's on it |
|---|---|---|---|
| `service-overview-red` | Applications | `service` | request rate, error %, p50/p95/p99; stat tiles; slowest endpoints; recent error logs; slowest requests (click a TraceId) |
| `logs-and-traces` | Applications | `service`, `severity`, `trace_id` (text box) | log volume by severity, top error messages, a logs panel, duration histogram, service dependencies, slowest traces, the spans of one trace |
| `kubernetes-infra` | Platform | `cluster`, `namespace`, `pod` | node CPU/memory/pressure, CPU and memory by namespace and pod, memory vs limit, restarts, pods not Running, replicas, HPA |
| `golden-signals-home` | Home | `service`, `cluster` | app RED on top, pod CPU/memory and restarts of `apps` below |

Run the generator (it writes into the course folder's `grafana/`; to keep the course folder clean,
work on a copy as in Exercise 3):

```powershell
python day-19-observability-dashboards\dashboards\tools\build_dashboards.py
#  wrote service-overview-red.json
#  wrote logs-and-traces.json
#  wrote kubernetes-infra.json
#  wrote golden-signals-home.json          ← verified on a copy, 2026-12-11
```

**What I found running it on Windows:** the JSON content is identical to the committed files, but
`write_text` uses Windows line endings (**CRLF**), so each file grows by one byte per line. Git
doesn't care here (the repo's `.gitattributes` says `eol=lf`, so git normalises them), and Grafana
parses either. If a tool ever complains, the fix in the script is
`write_text(..., newline="\n")` (Python 3.10+).

## Step 4. Load the dashboards

File: `day-19-observability-dashboards/dashboards/kustomization.yaml`

```yaml
namespace: grafana
generatorOptions:
  disableNameSuffixHash: true       # stable names (no -h8k2m suffix): easy to find and to replace
  labels:
    grafana_dashboard: "1"          # the label the sidecar watches
configMapGenerator:                 # one ConfigMap per JSON file
  - name: dashboard-service-overview-red
    files: [grafana/service-overview-red.json]
    options: {annotations: {grafana_folder: "Applications"}}   # → folder "Applications"
  # ... logs-and-traces (Applications), kubernetes-infra (Platform), golden-signals-home (Home)
```

```powershell
kubectl apply -k day-19-observability-dashboards\dashboards
#  configmap/dashboard-golden-signals-home created ... (4 lines)       ← expected
kubectl -n grafana get configmap -l grafana_dashboard=1
kubectl -n grafana logs deploy/grafana -c grafana-sc-dashboard --tail=10
#  ... Writing /tmp/dashboards/Applications/service-overview-red.json ...   ← expected (sidecar)
```

| Piece | Meaning |
|---|---|
| `kubectl apply -k DIR` | build with kustomize (built into kubectl) and apply. Preview without applying: `kubectl kustomize DIR` |
| `-l grafana_dashboard=1` | only ConfigMaps with that label |
| `-c grafana-sc-dashboard` | the sidecar container's log (the chart's container name; `kubectl -n grafana get pod -o jsonpath='{.items[0].spec.containers[*].name}'` lists them) |

Then in the UI: **Dashboards** → folders Applications, Home, Platform. Or by API:

```powershell
(Invoke-RestMethod "$GF/api/search?type=dash-db" -Headers $GF_H) | Format-Table title, folderTitle, uid
#  title                                   folderTitle   uid
#  Application Logs & Traces               Applications  logs-and-traces
#  Service Overview (RED)                  Applications  service-overview-red
#  Home: Golden signals (app + platform)   Home          golden-signals-home
#  Kubernetes / Infra                      Platform      kubernetes-infra          ← expected
```

The **parentheses** around `Invoke-RestMethod` matter: the API answers a JSON **list**, and Windows
PowerShell 5.1 passes a list down the pipe as one item unless you wrap the call.

## Step 5. Traffic

Empty dashboards teach nothing. Two ways to keep traffic flowing; use **one**.

### 5a. From the laptop

The course's `k6-in-cluster/loop.ps1` has a path bug: it does
`Set-Location (Join-Path $PSScriptRoot '..\..\monitoring\k6')`, which points at
`day-19-observability-dashboards\monitoring\k6` (doesn't exist; `loop.js` is in **Day 18**'s
folder). Use [`k6-loop.ps1`](k6-loop.ps1), the fixed version, which also falls back to Docker if k6
isn't installed:

```powershell
.\heyjobs-labs\day19\k6-loop.ps1 -Rate 5 -Minutes 10       # Ctrl+C to stop
#  12:00:00 starting k6 round: 5/s for 10m (docker)
```

It runs Day 18's `loop.js`: a constant **5 requests/s**, 70% `/checkout`, 20% `/hello`, 7%
`/flaky?rate=0.05`, 3% `/slow?ms=400`. One shorter run, the course's example:
`cd day-18-monitoring-your-kubernetes-cluster\monitoring\k6; k6 run -e DURATION=2m loop.js`.
The course's expected summary for that (abridged):

```
     ✓ status is 2xx
     checks.........................: 97.50% ✓ 585      ✗ 15
     http_req_duration..............: avg=22ms min=3ms med=17ms max=455ms p(90)=41ms p(95)=398ms
     http_req_failed................: 2.50%  ✓ 15       ✗ 585
     http_reqs......................: 600    4.99/s
```

`600 requests in 2 min = 5/s`; ~2.5% failed (the `/flaky` share × its 5% rate plus a little).

### 5b. From inside the cluster

File: `day-19-observability-dashboards/dashboards/k6-in-cluster/k6-loop.yaml`

```yaml
kind: Namespace
metadata: {name: loadgen}
---
kind: Deployment                       # a k6 that runs "forever"
metadata: {name: k6-loop, namespace: loadgen}
spec:
  template:
    spec:
      containers:
        - name: k6
          image: grafana/k6:latest     # pin a version in real life
          args: ["run", "--quiet", "/scripts/loop.js"]
          env:
            - {name: BASE_URL, value: "http://shop-frontend.apps"}   # straight to the Service: tests the app, not Traefik
            - {name: RATE, value: "3"}
            - {name: DURATION, value: "720h"}                         # 30 days
          volumeMounts: [{name: scripts, mountPath: /scripts}]
      volumes:
        - name: scripts
          configMap: {name: k6-scripts}                               # loop.js, from Day 18's folder
---
kind: CronJob                          # plus a 2-minute burst at 15/s every 15 minutes
metadata: {name: k6-burst, namespace: loadgen}
spec:
  schedule: "*/15 * * * *"
  concurrencyPolicy: Forbid            # never two bursts at once
  # ... same container with RATE=15, DURATION=2m, restartPolicy: Never
```

```powershell
kubectl create namespace loadgen --dry-run=client -o yaml | kubectl apply -f -
kubectl -n loadgen create configmap k6-scripts --from-file=day-18-monitoring-your-kubernetes-cluster\monitoring\k6\loop.js
kubectl apply -f day-19-observability-dashboards\dashboards\k6-in-cluster\k6-loop.yaml
kubectl -n loadgen get pods
#  k6-loop-xxxxxxxxxx-xxxxx   1/1   Running   0   20s         ← the course's expected output
kubectl -n loadgen logs deploy/k6-loop --tail=3
```

`--from-file=PATH` stores the file under its own name (`loop.js`) as the key; a Windows path is fine.
Stop it with `kubectl -n loadgen scale deploy/k6-loop --replicas=0` (and
`kubectl -n loadgen patch cronjob k6-burst --type merge -p '{\"spec\":{\"suspend\":true}}'` would need
escaped quotes in PowerShell 5.1: simpler is `kubectl -n loadgen delete cronjob k6-burst`, or delete
the whole namespace).

## Step 6. Read the dashboards

Open <http://grafana.localhost:8080/d/service-overview-red> after 10+ minutes of traffic.

- **Request rate**: ~3.5/s for `shop-frontend` at 5/s total (only `/checkout`, `/hello`, `/flaky`,
  `/slow` hit it) and ~3.5/s for `shop-backend` (one `/price` per `/checkout`).
- **Error rate**: near 0.4% (7% of traffic × 5%). A red stat means > 5%.
- **Latency**: p50 ~20 ms, p95 jumps when `/slow?ms=400` is in the window, p99 ~400 ms: the slow 3%
  dominates the tail. That's why you look at p95/p99, not the average.
- **Slowest requests**: click a **TraceId** → the Logs & Traces dashboard opens with `trace_id` set
  and the bottom table shows that trace's spans.

Then **Kubernetes / Infra** (needs Day 18's collectors): pick `cluster = ai-ops-training`, namespace
`apps`; the "Memory vs limit" table has no row for pods without a memory limit, which is itself a
finding. **Home** puts the two side by side.

## Step 7. The queries behind them

The same SQL, by hand (dashboards are only as good as the queries you can run yourself):

```powershell
$Q = 'day-19-observability-dashboards\dashboards\queries'
ch 'SELECT DISTINCT SpanKind, StatusCode FROM otel.otel_traces'     # check the spellings first
Get-Content $Q\01-rate-errors-latency-per-minute.sql | ch      # RED per service per minute
Get-Content $Q\02-top-error-messages.sql | ch                  # most frequent error log messages
Get-Content $Q\03-service-dependencies.sql | ch                # who calls whom (self-join on ParentSpanId = SpanId)
Get-Content $Q\04-failed-requests-with-logs.sql | ch           # last 5 failed requests + their error log line
Get-Content $Q\05-node-pressure.sql | ch                       # node conditions (needs Day 18's cluster collector)
Get-Content $Q\06-replicas-gap.sql | ch                        # deployments with fewer available than desired
Get-Content $Q\07-app-vs-platform.sql | ch                     # p95 latency next to pod CPU, per minute
```

Two techniques worth stealing:

- **`03` self-join**: `otel_traces AS c JOIN otel_traces AS p ON c.TraceId = p.TraceId AND
  c.ParentSpanId = p.SpanId` pairs every span with its parent; `p.ServiceName != c.ServiceName` keeps
  only cross-service calls: a service map from raw spans.
- **`07` app vs platform**: two sub-queries per minute (traces → p95, metrics → CPU) joined on the
  minute. Latency up with CPU flat → your code or a dependency; CPU pinned at the limit → throttling.

## Step 8. An incident drill

Break the app, use only the dashboards to find it, then write it up.

```powershell
# variant 1: errors in the backend
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3
# ... 5 minutes, look at the dashboards, find it, then:
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0

# variant 2: latency in the backend
kubectl -n apps set env deploy/shop-backend INJECT_LATENCY_MS=400
# ... then:
kubectl -n apps set env deploy/shop-backend INJECT_LATENCY_MS=0
```

`kubectl set env` changes the Deployment, so the pods restart with the new value (a small blip in the
graphs too). What you should be able to say from the dashboards alone (expected, not run): variant 1:
the frontend's error rate rises (`/checkout` returns 502 when the backend fails), the **top error
messages** show `injected failure in price` from `shop-backend` and `backend call failed` from
`shop-frontend`, and a failed trace shows the error on the backend span. Variant 2: no errors,
`/checkout` p95 rises by ~400 ms, the slowest traces show the time inside the backend span, and pod
CPU stays flat (it's sleeping, not working). The note template is in the homework answers.

## Step 9. Prove it's code

```powershell
kubectl -n grafana delete pod -l app.kubernetes.io/name=grafana
kubectl -n grafana rollout status deploy/grafana
(Invoke-RestMethod "$GF/api/search?type=dash-db" -Headers $GF_H) | Format-Table title, folderTitle
#  the same four dashboards                                                 ← expected
```

No disk, yet everything is back: the plugin was downloaded again, the datasource came from the values
file, the dashboards from the ConfigMaps. The one thing that **doesn't** come back: anything you
changed in the UI (with `allowUiUpdates: false` you can't even save it). Change a panel title in the
generator instead, regenerate, `kubectl apply -k`, and wait for the sidecar (Exercise 6).

---

# Part D: Clean up

Days 20–21 use Grafana only optionally; ClickHouse is what Keep needs. To save memory:

```powershell
kubectl delete ns loadgen                                   # the in-cluster load (or keep it for Day 20's alerts)
kubectl -n grafana scale deploy/grafana --replicas=0        # back with --replicas=1
```

Remove completely: `helm uninstall grafana -n grafana; kubectl delete ns grafana` (the Secrets go with
the namespace). Stop `k6-loop.ps1` with Ctrl+C. Turn off any fault you injected:
`kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0 INJECT_LATENCY_MS=0`.

> **Day 20 note:** Keep's "synthetic traffic" alert expects k6 requests to keep arriving. If you
> plan to do Day 20 next, keep **one** loop running (5b is the low-effort one).

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Grafana pod `CreateContainerConfigError` | a Secret from Step 1 is missing | `kubectl -n grafana get secret`; create it, delete the pod |
| Grafana pod restarts, log mentions plugin download | no internet / grafana.com unreachable | wait and retry; behind a proxy you'd mirror plugins |
| Panels: `Datasource ClickHouse was not found` / plugin not found | the plugin failed to install | `kubectl -n grafana logs deploy/grafana -c grafana \| Select-String plugin` |
| Panels: `authentication failed` / code 516 | wrong `CLICKHOUSE_PASSWORD` in `grafana-clickhouse` | recreate the Secret from Day 17's, restart Grafana (env is read at start) |
| Panels: `no such host clickhouse.observability` | ClickHouse Service missing | Day 17 Step 1 |
| Dashboards don't appear | ConfigMaps missing label, wrong namespace, sidecar error | `kubectl -n grafana get cm -l grafana_dashboard=1`; sidecar log |
| A dashboard shows **No data** but SQL by hand works | time range too short, variable set to a value with no data, or no traffic | set "Last 1 hour", service = All, start the loop |
| Kubernetes / Infra empty | Day 18's collectors not installed, or metric names differ | Day 18 Step 9, query `01` |
| `loop.ps1`: `Cannot find path ...\day-19-observability-dashboards\monitoring\k6` | path bug in the course script | use `heyjobs-labs\day19\k6-loop.ps1` |
| `bash loop.sh`: WSL error / `No such file` | `bash` in PowerShell is WSL's | the `.ps1` version |
| `python3`: opens the Microsoft Store / not found | Windows alias | `python` |
| `Invoke-RestMethod`: `The remote name could not be resolved: 'grafana.localhost'` | Windows doesn't resolve `*.localhost` for cmdlets | `http://127.0.0.1:8080` + `Host` header |
| `Invoke-RestMethod ... \| Format-Table` shows one row of `{...}` | PS 5.1 pipes a JSON list as one item | wrap the call in `( )` |
| `kubectl patch -p '{"spec":...}'` fails | PS 5.1 stripped the quotes | escape them as `\"`, or avoid patch (scale/delete/apply a file) |

---

# Part F: Cheat sheet

```powershell
# Secrets + install
$GF_PW = [Net.NetworkCredential]::new('', (Read-Host "Grafana admin password" -AsSecureString)).Password
kubectl -n grafana create secret generic grafana-admin --from-literal=admin-user=admin --from-literal=admin-password=$GF_PW
$CH_PW = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n observability get secret clickhouse-credentials -o jsonpath='{.data.password}')))
kubectl -n grafana create secret generic grafana-clickhouse --from-literal=CLICKHOUSE_PASSWORD=$CH_PW
helm upgrade --install grafana grafana-community/grafana --version 14.3.1 -n grafana -f day-19-observability-dashboards\dashboards\grafana-values.yaml
# Dashboards as code
python day-19-observability-dashboards\dashboards\tools\build_dashboards.py
kubectl apply -k day-19-observability-dashboards\dashboards
kubectl -n grafana logs deploy/grafana -c grafana-sc-dashboard --tail=10
# API
$GF = 'http://127.0.0.1:8080'; $GF_H = @{ Host = 'grafana.localhost'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:$GF_PW")) }
(Invoke-RestMethod "$GF/api/search?type=dash-db" -Headers $GF_H) | Format-Table title, folderTitle, uid
Invoke-RestMethod "$GF/api/datasources/uid/clickhouse/health" -Headers $GF_H
# Traffic
.\heyjobs-labs\day19\k6-loop.ps1 -Rate 5 -Minutes 10
kubectl -n loadgen create configmap k6-scripts --from-file=day-18-monitoring-your-kubernetes-cluster\monitoring\k6\loop.js
kubectl apply -f day-19-observability-dashboards\dashboards\k6-in-cluster\k6-loop.yaml
# Drill
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3    # 0 to stop
kubectl -n apps set env deploy/shop-backend INJECT_LATENCY_MS=400    # 0 to stop
# Code, not clicks
kubectl -n grafana delete pod -l app.kubernetes.io/name=grafana
```
