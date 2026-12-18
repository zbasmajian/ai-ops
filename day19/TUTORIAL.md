# Day 19 tutorial: dashboards as code with Grafana and ClickHouse

A step-by-step walkthrough you can do from zero. Every file is explained, and every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md)
(still written for PowerShell). My reference notes are in [`LEARNING.md`](LEARNING.md).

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

**All commands are for the Windows Command Prompt (`cmd.exe`).** No PowerShell, no Git Bash. Open
it with **Start → type `cmd` → Command Prompt**. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Checked on 2026-12-18** on Windows 10 + Docker Desktop (WSL limit 6 GB, 3 CPUs), kind cluster
`kind-ai-ops-training`, in `cmd.exe`. **Run for real, outputs below are real:** every step, 1 to 9:
the Secrets, Grafana (chart `grafana-community/grafana` 14.3.1 → Grafana 13.3.0, ClickHouse plugin
4.26.0), the generator, the four dashboards, both traffic sources, all seven `.sql` files, both
incident drills, and the pod deletion. Every panel of the four dashboards was run through Grafana's
query API and returned data (Step 6). I didn't look at them in a browser.

**One problem in the course files, found and fixed (fixed copy in this folder):** with the course's
`grafana-values.yaml`, **Grafana never started** on my laptop. Its first start runs ~830 database
migrations into SQLite, and one synced write on the kind node's disk took ~0.5 s, so the liveness
probe (160 s) killed it every time, and with no disk it started again from zero. Fix:
[`grafana-values.yaml`](grafana-values.yaml) keeps the database **in memory** (still no disk), gives
the pod more memory for that, and a longer liveness budget (Step 2).

