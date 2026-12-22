# Day 21 tutorial: is my app up and OK? Health endpoints, probes and Gatus

A step-by-step walkthrough you can do from zero. Every file is explained, and every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md)
(still written for PowerShell). My reference notes are in [`LEARNING.md`](LEARNING.md). My own app for
Exercise 1 is in [`ex1-greeter-api/`](ex1-greeter-api/).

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
flapping, and follow an outside-in failure all the way into a Keep alert and an email.

What you'll be able to do:

- implement `/healthz`, `/readyz` and `/version` correctly (what each may and may not check) and test them
- configure startup, liveness and readiness probes and predict what each does when it fails
- deploy Gatus as code (ConfigMap from a file, secret from a Secret) and read its UI, API and logs
- write endpoint conditions: `[STATUS]`, `[BODY].field`, `[RESPONSE_TIME]`, `[CONNECTED]`, `[DNS_RCODE]`
- send Gatus alerts to Keep and follow them to the on-call's mailbox
- tune `failure-threshold`, `success-threshold` and `interval` against flapping

**All commands are for the Windows Command Prompt (`cmd.exe`).** No PowerShell, no Git Bash. Open
it with **Start → type `cmd` → Command Prompt**. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Checked on 2026-12-21** on Windows 10 + Docker Desktop (WSL limit 6 GB, 3 CPUs), kind cluster
`kind-ai-ops-training` (node `kindest/node:v1.37.0`), in `cmd.exe`, with Day 20's Keep running.
**Run for real, outputs below are real:** Steps 1–8 and Part D: the tests (13 passed, and 6 for my
Exercise 1 app), the three images, the probes and both probe drills, Gatus `v5.38.0` with its API,
log and hot reload, and an outside-in failure that went Gatus → Keep → email (firing, escalated,
resolved). **Not run:** correlating a Gatus alert with a ClickHouse alert into one incident
(Exercise 5: correlation rules are made in Keep's web UI).

**Three problems in the course files, found and fixed (fixed copy in [`gatus\`](gatus/)):**

1. **The `keep` check was always red**: Keep's UI answers `307` → `http://keep.localhost:8080/signin`,
   Gatus follows the redirect, and `keep.localhost` only exists on your PC, not in the cluster
   (`no such host`). Fixed with `client: {ignore-redirect: true}` (Step 6).
2. **Gatus alerts reached Keep, but nobody got an email**: Day 20's workflow 20 puts
   `{{ alert.labels.runbook }}` into every message, Gatus's alerts had no `runbook` label, and Keep
   fails the whole action on a missing key. Fixed: the alert body now carries a runbook label
   pointing at [`runbooks\outside-in-check.md`](runbooks/outside-in-check.md) (Step 8).
3. **The liveness drill never failed on hello-go or hello-java**: their apps have a **catch-all**
   route (`/` answers every path with 200), so `/nope` is "healthy". Only hello-py answers 404 (Step 4).

The course's PowerShell one-liners (base64 decode, `-replace` into `kubectl apply`, `Select-String`,
`Invoke-RestMethod`) are replaced by [`cmd\new-gatus-secret.cmd`](cmd/new-gatus-secret.cmd),
`kubectl patch`, `findstr` and `curl.exe | jq`.

**Time:** about 2.5 hours (the image loads into kind took me 18 minutes). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The health endpoints and their tests](#step-1-the-health-endpoints-and-their-tests)
  - [Step 2. Build the 1.2 images](#step-2-build-the-12-images)
  - [Step 3. The probes](#step-3-the-probes)
  - [Step 4. See the probes work (and fail)](#step-4-see-the-probes-work-and-fail)
  - [Step 5. Gatus: the manifests](#step-5-gatus-the-manifests)
  - [Step 6. Gatus: the configuration](#step-6-gatus-the-configuration)
  - [Step 7. Deploy Gatus and read it](#step-7-deploy-gatus-and-read-it)
  - [Step 8. A failure, outside in, into Keep](#step-8-a-failure-outside-in-into-keep)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- The cluster with Traefik (Day 7), the hello apps in `apps` (Day 7), and the shop (Day 17).
- **Keep from Day 20** running, with the Secret `keep-auth` (Gatus needs its `KEEP_GATUS_API_KEY`).
  Without Keep, Gatus still works; only the alerting part (Step 8) does nothing.
- ClickHouse (Day 17) for the `clickhouse` check.
- The app sources: `day-02-docker-basics\python-hello`, `day-04-data-services-and-appwrite\java-app`,
  `day-07-traefik-ingress\go-api`.
- `kubectl`, `kind`, `docker`, `jq`, `curl.exe` (built into Windows 10), `python` (on Windows the
  command is `python`, **not** `python3`). Check: `where kubectl kind docker jq curl python`.

## A1. After a restart of Docker Desktop

If Docker Desktop was stopped (a reboot, for example), **every** pod starts again at once, and on 3
CPUs that takes a while: on my laptop `kubectl` timed out for about 10 minutes and the
controller-manager and scheduler crash-looped (load average ~20) before everything settled.
Wait until this shows nothing (or only pods that are still counting up):

```bat
kubectl get pods -A | findstr /v "Running Completed"
```

**OpenBao (Day 16) runs in `-dev` mode**: its secrets are in memory, so they're **gone** after a
Docker restart. Day 21 doesn't use them; Day 16 tells you how to put them back.

## A2. Memory and CPU

Today is light: Gatus asks for **48 Mi** (limit 192 Mi); the 1.2 apps **replace** the 1.1/1.0 ones.
The image builds use Docker's CPU and memory while they run, the Java one most (Maven inside Docker).
The workloads Days 17–20 don't need should already be at 0 (Day 20, A1). Stop the k6 loop while you
build, and start it again afterwards:

```bat
kubectl -n loadgen scale deploy/k6-loop --replicas=0
docker stats --no-stream
```

Leave **OpenBao** running (see A1), and leave Keep running: Step 8 uses it.

## A3. Helpers and files in `heyjobs-labs\day21`

Put the helpers on `PATH` **once per Command Prompt window**:

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day20\cmd;C:\Workspace\aiops-training\heyjobs-labs\day21\cmd
```

| File | What it does |
|---|---|
| [`cmd\new-gatus-secret.cmd`](cmd/new-gatus-secret.cmd) | creates the Secret `gatus/gatus-keep` from Day 20's Gatus key. **Prints no secret** |
| `..\day20\cmd\keep-api.cmd` | Day 20's helper: calls Keep's API with the admin key (Step 8) |
| [`gatus\`](gatus/) | the course's `gatus\` folder with the two fixes (without `apps-v2.yaml`, which stays the course's) |
| [`runbooks\outside-in-check.md`](runbooks/outside-in-check.md) | the runbook the Gatus alerts link to |
| [`ex1-greeter-api\`](ex1-greeter-api/) | my Exercise 1 app with the three endpoints and their tests |

## A4. cmd rules for this day

| # | Bash / PowerShell | cmd | Why |
|---|---|---|---|
| 1 | `source .venv/bin/activate` / `.\.venv\Scripts\Activate.ps1` | `.venv\Scripts\activate.bat` | cmd runs the `.bat` version; no execution policy involved |
| 2 | `curl` (PowerShell: alias of `Invoke-WebRequest`) | `curl.exe` | the real curl; it resolves `*.localhost` to `127.0.0.1` itself |
| 3 | `base64 -d` / `[Convert]::FromBase64String` | `kubectl ... -o go-template="{{.data.KEY \| base64decode}}"` inside a `.cmd` helper | kubectl decodes it; the helper keeps the value out of your screen and history |
| 4 | `sed` / `-replace` piped to `kubectl apply -f -` | `kubectl patch --type=json -p "[{\"op\":\"replace\",...}]"` | changes one field of the live object; in a kubectl argument `\"` is a `"` (Day 20) |
| 5 | `grep` / `Select-String` | `findstr /c:"exact text"` or `findstr /i "word1 word2"` | `/c:` = one phrase; without it, spaces separate alternatives |
| 6 | `jq '.[] \| ...'` | `jq ".[] \| ..."` with `""text""` for a string inside | cmd only knows double quotes; `""` is a `"` inside them (Day 20) |
| 7 | `sleep 60` | `ping -n 61 127.0.0.1 >nul` (or `timeout /t 60`) | waits ~60 s; `timeout` refuses to run when input is redirected, `ping` always works |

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
startup probe gives it time once, then liveness can be strict. (On my busy laptop, 60 s wasn't
always enough even for Python: Step 3.)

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

The course apps already implement all three. Python (`day-02-docker-basics\python-hello\api.py`):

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

Go (`day-07-traefik-ingress\go-api\main.go`): `/healthz` → `{"status":"ok"}`, `/readyz` →
`{"status":"ready"}` (no dependencies), `/version` → `{"service":"hello-go","version":...,"commit":...}`.
Java (`Api.java`): the same three, `/readyz` returns 503 when `PGHOST` is set and the DB is unreachable.
Both also have a handler for `/` that answers **every** other path with 200 (remember this for Step 4).

Run the Python tests:

```bat
cd day-02-docker-basics\python-hello
python -m venv .venv
.venv\Scripts\activate.bat
pip install -r requirements-dev.txt
pytest -q
deactivate
rmdir /s /q .venv
cd /d C:\Workspace\aiops-training
```

What I got:

```
.............                                                            [100%]
13 passed in 12.50s
```

| Command | Meaning |
|---|---|
| `python -m venv .venv` | a private Python in the folder `.venv`, so the packages don't land in your system Python |
| `.venv\Scripts\activate.bat` | switch this window to it: the prompt starts with `(.venv)`. Windows venvs put their scripts in `Scripts\`, not `bin/` |
| `deactivate` | back to the normal Python |
| `rmdir /s /q .venv` | delete the venv again (`/s` with everything inside, `/q` without asking). Optional; it keeps the course folder clean |

The tests that matter today: `test_readyz_fails_when_database_unreachable` sets `PGHOST=127.0.0.1`,
`PGPORT=1` and asserts **503 + "not ready"**, and `test_version_reports_build` checks the version
JSON. A **failing readiness test** is the important one: it proves the endpoint can say "no".

My Exercise 1 app has its own tests, same way:

```bat
cd heyjobs-labs\day21\ex1-greeter-api
python -m venv .venv
.venv\Scripts\activate.bat
pip install -r requirements.txt pytest
pytest -q
deactivate
rmdir /s /q .venv
cd /d C:\Workspace\aiops-training
```

```
......                                                                   [100%]
6 passed in 9.44s
```

## Step 2. Build the 1.2 images

```bat
docker build -f day-02-docker-basics\python-hello\Dockerfile.app -t hello-py-app:1.2 day-02-docker-basics\python-hello
docker build -t hello-go-api:1.1 day-07-traefik-ingress\go-api
docker build -t hello-java-app:1.2 day-04-data-services-and-appwrite\java-app
kind load docker-image hello-py-app:1.2 hello-java-app:1.2 hello-go-api:1.1 --name ai-ops-training
```

| Piece | Meaning |
|---|---|
| `-f FILE` | which Dockerfile (python-hello has two; `Dockerfile.app` runs the API with gunicorn) |
| last argument | the build context (the folder sent to Docker) |
| `kind load docker-image A B C` | copy several images into the kind node in one go (the node has its own image store) |

What I got (the end of it):

```
Image: "hello-py-app:1.2" with ID "sha256:a418d4bc..." not yet present on node "ai-ops-training-control-plane", loading...
Image: "hello-java-app:1.2" with ID "sha256:36048eb3..." not yet present on node "ai-ops-training-control-plane", loading...
Image: "hello-go-api:1.1" with ID "sha256:b3e98420..." not yet present on node "ai-ops-training-control-plane", loading...
```

The Python and Go builds came from Docker's cache in seconds (their sources hadn't changed since
earlier days); the Java one compiled with Maven for a few minutes. **The whole thing took 18
minutes**, most of it `kind load` writing the images onto the slow disk. When it's done, start k6
again: `kubectl -n loadgen scale deploy/k6-loop --replicas=1`.

## Step 3. The probes

File: `day-21-is-my-app-up-gatus\gatus\apps-v2.yaml` (one of the three Deployments; the others are the same pattern):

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
| `timeoutSeconds` | how long one call may take (default **1 s**: the startup probe here uses the default) |
| `failureThreshold` | how many failures **in a row** before acting |
| hello-java's `command: ["java", "-cp", "/app/app.jar", "com.example.Api"]` | start the REST API class explicitly, whatever the jar's default entry point is |

Time to act, worked out: liveness restarts after `3 × 10 s` ≈ 30 s of failures; readiness removes
the pod after `2 × 5 s` ≈ 10 s; startup allows `30 × 2 s` = 60 s to come up.

```bat
kubectl apply -f day-21-is-my-app-up-gatus\gatus\apps-v2.yaml
kubectl -n apps rollout status deploy/hello-py --timeout=300s
kubectl -n apps rollout status deploy/hello-java --timeout=300s
kubectl -n apps rollout status deploy/hello-go --timeout=300s
curl.exe -s http://hello-py.localhost:8080/version
curl.exe -s http://hello-java.localhost:8080/version
curl.exe -s http://hello-go.localhost:8080/version
kubectl -n apps get pods -l "app in (hello-py,hello-java,hello-go)"
```

What I got:

```
deployment.apps/hello-py configured
deployment.apps/hello-java configured
deployment.apps/hello-go configured
deployment "hello-py" successfully rolled out
deployment "hello-java" successfully rolled out
deployment "hello-go" successfully rolled out
{"commit":"unknown","service":"hello-py","version":"1.2"}
{"service":"hello-java","version":"1.2","commit":"unknown"}
{"commit":"unknown","service":"hello-go","version":"1.1"}
NAME                          READY   STATUS    RESTARTS      AGE
hello-go-6f969f9c97-dfxcg     1/1     Running   0             4m39s
hello-java-7dcb6bdc59-t9gtt   1/1     Running   0             4m40s
hello-py-ccc89b699-f46r8      1/1     Running   1 (50s ago)   4m40s
```

| Piece | Meaning |
|---|---|
| `-l "app in (a,b,c)"` | a set-based label selector: pods whose `app` label is one of these. In quotes because of the spaces and brackets |
| `--timeout=300s` | `rollout status` gives up after 5 minutes instead of waiting forever |

**Note the `1` restart on hello-py.** That's the startup probe at work, on a laptop that was busy:

```bat
kubectl -n apps get events --field-selector reason=Unhealthy
kubectl -n apps get events --field-selector reason=Killing
```

```
Startup probe failed: Get "http://10.244.0.22:8080/healthz": dial tcp 10.244.0.22:8080: connect: connection refused
Startup probe failed: Get "http://10.244.0.22:8080/healthz": context deadline exceeded (Client.Timeout exceeded while awaiting headers)
Container hello-py failed startup probe, will be restarted
```

Gunicorn wasn't listening yet (`connection refused`), then answered slower than the startup probe's
default 1 s timeout, and after 60 s the kubelet restarted it. The second start made it. On a real
cluster you'd give the startup probe more room (`failureThreshold`, `timeoutSeconds`), never the
liveness probe.

(`apps-v2.yaml` also contains `kind: Namespace apps`: harmless on apply, but **don't** `kubectl
delete -f` it, or the whole namespace goes.)

## Step 4. See the probes work (and fail)

**Readiness failing**: give hello-py a database that doesn't exist; `/readyz` turns 503, the new pod
becomes `0/1` but is **not** restarted:

```bat
kubectl -n apps set env deploy/hello-py PGHOST=no-such-db.apps PGCONNECT_TIMEOUT=1
kubectl -n apps get pods -l app=hello-py -w
```

Watch for a minute, then **Ctrl+C**. Then:

```bat
kubectl -n apps get events --field-selector reason=Unhealthy | findstr /c:"Readiness probe failed"
kubectl -n apps get endpointslices -l kubernetes.io/service-name=hello-py -o jsonpath="{range .items[*].endpoints[*]}{.addresses[0]}  ready={.conditions.ready}{'\n'}{end}"
curl.exe -s http://hello-py.localhost:8080/version
```

What I got:

```
NAME                        READY   STATUS    RESTARTS        AGE
hello-py-754f857c54-j6hkd   0/1     Running   0               59s
hello-py-ccc89b699-f46r8    1/1     Running   1 (2m42s ago)   6m32s

Readiness probe failed: HTTP probe failed with statuscode: 503

10.244.0.22  ready=true
10.244.0.24  ready=false

{"commit":"unknown","service":"hello-py","version":"1.2"}
```

| Piece | Meaning |
|---|---|
| `set env deploy/X NAME=value` | changes the pod template, so Kubernetes rolls out a new pod |
| `-w` | watch: print a new line whenever a pod changes |
| `get events --field-selector reason=Unhealthy` | only probe failures. (`describe pod -l ...` with two pods missed the readiness lines for me; the events list didn't) |
| `-o jsonpath="{range ...}...{end}"` | one line per endpoint with its `ready` flag. `{'\n'}` is a newline in jsonpath; single quotes are fine **inside** cmd's double quotes |

The plain `kubectl get endpointslices` lists **both** IPs under `ENDPOINTS`, ready or not, which
looks wrong at first sight; the `ready` flag is what the Service uses. Note the rollout: the new pod
never becomes ready, so the **old pod keeps serving** (a rolling update waits; the `curl` still
answers). Readiness protected users from a bad change. Undo it:

```bat
kubectl -n apps set env deploy/hello-py PGHOST- PGCONNECT_TIMEOUT-
kubectl -n apps rollout status deploy/hello-py --timeout=300s
```

`NAME-` removes the variable.

**Liveness failing**: point hello-py's liveness probe at a path that doesn't exist; the kubelet
restarts the container every ~30 s:

```bat
kubectl -n apps patch deploy hello-py --type=json -p "[{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/livenessProbe/httpGet/path\",\"value\":\"/nope\"}]"
kubectl -n apps get pods -l app=hello-py -w
```

Watch for about 3 minutes (RESTARTS climbing), **Ctrl+C**, then:

```bat
kubectl -n apps get events --field-selector reason=Unhealthy | findstr /c:"Liveness probe failed"
kubectl -n apps get events --field-selector reason=Killing | findstr /c:"failed liveness"
kubectl apply -f day-21-is-my-app-up-gatus\gatus\apps-v2.yaml
```

What I got:

```
NAME                        READY   STATUS    RESTARTS      AGE
hello-py-7b745d45bf-qv5vl   1/1     Running   2 (66s ago)   3m28s
...  pod/hello-py-7b745d45bf-qv5vl   Liveness probe failed: HTTP probe failed with statuscode: 404
...  pod/hello-py-7b745d45bf-qv5vl   Container hello-py failed liveness probe, will be restarted
```

| Piece | Meaning |
|---|---|
| `patch --type=json -p "[...]"` | a JSON Patch: a list of operations on the live object. `replace` + a `path` into the object + the new `value` |
| `/spec/template/spec/containers/0/...` | the path: `containers/0` = the first container |
| `\"` | a `"` inside the argument: kubectl (Go) reads `\"`, it does **not** understand cmd's `""` |
| `kubectl apply -f apps-v2.yaml` at the end | puts the real file back (the patch only changed the live object, never the file) |

**Why only hello-py?** The course breaks all three, but on hello-go and hello-java nothing happens:
I left hello-go on `/nope` for 3 minutes and got **0 restarts**. Ask them directly:

```bat
curl.exe -s -o nul -w "go %{http_code}\n" http://hello-go.localhost:8080/nope
curl.exe -s -o nul -w "py %{http_code}\n" http://hello-py.localhost:8080/nope
curl.exe -s -o nul -w "java %{http_code}\n" http://hello-java.localhost:8080/nope
```

```
go 200
py 404
java 200
```

Go's `mux.HandleFunc("/", ...)` and Java's root handler catch **every** path, so `/nope` answers 200
and the probe is happy. That's the lesson: a probe only tests what the app really answers, and a
catch-all route can make a typo'd probe path look healthy forever. (`-o nul` throws the body away:
`nul` is cmd's `/dev/null`; `-w` prints only the status code.)

One more thing I saw: while the node was busy, the **healthy** hello-java pod failed one real
liveness probe (`context deadline exceeded`, the 2 s timeout). One failure isn't three in a row, so
nothing happened. That's what `failureThreshold` is for.

## Step 5. Gatus: the manifests

File: `heyjobs-labs\day21\gatus\gatus.yaml` (the same as the course's):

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
about a minute) when the ConfigMap changes, and Gatus reloads changed config (I saw it: Step 7). A
single file mounted with `subPath` is **never** updated. The hardening (`runAsNonRoot`, read-only
root filesystem, no capabilities) is free here because Gatus with memory storage writes nothing.

File: `heyjobs-labs\day21\gatus\kustomization.yaml`: namespace `gatus`, resources `gatus.yaml`, and
`configMapGenerator` building `gatus-config` from `config\config.yaml` (`disableNameSuffixHash:
true`, so the name is stable and the Deployment finds it).

## Step 6. Gatus: the configuration

File: `heyjobs-labs\day21\gatus\config\config.yaml` (the course's, with my two fixes), in pieces.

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
        "labels": {"service": "[ENDPOINT_NAME]", "group": "[ENDPOINT_GROUP]", "team": "shop",
                   "runbook": "https://github.com/railflow/aiops-training/blob/main/heyjobs-labs/day21/runbooks/outside-in-check.md"}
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

The `runbook` label is **fix 2** (the course's body doesn't have it; Step 8 shows what breaks).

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
| `keep` | platform | `http://keep-frontend.keep:3000/`, **`client: {ignore-redirect: true}`** | `[STATUS] == any(200, 307)` | no |
| `clickhouse` | platform | `http://clickhouse.observability:8123/ping` | 200, `[BODY] == pat(Ok*)` | no |
| `cluster-dns` | platform | `10.96.0.10` with `dns: {query-name: hello-py.apps.svc.cluster.local, query-type: A}` | `[DNS_RCODE] == NOERROR` | no |

Condition syntax:

| Placeholder | Meaning |
|---|---|
| `[STATUS]` | HTTP status code |
| `[BODY].status` | a JSON field of the response (JSONPath-like); `[BODY]` alone = the whole body |
| `[RESPONSE_TIME]` | milliseconds |
| `any(200, 307)` | one of these values (Keep's UI redirects to its sign-in page: 307) |
| `pat(Ok*)` | a wildcard pattern (ClickHouse's `/ping` answers `Ok.` plus a newline) |
| `[CONNECTED]` | TCP/ICMP: could it connect? |
| `[DNS_RCODE]` | the DNS answer code (`NOERROR`, `NXDOMAIN`, ...) |

**Fix 1, the `keep` endpoint:**

```yaml
  - name: keep
    group: platform
    url: "http://keep-frontend.keep:3000/"
    interval: 1m
    client:
      ignore-redirect: true      # judge the 307 itself, don't follow it
    conditions:
      - "[STATUS] == any(200, 307)"
```

With the course's version, Gatus **followed** Keep's redirect to
`http://keep.localhost:8080/signin?...`, a name that only resolves on your PC (`*.localhost` →
`127.0.0.1` there). Inside the cluster CoreDNS doesn't know it, so the check was red with
`lookup keep.localhost on 10.96.0.10:53: no such host` and the `307` in the condition never had a
chance. `client:` holds per-endpoint HTTP client settings (timeout, TLS, redirects).

Facts the config relies on, checked on my cluster: kube-dns really is `10.96.0.10`
(`kubectl -n kube-system get svc kube-dns`), and Traefik's Service is `traefik` in namespace
`traefik` on port 80 (`kubectl -n traefik get svc`), so the `edge` check goes through the real front
door from inside. One check **stays red**: there's no `data` namespace on my cluster (no Postgres
running), so `postgres-port` fails. That's fine (no alert on it): delete it from your copy if it
bothers you.

The `shop-frontend` endpoint's **name equals** the `service` label of Day 20's ClickHouse alerts. That
is deliberate: Keep can correlate "Gatus says shop-frontend fails" with "ClickHouse says
shop-frontend's error rate is high" into **one incident** (Exercise 5).

## Step 7. Deploy Gatus and read it

The Secret first: Gatus uses the **webhook** key that Day 20's `new-keep-secrets` created. The
helper copies it from `keep/keep-auth` to `gatus/gatus-keep` without showing it:

```bat
new-gatus-secret
kubectl apply -k heyjobs-labs\day21\gatus
kubectl -n gatus rollout status deploy/gatus --timeout=300s
```

What I got:

```
namespace/gatus created
secret/gatus-keep created
Secret gatus/gatus-keep created (key KEEP_API_KEY, not shown).
namespace/gatus configured
configmap/gatus-config created
service/gatus created
deployment.apps/gatus created
ingress.networking.k8s.io/gatus created
Waiting for deployment "gatus" rollout to finish: 0 of 1 updated replicas are available...
deployment "gatus" successfully rolled out
```

How [`new-gatus-secret.cmd`](cmd/new-gatus-secret.cmd) works:

| Line | Meaning |
|---|---|
| `for /f "delims=" %%k in ('kubectl ... -o go-template^="{{.data.KEEP_GATUS_API_KEY \| base64decode}}"') do set "GATUS_KEY=%%k"` | run kubectl and put its one line of output into a variable. Secret values are base64; the go-template's `base64decode` decodes them. `^=` escapes the `=` inside `for /f`'s command |
| `kubectl create namespace gatus --dry-run=client -o yaml \| kubectl apply -f -` | "create if missing" without an error when it exists (Day 20's pattern) |
| `kubectl -n gatus create secret generic gatus-keep --from-literal=KEEP_API_KEY=%GATUS_KEY% --dry-run=client -o yaml \| kubectl apply -f -` | the same trick for the Secret: running it twice updates it |
| `setlocal` | `GATUS_KEY` disappears when the script ends, so it's not left in your window |

Open <http://status.localhost:8080>: groups apps, edge, shop, platform, a coloured bar per endpoint
(green/red per check), response times. From cmd, the last result of every endpoint (wait a minute
after the rollout, so there are results):

```bat
curl.exe -s http://status.localhost:8080/api/v1/endpoints/statuses | jq -r ".[] | .results[-1] as $r | [.group, .name, ($r.success|tostring), ($r.duration/1e6|floor|tostring) + "" ms"", ($r.errors // [] | join(""; ""))] | @tsv"
```

What I got (with the course's config, before fix 1):

```
apps      hello-go              true   4 ms
apps      hello-java            true   1 ms
apps      hello-py              true   26 ms
apps      hello-py-ready        true   1035 ms
apps      hello-py-version      true   796 ms
edge      hello-py-via-traefik  true   59 ms
platform  clickhouse            true   33 ms
platform  cluster-dns           true   50 ms
platform  keep                  false  522 ms  Get "http://keep.localhost:8080/signin?callbackUrl=http://keep.localhost:8080/incidents": dial tcp: lookup keep.localhost on 10.96.0.10:53: no such host
platform  postgres-port         false  81 ms
shop      shop-backend          true   9 ms
shop      shop-frontend         true   129 ms
```

and with my config `keep` is `true` with status `307`. (`hello-py-ready` took a second: that's the
busy laptop; it has no response-time condition, so it stays green.)

| Piece of the jq filter | Meaning |
|---|---|
| `/api/v1/endpoints/statuses` | Gatus's JSON API: every endpoint with its recent results |
| `.results[-1] as $r` | the last result, saved in a variable `$r` |
| `$r.duration/1e6\|floor` | the duration is in **nanoseconds** (Go's `time.Duration`) → whole milliseconds |
| `""; ""` | the string `"; "`: `""` is a `"` inside cmd's double quotes (A4 rule 6) |
| `$r.errors // []` | `//` = "or, if missing": endpoints without errors have no `errors` field |
| `@tsv` | one tab-separated line per endpoint |

The log has one line per check:

```bat
kubectl -n gatus logs deploy/gatus --tail=5
```

```
2026/12/21 23:51:01 [watchdog.executeEndpoint] Monitored group=shop; endpoint=shop-frontend; key=shop_shop-frontend; success=true; errors=0; duration=130ms
2026/12/21 23:51:02 [watchdog.executeEndpoint] Monitored group=platform; endpoint=postgres-port; key=platform_postgres-port; success=false; errors=0; duration=82ms
2026/12/21 23:51:12 [watchdog.executeEndpoint] Monitored group=platform; endpoint=keep; key=platform_keep; success=false; errors=1; duration=805ms
```

**Changing the config** (Exercises 2, 3, 6): edit `heyjobs-labs\day21\gatus\config\config.yaml`,
apply, and Gatus reloads by itself:

```bat
notepad heyjobs-labs\day21\gatus\config\config.yaml
kubectl apply -k heyjobs-labs\day21\gatus
kubectl -n gatus logs deploy/gatus -f | findstr "LoadConfiguration Validated"
```

**Ctrl+C** when you've seen it. What I got, about 30 s after the apply, **without** a pod restart:

```
configmap/gatus-config configured
[config.LoadConfiguration] Ignoring configuration from /config/..2026_12_21_23_52_05.417989495/config.yaml
[config.LoadConfiguration] Reading configuration from /config/config.yaml
[config.ValidateEndpointsConfig] Validated 12 endpoints
```

(The `..2026_12_21_...` folder is how the kubelet swaps a ConfigMap folder: it writes a new
timestamped copy and flips a link; Gatus ignores the copy and reads the real path.) Two things a
reload does: the result **history** survives ("endpoint keys to preserve: 12"), but alert state
doesn't: an alert that was already triggered is sent **again** (Step 8). If a change isn't picked
up, `kubectl -n gatus rollout restart deploy/gatus` (memory storage: history resets).

## Step 8. A failure, outside in, into Keep

```bat
kubectl -n apps scale deploy/hello-go --replicas=0
```

Then wait about 2 minutes and look from three sides, Gatus, Keep and the mailbox:

```bat
kubectl -n gatus logs deploy/gatus --since=5m | findstr /c:"custom alert"
keep-api "/alerts?limit=50" | jq -r ".[] | select(.source | index(""gatus"")) | [.lastReceived, .status, .severity, .name] | @tsv"
curl.exe -s http://mail.localhost:8080/api/v1/messages | jq -r ".messages[:3][] | [.Created, .To[0].Address, .Subject] | @tsv"
```

What happened on my laptop (times are UTC; the Windows clock showed 8 hours less). I ran the drill
three times (the first one found fix 2), so the lines below come from different rounds and their
times jump around; the order of events is the same every time:

1. 00:12:05 scaled to 0. The pod was gone within a few seconds, and the `hello-go` check started
   failing with `dial tcp 10.96.180.112:80: connect: connection refused` (the Service is there, no
   pod behind it). The first time I did it, the busy node took **2.5 minutes** just to stop the pod.
2. After **3 failures in a row** (`failure-threshold: 3`, ≈ 1 minute at 30 s), Gatus sent the alert:

   ```
   2026/12/22 00:13:09 [watchdog.handleAlertsToTrigger] Sending custom alert because alert for endpoint with key=apps_hello-go with description='health check failed' has been TRIGGERED
   ```

3. Keep stored it and workflow 20 emailed the primary on-call:

   ```
   2026-12-21T23:59:36.769Z  firing  critical  hello-go failed an outside-in check
   2026-12-22T00:13:18.455Z  alice@heyjob.local  [firing] critical: hello-go failed an outside-in check
   ```

4. Not acknowledged for 5 minutes → Day 20's workflow 30 escalated to the secondary:

   ```
   2026-12-22T00:08:32.757Z  bob@heyjob.local  [ESCALATED] not acknowledged in 5 minutes: hello-go failed an outside-in check
   ```

Bring it back:

```bat
kubectl -n apps scale deploy/hello-go --replicas=1
```

After **2 good checks** (`success-threshold: 2`, ≈ 1 minute), Gatus sends `resolved`, Keep resolves
the alert, and another email goes out:

```
2026/12/22 00:09:09 [watchdog.handleAlertsToResolve] Sending custom alert because alert for endpoint with key=apps_hello-go with description='health check failed' has been RESOLVED
2026-12-22T00:09:09.823Z  resolved  critical  hello-go failed an outside-in check
2026-12-22T00:09:17.906Z  alice@heyjob.local  [resolved] critical: hello-go failed an outside-in check
```

The webhook copy is in the echo sink, runbook included:
`kubectl -n keep logs deploy/echo-sink --since=5m | findstr hello-go`.

Keep's side of it, if you want proof the POST arrived (`202` = accepted, processed in the background):

```bat
kubectl -n keep logs deploy/keep-backend -c keep --since=5m | findstr /c:"POST /alerts/event"
```

```
... "POST /alerts/event HTTP/1.1" 202
```

**Fix 2, what went wrong the first time.** With the course's config the alert reached Keep
(`firing  critical` above, 23:59:36) but **no email came**. Keep's workflow list said why:

```bat
keep-api /workflows | jq -r ".[] | [.id, .last_execution_status, .name] | @tsv"
keep-api "/workflows/<id of 'Notify on-call...'>/runs?limit=3" | jq -r ".items[] | [.started, .status, .error] | @tsv"
```

```
f9beb6be-...  error  Notify on-call about critical and high alerts
2026-12-21T23:59:51  error  Failed to run action email-primary: Could not find key 'alert.labels.runbook' in the context.\nFailed to run action webhook-sink: Could not find key 'alert.labels.runbook' in the context.
```

Day 20's workflow 20 renders `Runbook: {{ alert.labels.runbook }}` into the email and the webhook.
Every ClickHouse alert from Day 20 has that label; Gatus's didn't, and Keep fails the action instead
of leaving the line empty. Adding the label to Gatus's body (Step 6) fixed it, and it's right anyway:
Day 20's rule is that **every** alert links a runbook, so the person woken up knows what to do. Mine
is [`runbooks\outside-in-check.md`](runbooks/outside-in-check.md).

Things I noticed along the way:

- `only_on_change: [status]` in workflow 20: when Gatus sent `firing` again after a config reload
  (Step 7), Keep's alert was already `firing`, so **no second email**. Good: no spam from reloads.
- If nothing arrives in Keep at all: the API key (Exercise 7; a 401 in Gatus's log), the URL
  (`keep-backend.keep:8080`), or Keep itself (`kubectl -n keep get pods`).

---

# Part D: Clean up

**Bring the app back and wait for the `resolved` email first** (Step 8). If you delete Gatus while an
alert is firing, nobody tells Keep it's over, and Day 20's workflow 30 keeps escalating.

```bat
kubectl -n apps scale deploy/hello-go --replicas=1
kubectl -n apps set env deploy/hello-py PGHOST- PGCONNECT_TIMEOUT-
curl.exe -s http://mail.localhost:8080/api/v1/messages | jq -r ".messages[:1][] | [.Created, .Subject] | @tsv"
kubectl delete ns gatus
kubectl -n loadgen scale deploy/k6-loop --replicas=1
```

| Command | Meaning |
|---|---|
| `set env ... PGHOST- PGCONNECT_TIMEOUT-` | only needed if you left Step 4's readiness break in (harmless otherwise: `env updated` or nothing) |
| the `curl.exe` line | the newest email should be `[resolved] critical: hello-go ...` |
| `kubectl delete ns gatus` | Gatus, its ConfigMap and its Secret, all in one |

What I got:

```
deployment.apps/hello-go scaled
2026-12-22T00:17:58.647Z  [resolved] critical: hello-go failed an outside-in check
namespace "gatus" deleted
deployment.apps/k6-loop scaled
```

If you deleted Gatus too early and the alert is stuck at `firing`, send Keep the `resolved` yourself,
the same body Gatus would have sent, from a file:

```bat
notepad %TEMP%\resolve.json
```

```json
{"name": "hello-go failed an outside-in check", "status": "resolved", "severity": "critical", "source": ["gatus"], "service": "hello-go", "description": "health check failed (apps, http://hello-go.apps/healthz)", "labels": {"service": "hello-go", "group": "apps", "team": "shop", "runbook": "https://github.com/railflow/aiops-training/blob/main/heyjobs-labs/day21/runbooks/outside-in-check.md"}}
```

```bat
keep-api /alerts/event -X POST -H "Content-Type: application/json" --data-binary @%TEMP%\resolve.json
del %TEMP%\resolve.json
```

Keep matches it to the open alert by its name and answers `{"task_name":"..."}`.

The apps stay on 1.2 (`apps-v2.yaml`); that's the new baseline. Days 17–21 together are heavy: when
you're done with the series, the order to remove is Gatus → Keep (Day 20 Part D, including the PV) →
Grafana → collectors → ClickHouse.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `kubectl` hangs or times out right after starting Docker Desktop | every pod is starting at once (A1) | wait ~10 minutes; `docker stats --no-stream` until CPU calms down |
| pods `ErrImageNeverPull` / `ImagePullBackOff` for `:1.2` | images not loaded into kind | `kind load docker-image ... --name ai-ops-training` |
| hello-py or hello-java restarts once while starting, event `failed startup probe` | startup probe's 60 s (and default 1 s timeout) too short on a busy laptop | it usually makes it on the next try; or raise the startupProbe's `failureThreshold` / `timeoutSeconds` |
| pod `0/1 Running`, never ready | `/readyz` returns 503 (DB set but unreachable) | `kubectl -n apps get events --field-selector reason=Unhealthy`; remove `PGHOST` or fix the DB |
| `describe pod -l ... \| findstr "Readiness probe failed"` prints nothing | `describe` with two pods didn't show the new pod's events for me | `kubectl -n apps get events --field-selector reason=Unhealthy` |
| `get endpointslices` lists the not-ready pod's IP | the `ENDPOINTS` column shows all addresses | the jsonpath in Step 4 shows `ready=false` |
| liveness on `/nope`: no restarts for hello-go / hello-java | their catch-all route answers 200 for any path | use hello-py (Step 4) |
| `kubectl patch` refuses the `-p` JSON | `""` instead of `\"` inside the argument | kubectl needs `\"` (A4 rule 4) |
| `curl.exe -w "%{http_code}"` prints nothing useful **in a .cmd file** | in a batch file `%` must be doubled | `%%{http_code}` in `.cmd` files; `%{http_code}` when typed |
| `new-gatus-secret`: `could not read KEEP_GATUS_API_KEY` | Day 20's Secrets not there / wrong context | `kubectl -n keep get secret keep-auth`; Day 20 Step 2 |
| Gatus pod `CreateContainerConfigError` | Secret `gatus-keep` missing | `new-gatus-secret` (Step 7) |
| Gatus pod crashes at start, log mentions config | invalid YAML or condition in `config.yaml` | `kubectl -n gatus logs deploy/gatus --previous`; fix the copy, apply |
| config change not picked up | kubelet sync delay (~1 min), or a `subPath` mount | wait; or `rollout restart deploy/gatus` |
| every `*.apps` check fails with DNS errors | Gatus not in the cluster / wrong namespace in the URL | names are `<service>.<namespace>` |
| `hello-py-via-traefik` 404 | wrong `Host` header or the Ingress host doesn't exist | `kubectl -n apps get ingress` |
| `keep` red: `lookup keep.localhost ... no such host` | Gatus followed Keep's redirect (course config) | my config: `client: {ignore-redirect: true}` (Step 6) |
| `cluster-dns` fails | kube-dns has another IP in your cluster | `kubectl -n kube-system get svc kube-dns`, change the URL |
| `postgres-port` red | there's no `data` namespace / Postgres | expected here; remove it from your copy |
| no alert in Keep although Gatus shows red | < 3 failures in a row yet; endpoint has no `alerts:`; wrong API key (401); Keep down | wait; check the endpoint; Gatus log (Exercise 7) |
| alert in Keep, but no email | workflow 20 failed: `Could not find key 'alert.labels.runbook'` | the `runbook` label in Gatus's body (Step 8, fix 2) |
| alert stays `firing` in Keep after cleanup | Gatus deleted before it sent `resolved` | Part D: send the resolved event yourself |
| alert flaps firing/resolved | response time near the threshold | Exercise 6: thresholds, interval, condition |
| `curl.exe` to `status.localhost` hangs | Traefik not up yet (after a restart) | `kubectl -n traefik get pods` |

---

# Part F: Cheat sheet

```bat
rem Once per window
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day20\cmd;C:\Workspace\aiops-training\heyjobs-labs\day21\cmd

rem Images + apps with probes
docker build -f day-02-docker-basics\python-hello\Dockerfile.app -t hello-py-app:1.2 day-02-docker-basics\python-hello
docker build -t hello-go-api:1.1 day-07-traefik-ingress\go-api
docker build -t hello-java-app:1.2 day-04-data-services-and-appwrite\java-app
kind load docker-image hello-py-app:1.2 hello-java-app:1.2 hello-go-api:1.1 --name ai-ops-training
kubectl apply -f day-21-is-my-app-up-gatus\gatus\apps-v2.yaml

rem Probe evidence
kubectl -n apps get events --field-selector reason=Unhealthy
kubectl -n apps get events --field-selector reason=Killing
kubectl -n apps get endpointslices -l kubernetes.io/service-name=hello-py -o jsonpath="{range .items[*].endpoints[*]}{.addresses[0]}  ready={.conditions.ready}{'\n'}{end}"

rem Gatus
new-gatus-secret
kubectl apply -k heyjobs-labs\day21\gatus
kubectl -n gatus logs deploy/gatus --tail=20
curl.exe -s http://status.localhost:8080/api/v1/endpoints/statuses | jq -r ".[] | [.group, .name, (.results[-1].success|tostring)] | @tsv"

rem Failure drill
kubectl -n apps scale deploy/hello-go --replicas=0
keep-api "/alerts?limit=50" | jq -r ".[] | select(.source | index(""gatus"")) | [.status, .name] | @tsv"
curl.exe -s http://mail.localhost:8080/api/v1/messages | jq -r ".messages[:3][] | [.Created, .Subject] | @tsv"
kubectl -n apps scale deploy/hello-go --replicas=1

rem Clean up (after the resolved email)
kubectl delete ns gatus
```
