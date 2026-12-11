# Day 21 tutorial: is my app up and OK? Health endpoints, probes and Gatus

A step-by-step walkthrough you can do from zero. Every file is explained, and every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md). My own app for Exercise 1 is in
[`ex1-greeter-api/`](ex1-greeter-api/).

## Purpose

Everything so far watched the system **from the inside**: the app reports its own logs and spans,
the cluster reports its own metrics. But if the whole pipeline dies, inside-out monitoring goes quiet
exactly when you need it. Today adds the two outside views every production service has. First,
**health endpoints and Kubernetes probes**: `/healthz` (am I alive?), `/readyz` (can I take traffic?),
`/version` (which build is this?), wired to startup, liveness and readiness probes so Kubernetes
restarts a stuck pod and stops sending traffic to a pod that isn't ready. Second, **Gatus**: a
status page that calls your endpoints from outside on a schedule, checks the answers (status code,
body, response time, DNS, TCP), and sends failures to **Keep** (Day 20) as alerts. Afterwards you can
explain the three probes and their failure modes, write Gatus checks with conditions, tune them against
flapping, and follow an outside-in failure all the way into a Keep incident.

What you'll be able to do:

- implement `/healthz`, `/readyz` and `/version` correctly (what each may and may not check) and test them
- configure startup, liveness and readiness probes and predict what each does when it fails
- deploy Gatus as code (ConfigMap from a file, secret from a Secret) and read its UI and logs
- write endpoint conditions: `[STATUS]`, `[BODY].field`, `[RESPONSE_TIME]`, `[CONNECTED]`, `[DNS_RCODE]`
- send Gatus alerts to Keep and correlate them with the ClickHouse alerts
- tune `failure-threshold`, `success-threshold` and `interval` against flapping

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8 GB, 4 CPUs), kind cluster
`kind-ai-ops-training`. **Honest status:** the cluster was shared with other work today, so Gatus and
the 1.2 apps were **not deployed**. What I checked: the three apps' sources already have `/healthz`,
`/readyz` and `/version` (read in the course repo); the cluster facts the config relies on (read-only
`kubectl get`): kube-dns is `10.96.0.10`, Traefik's Service is `traefik` in namespace `traefik` on
port 80, the apps run `hello-py-app:1.1`, `hello-java-app:1.1`, `hello-go-api:1.0` today, and there is
**no `data` namespace** (so the `postgres-port` check will be red). My Exercise 1 app's tests ran:
**6 passed**. A local rehearsal of Gatus in Docker was **not** done (the machine was out of memory).
Everything else is marked **expected (not run)**.

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 2.5 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The health endpoints and their tests](#step-1-endpoints)
  - [Step 2. Build the 1.2 images](#step-2-images)
  - [Step 3. The probes](#step-3-probes)
  - [Step 4. See the probes work (and fail)](#step-4-probe-failures)
  - [Step 5. Gatus: the manifests](#step-5-gatus-manifests)
  - [Step 6. Gatus: the configuration](#step-6-gatus-config)
  - [Step 7. Deploy Gatus and read it](#step-7-deploy-gatus)
  - [Step 8. A failure, outside in, into Keep](#step-8-into-keep)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- The cluster with Traefik (Day 7), the hello apps in `apps` (Day 7), and the shop (Day 17).
- **Keep from Day 20** running, with the Secret `keep-auth` (Gatus needs its `KEEP_GATUS_API_KEY`).
  Without Keep, Gatus still works; only the alerting part (Step 8) does nothing.
- ClickHouse (Day 17) for the `clickhouse` check.
- The app sources: `day-02-docker-basics/python-hello`, `day-04-data-services-and-appwrite/java-app`,
  `day-07-traefik-ingress/go-api`.

## A1. Memory

Today is light: Gatus asks for **48 Mi** (limit 192 Mi); the 1.2 apps **replace** the 1.1/1.0 ones.
The image builds (Java especially) use Docker memory while they run. If Day 20's Keep is up, you're
near the top of the 8 GB: before building,

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0
kubectl -n grafana scale deploy/grafana --replicas=0          # if not needed today
kubectl -n loadgen scale deploy/k6-loop --replicas=0          # Day 19's loop, if you don't need the alerts fed
docker stats --no-stream
```

## A2. PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `python3 -m venv .venv && source .venv/bin/activate` → `python -m venv .venv; .\.venv\Scripts\Activate.ps1` | Windows paths and no `&&` in PS 5.1 |
| 2 | `curl.exe`, not `curl` | alias for `Invoke-WebRequest` |
| 3 | Gatus's API from PowerShell: `Invoke-RestMethod http://127.0.0.1:8080/api/...` + `-Headers @{ Host = 'status.localhost' }` | no `*.localhost` for cmdlets |
| 4 | Decode the Keep key: `[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(...))` | no `base64 -d` |
| 5 | Change one value in a YAML file on the fly: `(Get-Content f -Raw) -replace 'old','new' \| kubectl apply -f -` | instead of `sed` or JSON patches |

---

# Part B: The ideas

## B1. Three endpoints, three questions

| Endpoint | Question | May check | Must NOT check |
|---|---|---|---|
| `/healthz` (liveness) | is the **process** alive and not stuck? | nothing beyond "I can answer" | dependencies (DB, other services): if they're down, restarting **this** pod fixes nothing, and every pod restarts at once |
| `/readyz` (readiness) | can this pod serve a request **right now**? | its critical dependencies (DB connection), warm-up done, not shutting down | slow external things with long timeouts |
| `/version` | which build is running? | `APP_VERSION`, `GIT_SHA` from the environment | secrets |

## B2. Three probes

| Probe | Kubernetes asks | On failure | Typical settings here |
|---|---|---|---|
| **startup** | "has it finished starting?" | keeps waiting up to `failureThreshold × periodSeconds`, then restarts; liveness/readiness don't run until it passes | `/healthz`, every 2 s, 30 tries = 60 s |
| **liveness** | "is it still alive?" | **restarts** the container | `/healthz`, every 10 s, timeout 2 s, 3 failures |
| **readiness** | "should it get traffic?" | **removes** the pod from the Service endpoints (no restart); adds it back when it passes | `/readyz`, every 5 s, 2 failures |

Why startup exists: a slow-starting app (Java) would be killed by liveness before it's up; the
startup probe gives it time once, then liveness can be strict.

## B3. Inside-out vs outside-in

| | Inside-out (Days 17–20) | Outside-in (Gatus, today) |
|---|---|---|
| Who reports | the app / cluster about itself | a separate checker calling the app like a user |
| Sees | why (traces, logs, metrics) | **whether** it works, from where users stand |
| Goes blind when | the telemetry pipeline breaks | the checker itself breaks (so keep it simple) |

They complement each other; together they catch "the app is down" **and** "monitoring is down".

---

# Part C: The walkthrough

## Step 1. The health endpoints and their tests

The course apps already implement all three. Python (`day-02-docker-basics/python-hello/api.py`):

```python
@app.get("/healthz")
def healthz():
    return jsonify(status="ok")                    # liveness: no dependency checks on purpose

@app.get("/readyz")
def readyz():
    if not _use_db():                              # PGHOST not set: no database to check
        return jsonify(status="ready", database="not configured")
    try:
        conn = _connect(); ... cur.execute("SELECT 1") ...   # can I really reach Postgres?
    except Exception:                              # any failure = not ready; never leak details
        return jsonify(status="not ready", database="unavailable"), 503
    return jsonify(status="ready", database="ok")

@app.get("/version")
def version():
    return jsonify(service="hello-py", version=os.environ.get("APP_VERSION", "dev"),
                   commit=os.environ.get("GIT_SHA", "unknown"))
```

Go (`day-07-traefik-ingress/go-api/main.go`): `/healthz` → `{"status":"ok"}`, `/readyz` →
`{"status":"ready"}` (no dependencies), `/version` → `{"service":"hello-go","version":...,"commit":...}`.
Java (`Api.java`): the same three, `/readyz` returns 503 when `PGHOST` is set and the DB is unreachable.

Run the Python tests (the course's expected result is `13 passed`):

```powershell
cd day-02-docker-basics\python-hello
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements-dev.txt
pytest -q
deactivate
cd C:\Workspace\aiops-training
```

| Bash | PowerShell | Why |
|---|---|---|
| `python3 -m venv .venv && source .venv/bin/activate` | `python -m venv .venv` then `.\.venv\Scripts\Activate.ps1` | Windows venvs put scripts in `Scripts\`, and activation is a `.ps1` (needs the execution policy from Day 10) |

The tests that matter today: `test_readyz_fails_when_database_unreachable` sets `PGHOST=127.0.0.1`,
`PGPORT=1` and asserts **503 + "not ready"**, and `test_version_reports_build` checks the version
JSON. A **failing readiness test** is the important one: it proves the endpoint can say "no".

## Step 2. Build the 1.2 images

```powershell
docker build -f day-02-docker-basics\python-hello\Dockerfile.app -t hello-py-app:1.2 day-02-docker-basics\python-hello
docker build -t hello-java-app:1.2 day-04-data-services-and-appwrite\java-app
docker build -t hello-go-api:1.1 day-07-traefik-ingress\go-api
kind load docker-image hello-py-app:1.2 hello-java-app:1.2 hello-go-api:1.1 --name ai-ops-training
```

| Piece | Meaning |
|---|---|
| `-f FILE` | which Dockerfile (python-hello has two; `Dockerfile.app` runs the API with gunicorn) |
| last argument | the build context (the folder sent to Docker) |
| `kind load docker-image A B C` | several images in one go |

The Java build compiles with Maven inside Docker: a few minutes and ~1–2 GB of memory while it runs.

## Step 3. The probes

File: `day-21-is-my-app-up-gatus/gatus/apps-v2.yaml` (one of the three Deployments; the others are the same pattern):

```yaml
kind: Deployment
metadata: {name: hello-py, namespace: apps, labels: {app: hello-py}}
spec:
  replicas: 1
  template:
    spec:
      containers:
        - name: hello-py
          image: hello-py-app:1.2
          imagePullPolicy: IfNotPresent
          env: [{name: APP_VERSION, value: "1.2"}]       # what /version reports; Gatus asserts it
          ports: [{containerPort: 8080}]
          startupProbe:   {httpGet: {path: /healthz, port: 8080}, periodSeconds: 2, failureThreshold: 30}
          livenessProbe:  {httpGet: {path: /healthz, port: 8080}, periodSeconds: 10, timeoutSeconds: 2, failureThreshold: 3}
          readinessProbe: {httpGet: {path: /readyz,  port: 8080}, periodSeconds: 5,  timeoutSeconds: 2, failureThreshold: 2}
---
kind: Service
metadata: {name: hello-py, namespace: apps}
spec:
  selector: {app: hello-py}
  ports: [{name: http, port: 80, targetPort: 8080}]   # in-cluster: http://hello-py.apps/healthz
```

| Field | Meaning |
|---|---|
| `httpGet: {path, port}` | the kubelet calls this URL; 200–399 = success |
| `periodSeconds` | how often |
| `timeoutSeconds` | how long one call may take (default 1 s) |
| `failureThreshold` | how many failures **in a row** before acting |
| hello-java's `command: ["java", "-cp", "/app/app.jar", "com.example.Api"]` | start the REST API class explicitly, whatever the jar's default entry point is |

Time to act, worked out: liveness restarts after `3 × 10 s` ≈ 30 s of failures; readiness removes
the pod after `2 × 5 s` ≈ 10 s; startup allows `30 × 2 s` = 60 s to come up.

```powershell
kubectl apply -f day-21-is-my-app-up-gatus\gatus\apps-v2.yaml
kubectl -n apps rollout status deploy/hello-py
kubectl -n apps rollout status deploy/hello-java
kubectl -n apps rollout status deploy/hello-go
curl.exe -s http://hello-py.localhost:8080/version
#  {"commit":"unknown","service":"hello-py","version":"1.2"}       ← expected (not run)
```

(`apps-v2.yaml` also contains `kind: Namespace apps`: harmless on apply, but **don't** `kubectl
delete -f` it, or the whole namespace goes.)

## Step 4. See the probes work (and fail)

**Readiness failing**: give hello-py a database that doesn't exist; `/readyz` turns 503, the pod
becomes `0/1` but is **not** restarted:

```powershell
kubectl -n apps set env deploy/hello-py PGHOST=no-such-db.apps PGCONNECT_TIMEOUT=1
kubectl -n apps get pods -l app=hello-py -w          # new pod: Running but READY 0/1; Ctrl+C
kubectl -n apps describe pod -l app=hello-py | Select-String 'Readiness probe failed'
#  Warning  Unhealthy  ...  Readiness probe failed: HTTP probe failed with statuscode: 503     ← expected
kubectl -n apps get endpointslices -l kubernetes.io/service-name=hello-py
#  ENDPOINTS empty / not ready: the Service sends no traffic to it
```

Note the rollout: the new pod never becomes ready, so the **old pod keeps serving** (a rolling
update waits). Readiness protected users from a bad change. Undo it:

```powershell
kubectl -n apps set env deploy/hello-py PGHOST- PGCONNECT_TIMEOUT-     # NAME- removes the variable
```

**Liveness failing**: point the liveness probe at a path that doesn't exist; the kubelet restarts
the container every ~30 s:

```powershell
(Get-Content day-21-is-my-app-up-gatus\gatus\apps-v2.yaml -Raw) -replace 'livenessProbe: \{httpGet: \{path: /healthz', 'livenessProbe: {httpGet: {path: /nope' |
  kubectl apply -f -
kubectl -n apps get pods -w                          # RESTARTS climbing on all three; Ctrl+C
kubectl -n apps describe pod -l app=hello-go | Select-String 'Liveness probe failed|Killing'
#  Liveness probe failed: HTTP probe failed with statuscode: 404
#  Container hello-go failed liveness probe, will be restarted
kubectl apply -f day-21-is-my-app-up-gatus\gatus\apps-v2.yaml      # back to the real file
```

`-replace` takes a regex: `\{` is a literal `{`. The modified YAML goes to `kubectl apply` on stdin;
the course file isn't changed.

## Step 5. Gatus: the manifests

File: `day-21-is-my-app-up-gatus/gatus/gatus.yaml`

```yaml
kind: Namespace
metadata: {name: gatus}
---
kind: Deployment
metadata: {name: gatus, namespace: gatus}
spec:
  template:
    spec:
      securityContext: {runAsNonRoot: true, runAsUser: 65532, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: gatus
          image: ghcr.io/twin/gatus:v5.38.0
          ports: [{name: http, containerPort: 8080}]
          env:
            - {name: GATUS_CONFIG_PATH, value: /config}   # a DIRECTORY: Gatus reads every .yaml in it
            - name: KEEP_API_KEY                           # substituted into ${KEEP_API_KEY} in the config
              valueFrom: {secretKeyRef: {name: gatus-keep, key: KEEP_API_KEY}}
          volumeMounts:
            - {name: config, mountPath: /config, readOnly: true}   # the whole ConfigMap as a folder
          readinessProbe: {tcpSocket: {port: http}, periodSeconds: 10}     # "port open" (no guessed health path)
          livenessProbe: {tcpSocket: {port: http}, periodSeconds: 20, failureThreshold: 3}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          resources: {requests: {cpu: 20m, memory: 48Mi}, limits: {memory: 192Mi}}
      volumes:
        - name: config
          configMap: {name: gatus-config}
# + Service gatus (80 → http) + Ingress status.localhost → http://status.localhost:8080
```

Why a directory mount: a ConfigMap mounted as a folder is updated **in place** by the kubelet (within
about a minute) when the ConfigMap changes, and Gatus reloads changed config. A single file mounted
with `subPath` is **never** updated. The hardening (`runAsNonRoot`, read-only root filesystem, no
capabilities) is free here because Gatus with memory storage writes nothing.

File: `day-21-is-my-app-up-gatus/gatus/kustomization.yaml`: namespace `gatus`, resources
`gatus.yaml`, and `configMapGenerator` building `gatus-config` from `config/config.yaml`
(`disableNameSuffixHash: true`, so the name is stable and the Deployment finds it).

## Step 6. Gatus: the configuration

File: `day-21-is-my-app-up-gatus/gatus/config/config.yaml`, in pieces.

```yaml
web:
  port: 8080
storage:
  type: memory                     # results vanish on restart; sqlite/postgres on a volume for history
  maximum-number-of-results: 200
  maximum-number-of-events: 50
metrics: true                      # also expose Prometheus metrics on /metrics
ui:
  title: "ai-ops-training status"
  header: "Is my app up and OK?"
```

**Alerting to Keep**, the only notifier (Day 20):

```yaml
alerting:
  custom:                                   # a generic HTTP call
    url: "http://keep-backend.keep:8080/alerts/event"    # Keep's ingestion endpoint, in-cluster (no /v2)
    method: "POST"
    headers:
      Content-Type: "application/json"
      X-API-KEY: "${KEEP_API_KEY}"          # from the env var (the Secret), never in this file
    body: |                                 # [PLACEHOLDERS] are filled by Gatus
      {
        "name": "[ENDPOINT_NAME] failed an outside-in check",
        "status": "[ALERT_TRIGGERED_OR_RESOLVED]",
        "severity": "critical",
        "source": ["gatus"],
        "service": "[ENDPOINT_NAME]",
        "description": "[ALERT_DESCRIPTION] ([ENDPOINT_GROUP], [ENDPOINT_URL])",
        "labels": {"service": "[ENDPOINT_NAME]", "group": "[ENDPOINT_GROUP]", "team": "shop"}
      }
    placeholders:
      ALERT_TRIGGERED_OR_RESOLVED:          # rename Gatus's words to Keep's
        TRIGGERED: "firing"
        RESOLVED: "resolved"
    default-alert:                          # used by every "alerts: - type: custom"
      failure-threshold: 3                  # 3 failed checks IN A ROW before the alert triggers
      success-threshold: 2                  # 2 good checks in a row before it resolves
      send-on-resolved: true
      description: "health check failed"
```

**Endpoints** (each is probed on its `interval`; all its `conditions` must hold):

| Name | Group | URL | Conditions | Alert |
|---|---|---|---|---|
| `hello-py` | apps | `http://hello-py.apps/healthz` | `[STATUS] == 200`, `[BODY].status == ok`, `[RESPONSE_TIME] < 300` | yes |
| `hello-py-ready` | apps | `.../readyz` | 200, `[BODY].status == ready` | no |
| `hello-py-version` | apps | `.../version`, every 1m | 200, `[BODY].service == hello-py`, `[BODY].version == 1.2` | no |
| `hello-java`, `hello-go` | apps | `http://hello-java.apps/healthz` ... | 200, `ok`, < 500 / < 300 ms | yes |
| `hello-py-via-traefik` | edge | `http://traefik.traefik/healthz` with header `Host: hello-py.localhost` | 200, `ok` | yes |
| `shop-frontend` | shop | `http://shop-frontend.apps/checkout` | 200, `< 1000` ms | yes |
| `shop-backend` | shop | `.../healthz` | 200 | no |
| `postgres-port` | platform | `tcp://postgres.data:5432` | `[CONNECTED] == true` | no |
| `keep` | platform | `http://keep-frontend.keep:3000/` | `[STATUS] == any(200, 307)` | no |
| `clickhouse` | platform | `http://clickhouse.observability:8123/ping` | 200, `[BODY] == pat(Ok*)` | no |
| `cluster-dns` | platform | `10.96.0.10` with `dns: {query-name: hello-py.apps.svc.cluster.local, query-type: A}` | `[DNS_RCODE] == NOERROR` | no |

Condition syntax:

| Placeholder | Meaning |
|---|---|
| `[STATUS]` | HTTP status code |
| `[BODY].status` | a JSON field of the response (JSONPath-like); `[BODY]` alone = the whole body |
| `[RESPONSE_TIME]` | milliseconds |
| `any(200, 307)` | one of these values (Keep's UI may redirect: 307) |
| `pat(Ok*)` | a wildcard pattern (ClickHouse's `/ping` answers `Ok.` plus a newline) |
| `[CONNECTED]` | TCP/ICMP: could it connect? |
| `[DNS_RCODE]` | the DNS answer code (`NOERROR`, `NXDOMAIN`, ...) |

Two things I checked against this cluster: kube-dns really is `10.96.0.10`
(`kubectl -n kube-system get svc kube-dns`), and Traefik's Service is `traefik` in namespace
`traefik` on port 80 (`kubectl -n traefik get svc`), so the `edge` check goes through the real front
door from inside. And one that will fail: there's **no `data` namespace** on my cluster today (no
Postgres running), so `postgres-port` is red. That's fine (no alert on it): delete
it from a copy of the config if it bothers you.

The `shop-frontend` endpoint's **name equals** the `service` label of Day 20's ClickHouse alerts. That
is deliberate: Keep can correlate "Gatus says shop-frontend fails" with "ClickHouse says
shop-frontend's error rate is high" into **one incident** (Exercise 5).

## Step 7. Deploy Gatus and read it

The Secret first: Gatus uses the **webhook** key that Day 20's script created.

```powershell
$GATUS_KEY = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n keep get secret keep-auth -o jsonpath='{.data.KEEP_GATUS_API_KEY}')))
kubectl create namespace gatus --dry-run=client -o yaml | kubectl apply -f -
kubectl -n gatus create secret generic gatus-keep --from-literal=KEEP_API_KEY=$GATUS_KEY
Remove-Variable GATUS_KEY

kubectl apply -k day-21-is-my-app-up-gatus\gatus
kubectl -n gatus rollout status deploy/gatus
```

Expected (the course's output):

```
namespace/gatus unchanged
configmap/gatus-config created
service/gatus created
deployment.apps/gatus created
ingress.networking.k8s.io/gatus created
deployment "gatus" successfully rolled out
```

Open <http://status.localhost:8080>: groups apps, edge, shop, platform, a coloured bar per endpoint
(green/red per check), response times. From PowerShell:

```powershell
$GS = (Invoke-RestMethod http://127.0.0.1:8080/api/v1/endpoints/statuses -Headers @{ Host = 'status.localhost' })
$GS | ForEach-Object {
  $last = $_.results[-1]
  "{0,-22} {1,-8} success={2,-5} {3,5} ms" -f $_.name, $_.group, $last.success, [int]($last.duration / 1e6)
}
#  hello-py               apps     success=True     4 ms
#  postgres-port          platform success=False    ...        ← expected (no Postgres)
```

| Piece | Meaning |
|---|---|
| `/api/v1/endpoints/statuses` | Gatus's JSON API: every endpoint with its recent results |
| `$_.results[-1]` | the last result (`-1` = last element in PowerShell) |
| `"{0,-22} ..." -f ...` | `-22` = left-align in 22 characters: a quick table |
| `$last.duration / 1e6` | the duration is in **nanoseconds** (Go's `time.Duration`) |

(The API's field names are Gatus's; I didn't call it today. The UI shows the same.) The log:

```powershell
kubectl -n gatus logs deploy/gatus --tail=20
#  expected: one line per check, with the group, endpoint name, success=true/false, errors and duration
```

**Changing the config** (Exercises 2, 3, 6): edit a copy, apply, wait for the reload:

```powershell
Copy-Item -Recurse day-21-is-my-app-up-gatus\gatus heyjobs-labs\day21\gatus
notepad heyjobs-labs\day21\gatus\config\config.yaml
kubectl apply -k heyjobs-labs\day21\gatus
kubectl -n gatus logs deploy/gatus -f          # within ~1 min: the kubelet updates the folder, Gatus reloads; Ctrl+C
```

If it doesn't pick it up, `kubectl -n gatus rollout restart deploy/gatus` (memory storage: history
resets).

## Step 8. A failure, outside in, into Keep

```powershell
kubectl -n apps scale deploy/hello-go --replicas=0
```

Expected (not run), in order:

1. Within 30 s, the `hello-go` check fails (connection refused / no endpoints): red in the UI, a
   `success=false` line in the log.
2. After **3 failures in a row** (`failure-threshold: 3` × 30 s ≈ 1.5 minutes), Gatus POSTs the
   `firing` body to Keep. Keep shows **"hello-go failed an outside-in check"**, severity critical,
   source gatus. Because it's critical, Day 20's workflow 20 emails the on-call (Mailpit) and posts to
   the echo sink.
3. Bring it back: `kubectl -n apps scale deploy/hello-go --replicas=1`. After **2 good checks**
   (`success-threshold: 2`, ≈ 1 minute), Gatus sends `resolved`, Keep resolves the alert, another
   email.

Check Keep received it, from the Keep side:

```powershell
kubectl -n keep logs deploy/keep-backend --tail=100 | Select-String -Pattern 'gatus|alerts/event'
```

If nothing arrives: the API key (Exercise 7), the URL (`keep-backend.keep:8080`), or Keep itself.

---

# Part D: Clean up

```powershell
kubectl -n apps scale deploy/hello-go --replicas=1                   # if you left it at 0
kubectl -n apps set env deploy/hello-py PGHOST- PGCONNECT_TIMEOUT-   # if you left the readiness break
kubectl delete ns gatus                                              # Gatus and its Secret
```

The apps stay on 1.2 (`apps-v2.yaml`); that's the new baseline. Bring back what you scaled down in
Part A when you need it. Days 17–21 together are heavy: when you're done with the series, the order to
remove is Gatus → Keep (Day 20 Part D, including the PV) → Grafana → collectors → ClickHouse.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `.venv\Scripts\Activate.ps1 cannot be loaded` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| pods `ErrImageNeverPull` / `ImagePullBackOff` for `:1.2` | images not loaded into kind | `kind load docker-image ... --name ai-ops-training` |
| hello-java restarts during start | startup probe too short for the JVM on a busy laptop | raise `failureThreshold` of the startupProbe |
| pod `0/1 Running`, never ready | `/readyz` returns 503 (DB set but unreachable) | `kubectl -n apps describe pod`; remove `PGHOST` or fix the DB |
| Gatus pod `CreateContainerConfigError` | Secret `gatus-keep` missing | create it (Step 7) |
| Gatus pod crashes at start, log mentions config | invalid YAML or condition in `config.yaml` | `kubectl -n gatus logs deploy/gatus --previous`; fix the copy, apply |
| config change not picked up | kubelet sync delay (~1 min), or a `subPath` mount | wait; or `rollout restart deploy/gatus` |
| every `*.apps` check fails with DNS errors | Gatus not in the cluster / wrong namespace in the URL | names are `<service>.<namespace>` |
| `hello-py-via-traefik` 404 | wrong `Host` header or the Ingress host doesn't exist | `kubectl -n apps get ingress` |
| `cluster-dns` fails | kube-dns has another IP in your cluster | `kubectl -n kube-system get svc kube-dns`, change the URL |
| `postgres-port` red | there's no `data` namespace / Postgres | expected here; remove it from your copy |
| no alert in Keep although Gatus shows red | < 3 failures in a row yet; endpoint has no `alerts:`; wrong API key (401); Keep down | wait; check the endpoint; Gatus log (Exercise 7) |
| alert flaps firing/resolved | response time near the threshold | Exercise 6: thresholds, interval, condition |
| `Invoke-RestMethod`: remote name could not be resolved | `status.localhost` from a cmdlet | `http://127.0.0.1:8080` + `Host` header |

---

# Part F: Cheat sheet

```powershell
# Images + apps with probes
docker build -f day-02-docker-basics\python-hello\Dockerfile.app -t hello-py-app:1.2 day-02-docker-basics\python-hello
docker build -t hello-java-app:1.2 day-04-data-services-and-appwrite\java-app
docker build -t hello-go-api:1.1 day-07-traefik-ingress\go-api
kind load docker-image hello-py-app:1.2 hello-java-app:1.2 hello-go-api:1.1 --name ai-ops-training
kubectl apply -f day-21-is-my-app-up-gatus\gatus\apps-v2.yaml
# Probe evidence
kubectl -n apps describe pod -l app=hello-py | Select-String 'probe failed|Killing'
kubectl -n apps get endpointslices -l kubernetes.io/service-name=hello-py
# Gatus
$k = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n keep get secret keep-auth -o jsonpath='{.data.KEEP_GATUS_API_KEY}')))
kubectl -n gatus create secret generic gatus-keep --from-literal=KEEP_API_KEY=$k
kubectl apply -k day-21-is-my-app-up-gatus\gatus
kubectl -n gatus logs deploy/gatus --tail=20
(Invoke-RestMethod http://127.0.0.1:8080/api/v1/endpoints/statuses -Headers @{ Host = 'status.localhost' }) | Select-Object name, group
# Failure drill
kubectl -n apps scale deploy/hello-go --replicas=0      # then =1
```