**Time:** about 2.5 hours (the Grafana image, 485 MB, took ~6 minutes to download). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Two Secrets](#step-1-two-secrets)
  - [Step 2. Grafana with Helm](#step-2-grafana-with-helm)
  - [Step 3. The generator and the dashboards](#step-3-the-generator-and-the-dashboards)
  - [Step 4. Load the dashboards](#step-4-load-the-dashboards)
  - [Step 5. Traffic: from the laptop or from the cluster](#step-5-traffic)
  - [Step 6. Read the dashboards](#step-6-read-the-dashboards)
  - [Step 7. The queries behind them](#step-7-the-queries-behind-them)
  - [Step 8. An incident drill](#step-8-an-incident-drill)
  - [Step 9. Prove it's code](#step-9-prove-its-code)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 17 running (ClickHouse, `otel-gateway`, the shop) and Day 18's two collectors (for the
  Kubernetes dashboard; without them that one dashboard is empty, the others still work).
- `helm`, `kubectl`, `jq`, `python` (3.12 here; on Windows the command is `python`, **not**
  `python3`, which may open the Microsoft Store). Check: `where helm kubectl jq python`.
- **Internet** on Grafana's first start: it downloads the ClickHouse plugin from grafana.com.

## A1. Memory

| New today | Requests → limit |
|---|---|
| Grafana (+ sidecar) | 192 Mi → **768 Mi** with my values file (in use: ~450 Mi Grafana + ~80 Mi sidecar) |
| k6 loop in the cluster (Step 5b) | 64 Mi → 256 Mi, plus a CronJob burst every 15 min |
| or k6 in Docker on the laptop (Step 5a) | ~100–300 Mi while it runs |

ClickHouse works harder with Grafana open (every panel is a query, refreshed every 30 s). If memory is
tight, before anything else:

```bat
kubectl -n platform scale deploy/forgejo-runner --replicas=0
kubectl -n platform scale deploy/nexus --replicas=0
kubectl delete -f day-18-monitoring-your-kubernetes-cluster\monitoring\hpa-demo.yaml --ignore-not-found
docker stats --no-stream
```

Run **one** traffic source at a time (laptop loop *or* in-cluster loop), and close dashboard tabs you
aren't looking at.

## A2. Helpers and files in `heyjobs-labs\day19`

Put the helpers on `PATH` **once per Command Prompt window**:

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd;C:\Workspace\aiops-training\heyjobs-labs\day19\cmd
```

| File | What it does |
|---|---|
| [`cmd\new-grafana-secrets.cmd`](cmd/new-grafana-secrets.cmd) | creates both Secrets of Step 1: a random admin password, and the ClickHouse password copied from Day 17. **Prints no password** |
| [`cmd\gf.cmd`](cmd/gf.cmd) | calls Grafana's HTTP API as admin: `gf /api/health`. Reads the password from the Secret itself |
| [`cmd\k6-loop.cmd`](cmd/k6-loop.cmd) | the course's `loop.ps1` / `loop.sh`, fixed (their path to `loop.js` is wrong) (Step 5a) |
| [`grafana-values.yaml`](grafana-values.yaml) | the course's values file with the start-up fix (Step 2) |
| `..\day17\cmd\ch.cmd` | Day 17's `ch`, for Step 7 |

## A3. Command Prompt rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | No hidden password prompt in cmd | so the password is **generated** and stored in a Secret, and read back only when you need it (Step 1) |
| 2 | A Secret key with a `-` in it: `-o go-template="{{index .data \"admin-password\" \| base64decode}}"` | `.data.admin-password` would be read as "admin minus password"; `index` takes the name as a string. `\"` = a `"` for kubectl inside cmd's `"..."` |
| 3 | `curl.exe` reaches `http://grafana.localhost:8080` directly | curl resolves `*.localhost` to your own machine itself |
| 4 | JSON answers: pipe them to `jq` (`gf ... \| jq .`) | `jq .` pretty-prints; `jq -r ".[] \| [.a, .b] \| @tsv"` makes a table |
| 5 | A URL with `?` or `&`: in **double quotes** | `&` would end the command |
| 6 | `.sh` and `.ps1` scripts: use the `.cmd` helpers | `bash` in cmd starts WSL's bash; PowerShell isn't used here |
| 7 | `python`, not `python3` | Windows' Python launcher name |
| 8 | `cp -r` → `xcopy /e /i SRC DEST`; `diff` → `fc` | the cmd tools |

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
| Secrets `grafana-admin`, `grafana-clickhouse` | created on the command line, never in git |

## B2. RED and the golden signals

| Signal | Question | Panel here |
|---|---|---|
| **R**ate | how many requests per second? | `count() / $__interval_s` of SERVER spans |
| **E**rrors | what share fails? | `100 * countIf(StatusCode error) / count()` |
| **D**uration | how slow, for most and for the worst? | p50 / p95 / p99 of `Duration` |
| (+ **Saturation**) | how full are the resources? | pod CPU vs limit, memory vs limit (Kubernetes / Infra) |

Put app signals **next to** platform signals: "latency up + CPU at limit" is a different incident
from "latency up + CPU flat" (Exercise 4, and Step 8).

## B3. Grafana macros used in the SQL

The ClickHouse plugin replaces these before the query reaches ClickHouse:

| Macro | Becomes |
|---|---|
| `$__timeFilter(Timestamp)` | `Timestamp >= <from> AND Timestamp <= <to>` (the dashboard's time range) |
| `$__timeInterval(Timestamp)` | the time rounded down to the panel's interval (one point per bucket) |
| `$__interval_s` | that interval in seconds (so `count() / $__interval_s` = per second) |
| `$service`, `${trace_id}` | the value of a dashboard variable |
| `$__conditionalAll(cond, $service)` | `cond` if specific values are picked, `1=1` if "All" |

`$__conditionalAll` is applied **in the browser** by the plugin, before the query is sent. If you
send a panel's SQL to Grafana's API yourself (as I did in Step 6), it arrives unexpanded and
ClickHouse answers `Function with name '$__conditionalAll' does not exist`.

---

# Part C: The walkthrough

## Step 1. Two Secrets

```bat
kubectl create namespace grafana --dry-run=client -o yaml | kubectl apply -f -
new-grafana-secrets
kubectl -n grafana get secret
```

Output (real):

```
namespace/grafana created
secret/grafana-admin created
secret/grafana-clickhouse created
NAME                 TYPE     DATA   AGE
grafana-admin        Opaque   2      2s
grafana-clickhouse   Opaque   1      1s
```

What [`new-grafana-secrets.cmd`](cmd/new-grafana-secrets.cmd) does:

```bat
for /f %%p in ('docker exec ai-ops-training-control-plane sh -c "LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 24"') do set "GF_PW=%%p"
kubectl -n grafana create secret generic grafana-admin --from-literal=admin-user=admin --from-literal=admin-password=%GF_PW%
set "GF_PW="

for /f %%p in ('kubectl -n observability get secret clickhouse-credentials -o go-template^="{{.data.password | base64decode}}"') do set "CH_PW=%%p"
kubectl -n grafana create secret generic grafana-clickhouse --from-literal=CLICKHOUSE_PASSWORD=%CH_PW%
set "CH_PW="
```

| Piece | Meaning |
|---|---|
| `docker exec ai-ops-training-control-plane sh -c "... /dev/urandom ..."` | 24 random letters and digits, made by Linux in the kind node (cmd's `%RANDOM%` is not for passwords). The course has you **type** one; cmd can't hide what you type |
| `for /f %%p in ('...') do set "GF_PW=%%p"` | catch the output in a variable, never printed |
| `--from-literal=admin-user=admin --from-literal=admin-password=...` | two keys; the values file names them (`userKey`, `passwordKey`) |
| `go-template^="{{.data.password \| base64decode}}"` | Day 17's ClickHouse password, decoded by kubectl. `^=`: inside `for /f ('...')` an unquoted `=` must be escaped |
| key `CLICKHOUSE_PASSWORD` | `envFromSecret` turns every key into an **env var** of the same name |
| `set "GF_PW="`, `set "CH_PW="` (+ `setlocal`) | the values stay only in the cluster |

To log in to the browser later, show the admin password (on your screen only):

```bat
kubectl -n grafana get secret grafana-admin -o go-template="{{index .data \"admin-password\" | base64decode}}"
```

## Step 2. Grafana with Helm

File: `day-19-observability-dashboards\dashboards\grafana-values.yaml`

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

**Install with my copy, [`heyjobs-labs\day19\grafana-values.yaml`](grafana-values.yaml).** It is the
course file plus three changes:

```yaml
persistence:
  enabled: false
  inMemory:                  # Grafana's SQLite database and plugins folder in an emptyDir with medium
    enabled: true            #   Memory (RAM), not on the node's disk. Still no disk: deleting the pod
    sizeLimit: 200Mi         #   loses everything, exactly as the course intends
resources:
  limits: {memory: 768Mi}    # 512Mi in the course; files in memory count against the pod's limit
livenessProbe:               # the chart's probe, but failureThreshold 30 instead of 10:
  httpGet: {path: /api/health, port: grafana}
  initialDelaySeconds: 60    #   60 + 30 × 10 s = 6 minutes to start before the kubelet restarts it
  periodSeconds: 10          #   (the chart's 10 gives 160 s)
  timeoutSeconds: 30
  failureThreshold: 30
```

**Why (real):** with the course file, the pod never became Ready:

```
NAME                       READY   STATUS    RESTARTS       AGE
grafana-644c77d987-jjqth   1/2     Running   4 (113s ago)   18m
```

Its log showed ~1.3 s between database migrations that each took 1–2 ms, and only 89 of ~830 done
when the liveness probe killed it. The node's CPU was at 29%, so it wasn't CPU. A test on the kind
node's disk found it: 50 synced 4 KB writes took **23.4 s** (0.47 s each), the same writes to memory
took 0.0003 s. SQLite syncs after every migration; with no persistent disk each restart started
from migration 1 again, forever. With the database in memory, the migrations took 2 s. Then
loading the bundled plugins took the start to **152 s**, just under the chart's 160 s, hence the
longer probe.

```bat
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo update grafana-community
helm upgrade --install grafana grafana-community/grafana --version 14.3.1 -n grafana ^
  -f heyjobs-labs\day19\grafana-values.yaml
kubectl -n grafana rollout status deploy/grafana --timeout=900s
kubectl -n grafana get pods
```

Output (real, shortened):

```
"grafana-community" has been added to your repositories
Release "grafana" does not exist. Installing it now.
STATUS: deployed
NOTES:
1. Get your 'admin' user password by running:
   kubectl get secret --namespace grafana grafana-admin -o jsonpath="{.data.admin-password}" | base64 --decode ; echo
...
######   WARNING: Persistence is disabled!!! You will lose your data when   #####
######            the Grafana pod is terminated.                            #####
deployment "grafana" successfully rolled out
NAME                       READY   STATUS    RESTARTS        AGE
grafana-789876cf7d-4vps4   2/2     Running   1 (2m11s ago)   4m8s
```

| Piece | Meaning |
|---|---|
| `grafana-community` repository | the course uses it: the older `grafana/grafana` chart says it's moving there |
| `NOTES 1.` | the chart's Bash command for the password. Use the cmd one from Step 1 instead |
| `WARNING: Persistence is disabled` | on purpose (B1) |
| `--timeout=900s` | the first time, the image download (485 MB) took **5 min 40 s** on my laptop |
| `READY 2/2` | Grafana **and** the dashboard sidecar |
| `RESTARTS 1` | the first start couldn't reach grafana.com for the plugin (below); the second worked |

The restart, from `kubectl -n grafana logs deploy/grafana -c grafana --previous` (real):

```
failed to install plugin grafana-clickhouse-datasource@: Get "https://grafana.com/api/plugins/grafana-clickhouse-datasource/versions": context deadline exceeded (Client.Timeout exceeded while awaiting headers)
```

A network timeout to grafana.com: Grafana exits, the kubelet starts it again, and it worked on the
next try. That's the "needs internet at start" in the values file, for real. (Production pins the
plugin version, or ships it in the image, so a start never depends on a website.)

Check it (rule 3 for `curl.exe`, and [`gf.cmd`](cmd/gf.cmd) for calls that need the login):

```bat
curl.exe -s http://grafana.localhost:8080/api/health
gf /api/datasources/uid/clickhouse/health
gf /api/datasources/uid/clickhouse/health | jq .
```

Output (real):

```
{
  "database": "ok",
  "version": "13.3.0",
  "commit": "6f8ce3c693b493043ebcd4787566d2b6b118b0f0"
}
{"message":"Data source is working","status":"OK"}
{
  "message": "Data source is working",
  "status": "OK"
}
```

| Piece | Meaning |
|---|---|
| `/api/health` | no login needed: is Grafana up, is its DB ok |
| `/api/datasources/uid/clickhouse/health` | Grafana tests the datasource for you (= "Save & test" in the UI). OK = the plugin is installed, the password from the Secret works, ClickHouse answers on 9000 |
| `gf PATH` | `curl.exe -s -u admin:PASSWORD "http://grafana.localhost:8080PATH"`, the password read from the Secret inside the script |
| `\| jq .` | pretty-print the JSON |

Then the browser: <http://grafana.localhost:8080>, user `admin`, password from Step 1's command.

## Step 3. The generator and the dashboards

File: `day-19-observability-dashboards\dashboards\tools\build_dashboards.py` (521 lines; the patterns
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

The generator writes into its own folder's `..\grafana\`. To keep the course folder clean, run it on
a **copy** (as in Exercise 3) and compare:

```bat
xcopy /e /i /q day-19-observability-dashboards\dashboards %TEMP%\day19-dashboards
python %TEMP%\day19-dashboards\tools\build_dashboards.py
fc /w day-19-observability-dashboards\dashboards\grafana\service-overview-red.json %TEMP%\day19-dashboards\grafana\service-overview-red.json
for %f in (day-19-observability-dashboards\dashboards\grafana\*.json) do @echo %~zf %~nxf
for %f in (%TEMP%\day19-dashboards\grafana\*.json) do @echo %~zf %~nxf
```

Output (real):

```
17 File(s) copied
wrote service-overview-red.json
wrote logs-and-traces.json
wrote kubernetes-infra.json
wrote golden-signals-home.json
Comparing files DAY-19-OBSERVABILITY-DASHBOARDS\DASHBOARDS\GRAFANA\service-overview-red.json and C:\USERS\...\DAY19-DASHBOARDS\GRAFANA\SERVICE-OVERVIEW-RED.JSON
FC: no differences encountered
10006 golden-signals-home.json
19761 kubernetes-infra.json
11374 logs-and-traces.json
14752 service-overview-red.json
10366 golden-signals-home.json
20387 kubernetes-infra.json
11797 logs-and-traces.json
15298 service-overview-red.json
```

| Piece | Meaning |
|---|---|
| `xcopy /e /i /q SRC DEST` | copy a folder with its subfolders (`/e`), `DEST` is a folder (`/i`), quietly (`/q`) |
| `fc /w A B` | compare two text files, ignoring spaces and line endings (`/w`). `fc /b` (byte by byte) says they differ |
| `for %f in (*.json) do @echo %~zf %~nxf` | each file's size (`%~z`) and name (`%~nx`). At the prompt `%f`, in a `.cmd` file `%%f` |

**The same JSON, but bigger files:** Python's `write_text` on Windows writes **CRLF** line endings
(2 bytes per line instead of 1). 14752 → 15298 bytes = 546 more = one per line. Git doesn't care here
(the repo's `.gitattributes` says `eol=lf`, so git normalises them), and Grafana parses either. If a
tool ever complains, the fix in the script is `write_text(..., newline="\n")` (Python 3.10+).

## Step 4. Load the dashboards

File: `day-19-observability-dashboards\dashboards\kustomization.yaml`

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

Preview what it generates, then apply it:

```bat
kubectl kustomize day-19-observability-dashboards\dashboards | findstr /c:"name: dashboard" /c:"grafana_folder" /c:"grafana_dashboard"
kubectl apply -k day-19-observability-dashboards\dashboards
kubectl -n grafana get configmap -l grafana_dashboard=1
kubectl -n grafana logs deploy/grafana -c grafana-sc-dashboard --tail=4
gf "/api/search?type=dash-db" | jq -r ".[] | [.folderTitle, .title, .uid] | @tsv"
```

Output (real; sidecar log lines shortened):

```
    grafana_folder: Home
    grafana_dashboard: "1"
  name: dashboard-golden-signals-home
    grafana_folder: Platform
    grafana_dashboard: "1"
  name: dashboard-kubernetes-infra
    ... (two more for Applications)
configmap/dashboard-golden-signals-home created
configmap/dashboard-kubernetes-infra created
configmap/dashboard-logs-and-traces created
configmap/dashboard-service-overview-red created
NAME                             DATA   AGE
dashboard-golden-signals-home    1      3s
dashboard-kubernetes-infra       1      2s
dashboard-logs-and-traces        1      1s
dashboard-service-overview-red   1      0s
{"level": "INFO", "msg": "Found a folder override annotation, placing the dashboard-service-overview-red in: /tmp/dashboards/Applications"}
{"level": "INFO", "msg": "Writing /tmp/dashboards/Applications/service-overview-red.json (ascii)"}
{"level": "INFO", "msg": "None sent to http://localhost:3000/api/admin/provisioning/dashboards/reload. Response: 200 OK {\"message\":\"Dashboards config reloaded\"}"}
Applications	Application Logs & Traces	logs-and-traces
Home	Home: Golden signals (app + platform)	golden-signals-home
Platform	Kubernetes / Infra	kubernetes-infra
Applications	Service Overview (RED)	service-overview-red
```

| Piece | Meaning |
|---|---|
| `kubectl kustomize DIR` | build the ConfigMaps and print them, without applying. `kubectl apply -k DIR` builds **and** applies |
| `-l grafana_dashboard=1` | only ConfigMaps with that label |
| `-c grafana-sc-dashboard` | the sidecar container's log: it found the annotation, wrote the file, told Grafana to reload |
| `gf "/api/search?type=dash-db"` | Grafana's list of dashboards; in double quotes for the `?` |
| `jq -r ".[] \| [.folderTitle, .title, .uid] \| @tsv"` | for each dashboard in the list, three fields separated by tabs; `-r` = plain text, no quotes |

In the UI: **Dashboards** → folders Applications, Home, Platform.

## Step 5. Traffic

Empty dashboards teach nothing. Two ways to keep traffic flowing; use **one** at a time.

### 5a. From the laptop

The course's `k6-in-cluster\loop.ps1` and `loop.sh` look for `loop.js` in
`..\..\monitoring\k6`, which doesn't exist (it's in **Day 18**'s folder). Use
[`k6-loop.cmd`](cmd/k6-loop.cmd), the fixed version for cmd. It uses k6 if it's installed,
otherwise Docker:

```bat
k6-loop 5 2
```

(5 requests/s, rounds of 2 minutes, again and again. `k6-loop` alone = 5/s, 10-minute rounds. Stop
with **Ctrl+C**, then `Y`.)

Output (real, the first round):

```
12:04:57 starting k6 round: 5/s for 2m (docker)

  █ THRESHOLDS

    http_req_duration
    ✓ 'p(95)<1000' p(95)=427.38ms

    http_req_failed
    ✓ 'rate<0.10' rate=0.16%

  █ TOTAL RESULTS

    checks_succeeded...: 99.83% 596 out of 597
    ✗ status is 2xx
      ↳  99% — ✓ 596 / ✗ 1

    HTTP
    http_req_duration..............: avg=125.91ms min=5.56ms med=51.43ms max=2.68s p(90)=267.87ms p(95)=427.38ms
    http_req_failed................: 0.16%  1 out of 597
    http_reqs......................: 597    4.973696/s

    EXECUTION
    dropped_iterations.............: 4      0.033325/s
12:07:57 starting k6 round: 5/s for 2m (docker)
```

It runs Day 18's `loop.js`: a constant **rate** (`constant-arrival-rate`: 5 new requests per second,
however long each takes), 70% `/checkout`, 20% `/hello`, 7% `/flaky?rate=0.05`, 3% `/slow?ms=400`.

| Number | Meaning |
|---|---|
| `597 ... 4.97/s` | 2 minutes × 5/s = 600, minus 4 `dropped_iterations` (k6 had no free VU at that moment) |
| `1 out of 597` failed | a `/flaky` request doing its job (7% × 5% ≈ 0.35% expected) |
| `p(95)=427ms` | the 3% `/slow?ms=400` requests dominate the tail |

What's in the script, for each round:

```bat
docker run --rm -i -v "%CD%:/scripts" grafana/k6 run -q -e RATE=%RATE% -e DURATION=%MINUTES%m -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=shop.localhost /scripts/loop.js
```

(the same pattern as Day 18 Step 4, run from Day 18's `k6` folder; `:round` ... `goto round`
repeats it).

### 5b. From inside the cluster

File: `day-19-observability-dashboards\dashboards\k6-in-cluster\k6-loop.yaml`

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

```bat
kubectl create namespace loadgen --dry-run=client -o yaml | kubectl apply -f -
kubectl -n loadgen create configmap k6-scripts --from-file=day-18-monitoring-your-kubernetes-cluster\monitoring\k6\loop.js
kubectl apply -f day-19-observability-dashboards\dashboards\k6-in-cluster\k6-loop.yaml
kubectl -n loadgen rollout status deploy/k6-loop --timeout=600s
kubectl -n loadgen get pods,cronjob
```

Output (real):

```
namespace/loadgen created
configmap/k6-scripts created
namespace/loadgen configured
deployment.apps/k6-loop created
cronjob.batch/k6-burst created
deployment "k6-loop" successfully rolled out
NAME                          READY   STATUS    RESTARTS   AGE
pod/k6-loop-6f78dff6f-w5w9m   1/1     Running   0          37s
NAME                     SCHEDULE       TIMEZONE   SUSPEND   ACTIVE   LAST SCHEDULE   AGE
cronjob.batch/k6-burst   */15 * * * *   <none>     False     0        <none>          37s
```

- `--from-file=PATH` stores the file under its own name (`loop.js`) as the key; a Windows path is fine.
- `kubectl -n loadgen logs deploy/k6-loop` prints **nothing**: `--quiet`, and the summary only comes
  at the end of a run, which is 30 days away. Check that it works in ClickHouse instead (Step 7, query
  01: the request counts per minute go up to ~190 for `shop-frontend`).

Stop it with `kubectl -n loadgen scale deploy/k6-loop --replicas=0` and
`kubectl -n loadgen delete cronjob k6-burst`, or delete the whole namespace. (The course's
`kubectl patch cronjob ... -p '{"spec":{"suspend":true}}'` needs `"{\"spec\":{\"suspend\":true}}"`
in cmd; deleting is simpler.)

## Step 6. Read the dashboards

Open <http://grafana.localhost:8080/d/service-overview-red> after 10+ minutes of traffic.

- **Request rate**: ~3/s for `shop-frontend` with 5b's loop (all of the loop's requests hit it),
  ~2.2/s for `shop-backend` (one `/price` per `/checkout`), and a jump to ~15/s every 15 minutes
  (the CronJob burst).
- **Error rate**: near 0.4% (7% of traffic × 5% on `/flaky`). A red stat means > 5%.
- **Latency**: p50 ~20–40 ms, p95 jumps when `/slow?ms=400` is in the window, p99 ~400 ms: the slow 3%
  dominates the tail. That's why you look at p95/p99, not the average.
- **Slowest requests**: click a **TraceId** → the Logs & Traces dashboard opens with `trace_id` set
  and the bottom table shows that trace's spans.

Then **Kubernetes / Infra** (needs Day 18's collectors): pick `cluster = ai-ops-training`, namespace
`apps`; the "Memory vs limit" table has no row for pods without a memory limit, which is itself a
finding. **Home** puts the two side by side.

**Tested without a browser:** I sent every panel's own query (from the JSON files) through Grafana's
query API (`/api/ds/query`), with "All" for the variables, over the last 30 minutes. Every panel of
the four dashboards answered with data, for example (real):

```
ok   Requests, selected range: rows=1 first=[2536]
ok   Services reporting: rows=1 first=[2]
ok   Slowest endpoints (p95): rows=7 first=["shop-frontend","GET /slow",35,450.6,500.3,0]
ok   Service dependencies (calls): rows=1 first=["shop-frontend","shop-backend",770,61.8]
ok   Node CPU (cores): rows=31
ok   Replicas: desired vs available: rows=30
```

`Spans of the selected trace` was empty, correctly: it needs a `trace_id`.

## Step 7. The queries behind them

The same SQL, by hand (dashboards are only as good as the queries you can run yourself). Check the
spellings first, since the panels match both forms:

```bat
set Q=day-19-observability-dashboards\dashboards\queries
ch "SELECT DISTINCT SpanKind, StatusCode FROM otel.otel_traces"
ch < %Q%\01-rate-errors-latency-per-minute.sql
ch < %Q%\02-top-error-messages.sql
ch < %Q%\03-service-dependencies.sql
ch < %Q%\04-failed-requests-with-logs.sql
ch < %Q%\05-node-pressure.sql
ch < %Q%\06-replicas-gap.sql
ch < %Q%\07-app-vs-platform.sql
```

Output (real, shortened):

```
   +-SpanKind-+-StatusCode-+
1. | Server   | Unset      |
2. | Client   | Unset      |
3. | Server   | Error      |
   +----------+------------+
    +--------------minute-+-ServiceName---+-requests-+-error_pct-+-p50_ms-+-p95_ms-+-p99_ms-+   ← 01
 1. | 2026-12-18 19:42:00 | shop-backend  |        7 |         0 |    1.5 |    1.7 |    1.8 |
 2. | 2026-12-18 19:42:00 | shop-frontend |        6 |         0 |    1.3 |    2.7 |    2.9 |
 ...
47. | 2026-12-18 20:05:00 | shop-backend  |       78 |         0 |   19.6 |   32.2 |  313.3 |
48. | 2026-12-18 20:05:00 | shop-frontend |      100 |         0 |   26.1 |  427.4 | 1318.5 |
49. | 2026-12-18 20:06:00 | shop-backend  |      215 |         0 |   23.9 |   71.3 |  111.7 |
50. | 2026-12-18 20:06:00 | shop-frontend |      311 |         0 |     38 |    403 |  417.2 |
 ...
59. | 2026-12-18 20:11:00 | shop-backend  |      138 |         0 |   25.2 |   53.1 |   67.3 |
60. | 2026-12-18 20:11:00 | shop-frontend |      192 |      1.56 |   38.7 |  273.6 |  442.2 |
   +-ServiceName---+-message-------------------+-occurrences-+---------------------last_seen-+   ← 02
1. | shop-frontend | request                   |           4 | 2026-12-18 20:11:36.697366528 |
2. | shop-frontend | injected failure in flaky |           4 | 2026-12-18 20:11:36.506812416 |
   +-caller--------+-callee-------+-calls-+-callee_p95_ms-+                                       ← 03
1. | shop-frontend | shop-backend |   846 |          61.9 |
   +-TraceId--------------------------+-ServiceName---+-SpanName---+----ms-+-log_line------------------+   ← 04
1. | 5488c386bb0d57ab65102a292e12d7dd | shop-frontend | GET /flaky | 263.2 | injected failure in flaky |
2. | 5488c386bb0d57ab65102a292e12d7dd | shop-frontend | GET /flaky | 263.2 | request                   |
 ...
   +-node--------------------------+-MetricName-------------------------+-under_pressure-+-----------last_seen-+   ← 05
1. | ai-ops-training-control-plane | k8s.node.condition_disk_pressure   |              0 | 2026-12-18 20:12:27 |
2. | ai-ops-training-control-plane | k8s.node.condition_pid_pressure    |              0 | 2026-12-18 20:12:27 |
3. | ai-ops-training-control-plane | k8s.node.condition_memory_pressure |              0 | 2026-12-18 20:12:27 |
    +--------------minute-+-p95_ms-+-cpu_cores-+                                                  ← 07
 ...
24. | 2026-12-18 20:05:00 |  427.4 |     0.005 |
25. | 2026-12-18 20:06:00 |    403 |     0.164 |
```

How to read it:

- **01**, 19:42 to 20:04: **12 requests a minute** per service with no load running. That's the
  **readiness probes** (`/healthz` every 5 s = 12/min): the shop traces them too. From 20:05 my
  laptop loop (5a), from 20:09 the in-cluster loop (5b, ~190/min for the frontend).
- **02** and **04**: the only errors are `/flaky` doing its job, and each failed request has two
  error lines (the app's message, and the `request` summary line logged at level ERROR).
- **03**: a service map from raw spans. `otel_traces AS c JOIN otel_traces AS p ON c.TraceId =
  p.TraceId AND c.ParentSpanId = p.SpanId` pairs every span with its parent;
  `p.ServiceName != c.ServiceName` keeps only cross-service calls.
- **05**: no pressure (0). **06** printed **nothing**: no Deployment has fewer available than
  desired replicas, which is the good answer.
- **07**: two sub-queries per minute (traces → p95, metrics → CPU) joined on the minute. Latency up
  with CPU flat → your code or a dependency; CPU pinned at the limit → throttling (Day 18).

## Step 8. An incident drill

Break the app, use only the dashboards (and the queries behind them) to find it, then write it up.

**Variant 1: errors in the backend.**

```bat
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3
kubectl -n apps rollout status deploy/shop-backend --timeout=300s
```

Wait 4–5 minutes, look at the dashboards. What they showed, as SQL (real, last 3 minutes):

```bat
ch "SELECT ServiceName, count() AS requests, round(100 * countIf(StatusCode = 'Error') / count(), 1) AS error_pct FROM otel.otel_traces WHERE SpanKind = 'Server' AND Timestamp > now() - INTERVAL 3 MINUTE GROUP BY ServiceName"
ch < day-19-observability-dashboards\dashboards\queries\02-top-error-messages.sql
```

```
   +-ServiceName---+-requests-+-error_pct-+
1. | shop-frontend |     2465 |      20.9 |
2. | shop-backend  |     1771 |      28.8 |
   +---------------+----------+-----------+
   +-ServiceName---+-message-----------------------------------------------------------------------------------------+-occurrences-+
1. | shop-frontend | request                                                                                         |         577 |
2. | shop-backend  | injected failure in price                                                                       |         571 |
3. | shop-backend  | request                                                                                         |         571 |
4. | shop-frontend | backend call failed: 500 Server Error: INTERNAL SERVER ERROR for url: http://shop-backend/price |         563 |
5. | shop-frontend | injected failure in flaky                                                                       |          14 |
```

The backend fails ~30% (28.8%), as injected. The frontend's error rate is lower (20.9%) because
only `/checkout` (70% of the loop) calls the backend: 70% × 30% ≈ 21%. The messages point at the
cause: the backend's `injected failure in price`, and the frontend's `backend call failed: 500 ...
for url: http://shop-backend/price`. **The frontend is the victim; the backend is the cause.**
(The 2465 requests in 3 minutes include one 15/s CronJob burst.)

```bat
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0
```

**Variant 2: latency in the backend.**

```bat
kubectl -n apps set env deploy/shop-backend INJECT_LATENCY_MS=400
kubectl -n apps rollout status deploy/shop-backend --timeout=300s
```

Wait 4–5 minutes. Real, last 3 minutes:

```bat
ch "SELECT ServiceName, SpanName, count() AS n, round(quantile(0.5)(Duration) / 1e6, 1) AS p50_ms, round(quantile(0.95)(Duration) / 1e6, 1) AS p95_ms, round(100 * countIf(StatusCode = 'Error') / count(), 1) AS error_pct FROM otel.otel_traces WHERE SpanKind = 'Server' AND SpanName IN ('GET /checkout', 'GET /price') AND Timestamp > now() - INTERVAL 3 MINUTE GROUP BY ServiceName, SpanName"
ch < day-19-observability-dashboards\dashboards\queries\07-app-vs-platform.sql
```

```
   +-ServiceName---+-SpanName------+----n-+-p50_ms-+-p95_ms-+-error_pct-+
1. | shop-backend  | GET /price    | 1181 |    425 |  450.3 |         0 |
2. | shop-frontend | GET /checkout | 1174 |  443.5 |  525.9 |         0 |
   +---------------+---------------+------+--------+--------+-----------+
    +--------------minute-+-p95_ms-+-cpu_cores-+
 ...
28. | 2026-12-18 20:19:00 |  442.5 |     0.241 |
29. | 2026-12-18 20:20:00 |  472.6 |      0.12 |
30. | 2026-12-18 20:21:00 |  531.9 |      0.38 |
31. | 2026-12-18 20:22:00 |  522.7 |     0.249 |
```

No errors. `/price` takes 425 ms at the median (the 400 ms injected + its normal ~25 ms), and
`/checkout` takes almost exactly that plus its own work: **the time is inside the backend span**.
CPU stays in the same range as before (0.1–0.4 cores; the backend is sleeping, not working). On the
dashboard: p95 up, errors flat, CPU flat.

```bat
kubectl -n apps set env deploy/shop-backend INJECT_LATENCY_MS=0
kubectl -n apps rollout status deploy/shop-backend --timeout=300s
```

| Piece | Meaning |
|---|---|
| `kubectl set env deploy/X NAME=value` | changes the Deployment's pod template, so the pods restart with the new value (a small blip in the graphs) |
| `Duration / 1e6` | spans store nanoseconds; 1e6 ns = 1 ms |
| `quantile(0.5)(...)` | the median: half the requests were faster |

The note template is in the homework answers.

## Step 9. Prove it's code

```bat
kubectl -n grafana delete pod -l app.kubernetes.io/name=grafana
kubectl -n grafana wait --for=condition=Ready pod -l app.kubernetes.io/name=grafana --timeout=600s
gf /api/datasources/uid/clickhouse/health
gf "/api/search?type=dash-db" | jq -r ".[] | [.folderTitle, .title] | @tsv"
```

Output (real):

```
pod "grafana-789876cf7d-4vps4" deleted from grafana namespace
pod/grafana-789876cf7d-zqwt8 condition met
{"message":"Data source is working","status":"OK"}
Applications	Application Logs & Traces
Home	Home: Golden signals (app + platform)
Platform	Kubernetes / Infra
Applications	Service Overview (RED)
```

Timeline (real): pod deleted at 12:23:11, Ready at 12:25:14, the four dashboards back at 12:26:06.
Three things I learned on the way:

- **`kubectl rollout status` doesn't wait here**: it said `successfully rolled out` at once,
  because deleting a pod doesn't change the Deployment. `kubectl wait --for=condition=Ready pod ...`
  waits for the new pod itself.
- Right after `condition met`, `gf` got `no available server` (Traefik hadn't seen the new pod yet;
  `jq` then says `parse error: Invalid numeric literal`). A few seconds later it worked.
- The first `search` came back **empty**: Grafana was Ready a minute before the sidecar had written
  the dashboards (`Initial sync complete` in its log). Ask again after a minute.

No disk, yet everything is back: the plugin was downloaded again, the datasource came from the values
file, the dashboards from the ConfigMaps. The one thing that **doesn't** come back: anything you
changed in the UI (with `allowUiUpdates: false` you can't even save it). Change a panel title in the
generator instead, regenerate, `kubectl apply -k`, and wait for the sidecar (Exercise 6).

---

# Part D: Clean up

> **Day 20 note:** Keep's "synthetic traffic" alert expects k6 requests to keep arriving. If you
> plan to do Day 20 next, keep **the in-cluster loop (5b) running** and skip the first line below.

To save memory:

```bat
kubectl delete ns loadgen
kubectl -n grafana scale deploy/grafana --replicas=0
```

- line 1: the in-cluster load (or keep it for Day 20);
- line 2: Grafana stopped; back with `--replicas=1` (and ~3 minutes, see Step 9).

Remove completely:

```bat
helm uninstall grafana -n grafana
kubectl delete ns grafana
rmdir /s /q %TEMP%\day19-dashboards
```

(The Secrets go with the namespace; the last line removes Step 3's copy.) Stop `k6-loop` with
**Ctrl+C**, `Y`. Turn off any fault you injected:

```bat
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0 INJECT_LATENCY_MS=0
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Grafana `1/2 Running`, `RESTARTS` climbing, log full of `Executing migration` | slow synced writes on the node's disk: the first start doesn't finish before the liveness probe | install with [`heyjobs-labs\day19\grafana-values.yaml`](grafana-values.yaml) (Step 2) |
| `rollout status` times out on the first install, pod `ContainerCreating` | the 485 MB image is still downloading | `kubectl -n grafana describe pod -l app.kubernetes.io/name=grafana` (Events: `Pulling image`), run `rollout status` again |
| Grafana restarted once, log: `failed to install plugin ... context deadline exceeded` | grafana.com didn't answer in time | nothing: it retries on its own. Behind a proxy you'd mirror plugins |
| Grafana pod `CreateContainerConfigError` | a Secret from Step 1 is missing | `kubectl -n grafana get secret`; `new-grafana-secrets`, delete the pod |
| `new-grafana-secrets`: `error: failed to create secret secrets "grafana-admin" already exists` | you ran it twice | `kubectl -n grafana delete secret grafana-admin grafana-clickhouse`, run it again, delete the Grafana pod |
| Panels: `Datasource ClickHouse was not found` / plugin not found | the plugin failed to install | `kubectl -n grafana logs deploy/grafana -c grafana \| findstr /i plugin` |
| Panels: `authentication failed` / code 516 | wrong `CLICKHOUSE_PASSWORD` in `grafana-clickhouse` | recreate the Secrets (row above), restart Grafana (env is read at start) |
| Panels: `no such host clickhouse.observability` | ClickHouse Service missing | Day 17 Step 1 |
| `Function with name '$__conditionalAll' does not exist` | a panel's SQL sent without the browser's expansion (API, or copied to `ch`) | replace the macro by `1=1` (= "All") or by the condition itself |
| Dashboards don't appear | ConfigMaps missing label, wrong namespace, sidecar error, or just not yet | `kubectl -n grafana get cm -l grafana_dashboard=1`; sidecar log; wait a minute after a restart |
| A dashboard shows **No data** but SQL by hand works | time range too short, variable set to a value with no data, or no traffic | set "Last 1 hour", service = All, start a loop |
| Kubernetes / Infra empty | Day 18's collectors not installed, or metric names differ | Day 18 Step 9, query `01` |
| `gf`: `no available server` | Grafana pod not Ready yet, or just became Ready (Traefik lags) | `kubectl -n grafana get pods`; wait a few seconds |
| `jq: parse error: Invalid numeric literal` | the answer wasn't JSON (often `no available server`) | run the `gf` line without `\| jq` to see it |
| `gf`: `could not read the Secret grafana-admin` | Step 1 not done, or wrong cluster | `kubectl -n grafana get secret` |
| `k6-loop` is not recognized | `day19\cmd` isn't on `PATH` in this window | Part A2 |
| `bash loop.sh`: WSL error / `No such file` | `bash` in cmd is WSL's | `k6-loop` |
| `python3`: opens the Microsoft Store / not found | Windows alias | `python` |

---

# Part F: Cheat sheet

```bat
rem Once per window
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd;C:\Workspace\aiops-training\heyjobs-labs\day19\cmd

rem Secrets + install
kubectl create namespace grafana --dry-run=client -o yaml | kubectl apply -f -
new-grafana-secrets
helm upgrade --install grafana grafana-community/grafana --version 14.3.1 -n grafana -f heyjobs-labs\day19\grafana-values.yaml
kubectl -n grafana get secret grafana-admin -o go-template="{{index .data \"admin-password\" | base64decode}}"

rem Dashboards as code
python %TEMP%\day19-dashboards\tools\build_dashboards.py
kubectl apply -k day-19-observability-dashboards\dashboards
kubectl -n grafana logs deploy/grafana -c grafana-sc-dashboard --tail=10

rem API
gf /api/datasources/uid/clickhouse/health
gf "/api/search?type=dash-db" | jq -r ".[] | [.folderTitle, .title, .uid] | @tsv"

rem Traffic
k6-loop 5 10
kubectl -n loadgen create configmap k6-scripts --from-file=day-18-monitoring-your-kubernetes-cluster\monitoring\k6\loop.js
kubectl apply -f day-19-observability-dashboards\dashboards\k6-in-cluster\k6-loop.yaml

rem Drill (0 to stop)
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3
kubectl -n apps set env deploy/shop-backend INJECT_LATENCY_MS=400

rem Code, not clicks
kubectl -n grafana delete pod -l app.kubernetes.io/name=grafana
kubectl -n grafana wait --for=condition=Ready pod -l app.kubernetes.io/name=grafana --timeout=600s
```
