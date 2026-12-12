# Day 26 tutorial: Appwrite hands-on (functions, databases and a laptop-built app)

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Day 4 started Appwrite with its Docker installer and clicked a database together. Today Appwrite
runs **inside the kind cluster** (Helm chart, behind Traefik), and you use the part that makes it a
platform: **Functions**, small pieces of code in Python, Node or Go that Appwrite builds and runs
for you, and that can write to its database. In a company this is the "backend in a box" a platform
team offers so product teams don't have to run Postgres, S3, auth and an API server themselves;
the hard questions are always the same: *where does my code really run, what may it reach, and
which permissions does it have?* By the end you can install Appwrite with Helm, deploy and execute
functions with the Appwrite CLI, find the container your function runs in, fix a function that
can't call the Appwrite API back, and say what each local piece becomes in production.

Learning objectives:

- install Appwrite on kind with Helm and size it for an 8 GB laptop;
- deploy the same hello function in Python, Node and Go, and execute it from PowerShell;
- trace an execution to the runtime container inside the executor pod;
- write a database row from a function with the function's own short-lived API key and narrow scopes;
- diagnose and fix the "function can't reach the API" problem (DNS + NetworkPolicy);
- ship the guestbook app with the CLI, watch it with Gatus and k6, and roll a deployment back.

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8.3 GB, 4 CPUs), kind `ai-ops-training`
(Kubernetes v1.37.0, kindnet `v20260820`), Helm v4.3.2. **What was really run today:** `helm pull`
of the Appwrite chart 2.1.0 and `helm template` with the course's `values-local.yaml` and my three
values files (all render; the resource numbers below come from that render); the unit tests of
every function in `day-10-local-platform/platform/appwrite-functions/` and `appwrite-app/`
(Python: 3 + 4 + 3 + 4 + 1 passed; Node: 3 passed; Go: `go mod tidy` and `go build` succeeded);
the Appwrite CLI 29.0.0 `--help` output for every command used below. **What was not run:**
Appwrite itself was **not installed** on the cluster (other work was using the same cluster and
memory), so every output of a running Appwrite (pods, executions, console screens) is marked
*expected (not run)*. The PHP function of Exercise 1 was written but its container test did not
finish (Docker image pull was stopped for lack of memory).

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). Run them from the repo
root (`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 3 hours (the first install pulls ~3 GB of images). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Make room, then install Appwrite with Helm](#step-1-install-appwrite)
  - [Step 2. First login, a project and an API key](#step-2-first-login)
  - [Step 3. The Appwrite CLI](#step-3-the-appwrite-cli)
  - [Step 4. Hello in three languages](#step-4-hello-in-three-languages)
  - [Step 5. Where does my function really run?](#step-5-where-does-it-run)
  - [Step 6. Write a row from a function](#step-6-write-a-row)
  - [Step 7. Can my function call Appwrite back?](#step-7-callback)
  - [Step 8. The guestbook app, built from the laptop](#step-8-guestbook)
  - [Step 9. Watch it: Gatus and k6](#step-9-watch-it)
  - [Step 10. Local pieces, production services](#step-10-production-map)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- The Day 7 cluster `kind-ai-ops-training` with **Traefik** on host port 8080 (Ingress hosts like
  `appwrite.localhost:8080`).
- `kubectl`, `helm` (v3.8+ for OCI charts; I have v4.3.2), `node`/`npm` (I have Node 26), `python`
  3.12, `go` (optional, only for `go mod tidy`). Check:

  ```powershell
  foreach ($t in 'kubectl','helm','node','npm','python','go') { "{0,-8} {1}" -f $t, (Get-Command $t -ErrorAction SilentlyContinue).Source }
  ```

  A blank after a name means "not installed". Node missing: `winget install OpenJS.NodeJS.LTS`.

## A1. Memory: the honest numbers

Appwrite is ~15 workloads. `helm template` with the course values gives these **memory requests**
(what the scheduler reserves; real use starts lower and grows):

| Workloads | Request each | Notes |
|---|---|---|
| `executor` (Docker-in-Docker, runs every function) | 1 Gi (+32 Mi) | limit 4 Gi |
| `api`, `worker` | 512 Mi (+32 Mi init) | limit 2 Gi |
| `clickhouse` (usage stats) | 512 Mi | limit 2 Gi |
| `realtime`, `postgresql` | 256 Mi | |
| `console`, `geo`, `exiftool`, `redis`, `seaweedfs`, `scheduler`, `maintenance`, `interval` | 128 Mi | |
| `orchestrator` | 64 Mi | starts build Jobs |
| **Total** | **about 4.3 Gi** | |

My node has **7.76 GiB allocatable** and already **~2.6 GiB requested** (Forgejo, the runner, the
system pods). 2.6 + 4.3 = 6.9 GiB: it fits on paper, with almost nothing left for the function
containers. So, in this order:

1. **Stop the Forgejo runner** (its Docker-in-Docker sidecar alone has a 2 Gi limit). You don't
   need CI today:

   ```powershell
   kubectl -n platform scale deploy/forgejo-runner --replicas=0
   kubectl -n platform get deploy      # forgejo 1/1, forgejo-runner 0/0, nexus 0/0 (already off since Day 10)
   ```

2. **Use my extra values file** [`values-laptop.yaml`](values-laptop.yaml): turns off `exiftool`
   and the chart's test pods and halves the executor's request (512 Mi, limit 2 Gi). Total
   requests drop to about 3.7 Gi.
3. Stop other kind clusters you're not using (`docker ps -a` shows them; `docker stop NAME`).
4. If pods sit in `Pending` with `Insufficient memory`, scale Forgejo to 0 too
   (`kubectl -n platform scale deploy/forgejo --replicas=0`) and give it back afterwards.

Check what Docker has: `docker info --format 'Memory: {{.MemTotal}} bytes, CPUs: {{.NCPU}}'`.

## A2. The PowerShell rules for this day

The lesson is written for Bash. These differences matter today; every command below follows them.

| # | Rule | Why |
|---|---|---|
| 1 | `$NAME = value`, never `NAME=value` | Bash syntax gives *"The term 'NAME=...' is not recognized"* |
| 2 | `curl.exe`, never `curl` | in Windows PowerShell `curl` is `Invoke-WebRequest`, with different options |
| 3 | **Add `appwrite.localhost` to the hosts file** (Step 1) | browsers and `curl.exe` resolve `*.localhost` themselves, but **Node (the Appwrite CLI), Python and PowerShell use Windows' resolver, which doesn't**. Without the entry the CLI fails with `getaddrinfo ENOTFOUND appwrite.localhost` |
| 4 | Send JSON with `Invoke-RestMethod -Body` or from a file, never as `'{"a":1}'` to a program | Windows PowerShell 5.1 **strips the inner double quotes** from arguments passed to programs (`curl.exe`, `appwrite`, `kubectl`), so the JSON arrives broken |
| 5 | `A; if ($?) { B }` instead of `A && B` | Windows PowerShell 5.1 has no `&&` (inside `sh -c "..."` in a container it's fine) |
| 6 | Long lines continue with a **backtick** `` ` `` as the very last character | Bash uses `\` |
| 7 | Secrets with `Read-Host -AsSecureString` | they never land in your history |

---

# Part B: The ideas

## B1. What Appwrite is, and what we install

Appwrite is an open-source backend: **databases (TablesDB), auth, file storage, functions,
sites and realtime**, behind one REST API and a web console. On Kubernetes the chart installs it
in three namespaces:

```
 laptop ── http://appwrite.localhost:8080 ──▶ Traefik ──▶ namespace appwrite
                                                          ├─ console (the web UI)        path /
                                                          ├─ api  ◀── /v1 ...            the REST API
                                                          ├─ realtime                    /v1/realtime (websockets)
                                                          ├─ worker, scheduler, interval, maintenance (background queues)
                                                          ├─ postgresql, redis, clickhouse   (built-in datastores)
                                                          ├─ seaweedfs (built-in S3: files, function code, build output)
                                                          └─ orchestrator ──starts──▶ namespace appwrite-builds   (one Job per build)
                                           api ──runs──▶ namespace appwrite-executor
                                                          └─ executor pod: containers "executor" + "dind" (Docker-in-Docker)
                                                               └─ one Docker container PER FUNCTION RUNTIME
```

## B2. The life of a function

| Phase | What happens | Where |
|---|---|---|
| **deploy** | the CLI packs your folder into a `.tar.gz` and uploads it | stored in SeaweedFS (S3) |
| **build** | the orchestrator starts a Kubernetes **Job** that runs the runtime image's build (e.g. `pip install` / `go build`) | namespace `appwrite-builds` |
| **activate** | the new deployment becomes the one that answers | Appwrite DB |
| **execute** | the API asks the executor; the executor starts (or reuses) a runtime container and sends it the request | a Docker container inside the `dind` container of the executor pod |
| **idle** | a runtime with no traffic for 60 s (`inactiveThreshold`) is removed at the next maintenance pass | |

The function code itself is tiny: the runtime calls **one function per request** and passes a
`context` with `req` (path, method, query, headers, body), `res` (`text()`, `json()`) and `log()`.

## B3. Keys and scopes

Every execution receives a **short-lived API key** in the request header `x-appwrite-key`, with
exactly the **scopes** you gave the function (e.g. `rows.write`). The function uses it to call the
Appwrite API back. No long-lived key in the code, and least privilege by configuration
(Exercise 3).

## B4. The callback problem (today's real lesson)

Appwrite tells each function where the API is in `APPWRITE_FUNCTION_API_ENDPOINT`. Here that's
`http://appwrite.localhost/v1`, built from the chart's `appwrite.domain`. From **inside the runtime
container** that address is wrong twice:

1. **DNS:** `appwrite.localhost` means "this machine", and inside the container "this machine" is
   the runtime container itself. Nothing listens there → *connection refused*.
2. **NetworkPolicy:** the chart's executor policy lets runtimes reach DNS, the S3 store and **public**
   addresses only. The API's Service (`10.96.x.x`) and pods (`10.244.x.x`) are private ranges →
   dropped. (kind's CNI, kindnet, enforces NetworkPolicies in recent versions; mine is
   `kindnetd:v20260820`.)

Two ways out (Step 7, Exercise 4): **A**, point the function at the in-cluster Service name and
open exactly one door in the policy; **B**, make `appwrite.localhost` resolve to Traefik for the
whole cluster.

---

# Part C: The walkthrough

## Step 1. Install Appwrite

**1a. The hosts-file entry** (rule 3). Open **PowerShell as Administrator** (Start → type
PowerShell → right-click → *Run as administrator*) and run:

```powershell
Add-Content -Path C:\Windows\System32\drivers\etc\hosts -Value "`n127.0.0.1 appwrite.localhost"
Resolve-DnsName appwrite.localhost -Type A | Select-Object Name, IPAddress
#  Name               IPAddress
#  ----               ---------
#  appwrite.localhost 127.0.0.1          ← expected (not run)
```

| Piece | Meaning |
|---|---|
| `Add-Content -Path ...hosts -Value ...` | append one line to Windows' hosts file (needs admin) |
| `` "`n127.0.0.1 appwrite.localhost" `` | `` `n `` is a newline first, in case the file doesn't end with one |
| `Resolve-DnsName` | ask Windows' resolver, the same one Node, Python and PowerShell use |

Close the admin window. Everything else runs in a normal window. (Remove the line again in Part D.)

**1b. Read what you install.** The chart is an OCI artifact on GitHub's registry:

```powershell
cd C:\Workspace\aiops-training
helm show values oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 | Select-String -Pattern '^\w+:' | Select-Object -First 30
```

`helm show values` prints the chart's whole default `values.yaml` (2,400+ lines, every key
commented); `Select-String '^\w+:'` keeps only the top-level sections (`appwrite:`, `compute:`,
`storage:`, `ingress:` ...). Pipe it to a file to read it in an editor:
`helm show values ... | Out-File $env:TEMP\appwrite-values.yaml`.

File: `day-10-local-platform/platform/appwrite/values-local.yaml`

```yaml
appwrite:
  domain: appwrite.localhost            # the hostname for the console + API; also builds APPWRITE_FUNCTION_API_ENDPOINT
  certificatesEmail: student@example.com  # required by the chart; unused without HTTPS
  forceHttps: false                     # no TLS locally (Traefik serves plain HTTP on 8080)
  config:                               # extra Appwrite env variables (_APP_*)
    _APP_COMPUTE_CPUS: 1                # the biggest CPU a function may ask for
    _APP_COMPUTE_MEMORY: 512            # ... and memory in MB: one function can't eat the executor
ingress:
  enabled: true                         # create Ingress objects ...
  className: traefik                    # ... for Traefik (Day 7)
compute:
  functionsRuntimes: [node-22, python-3.12, go-1.26]   # the executor PULLS an image per runtime before it's ready:
  sitesRuntimes: [static-1, node-22]                   #   list only what you use (each is hundreds of MB)
browser:
  enabled: false                        # renders Site preview screenshots: not needed, saves memory
```

File: [`values-laptop.yaml`](values-laptop.yaml) (mine, applied **after** the course file, so its
keys win):

```yaml
exiftool:
  enabled: false        # strips photo metadata from uploads: not used today
tests:
  enabled: false        # the chart's `helm test` pods
compute:
  executor:
    resources:
      requests: {cpu: 250m, memory: 512Mi}     # chart default 500m / 1Gi
      limits: {memory: 2Gi}                    # chart default 4Gi
```

**1c. Install:**

```powershell
helm install appwrite oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 `
  --namespace appwrite --create-namespace `
  -f day-10-local-platform\platform\appwrite\values-local.yaml `
  -f heyjobs-labs\day26\values-laptop.yaml `
  --wait --timeout 15m
```

| Piece | Meaning |
|---|---|
| `helm install appwrite` | create a **release** named `appwrite` |
| `oci://ghcr.io/appwrite/charts/appwrite` | the chart, pulled straight from an OCI registry (no `helm repo add` needed) |
| `--version 2.1.0` | pin the chart (it ships Appwrite 2.6.1; see `tools/versions.env`) |
| `--namespace appwrite --create-namespace` | install into `appwrite`, creating it (the chart creates `appwrite-executor` and `appwrite-builds` itself) |
| `-f A -f B` | values files, **later wins** on the same key |
| `--wait --timeout 15m` | return only when everything is ready (the first pull is slow) |
| `` ` `` | line continues |

Expected (not run):

```
Pulled: ghcr.io/appwrite/charts/appwrite:2.1.0
NAME: appwrite
NAMESPACE: appwrite
STATUS: deployed
REVISION: 1
```

Watch it in a second window while it waits:

```powershell
kubectl -n appwrite get pods -w            # Ctrl+C to stop watching
kubectl -n appwrite-executor get pods      # the executor: 2/2 Running when its runtime images are pulled
```

The executor is the slowest: its readiness check waits until **every runtime image** in
`functionsRuntimes` is pulled *inside* its Docker daemon.

**1d. Is it up?**

```powershell
curl.exe -s http://appwrite.localhost:8080/v1/health/version
#  {"version":"2.6.1"}                      ← expected (not run)
```

`curl.exe` works even without the hosts entry. Invoke-RestMethod, with the entry or the Host trick:

```powershell
Invoke-RestMethod http://127.0.0.1:8080/v1/health/version -Headers @{ Host = 'appwrite.localhost' }
```

## Step 2. First login

1. Open <http://appwrite.localhost:8080>. **Sign up**: the first account is the console's owner
   (stored only in your Appwrite; use a throwaway password).
2. **Create project** → name `lab`. Copy the **Project ID** (Settings → Overview).
3. Project → **Overview → Integrations → API keys → Create API key**, name `laptop-admin`, expiry
   7 days, scopes: tick **Databases/TablesDB**, **Functions**, **Executions**. Copy the secret.

Keep both in this window (never in a file you could commit):

```powershell
$env:APPWRITE_PROJECT_ID = 'paste-the-project-id'
$s = Read-Host "Appwrite API key" -AsSecureString
$env:APPWRITE_API_KEY = [Net.NetworkCredential]::new('', $s).Password
$env:APPWRITE_ENDPOINT = 'http://appwrite.localhost:8080/v1'
```

| Line | Meaning |
|---|---|
| `$env:NAME = ...` | an **environment variable**: programs started from this window (Python, the CLI) can read it. A plain `$NAME` would be PowerShell-only |
| `Read-Host -AsSecureString` | asks without showing what you type (Bash: `read -rsp`) |
| `[Net.NetworkCredential]::new('', $s).Password` | turns that hidden input back into plain text |

## Step 3. The Appwrite CLI

```powershell
npm install -g appwrite-cli
appwrite --version
#  appwrite version 29.0.0                 ← what npm gave me on 2026-12-11 (installed into a temp folder)
```

If PowerShell says *"appwrite.ps1 cannot be loaded because running scripts is disabled"*:
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once. (npm puts a small `appwrite.ps1`
launcher on your PATH.) Prefer not to install globally: `npx appwrite-cli ...` works too.

Log in to **your** Appwrite (the default endpoint is Appwrite Cloud):

```powershell
appwrite login --endpoint http://appwrite.localhost:8080/v1 --email you@example.com
appwrite client --project-id $env:APPWRITE_PROJECT_ID
appwrite whoami
```

| Command | What it does |
|---|---|
| `appwrite login --endpoint URL --email E` | sign in to a self-hosted Appwrite; asks for the password (or `--password`, which ends up in history: don't) |
| `appwrite client --project-id ID` | the project the following commands act on |
| `appwrite whoami` | which account and endpoint the CLI uses |

> CLI 29 is much newer than the server (2.6.1). If a command fails with an unknown-route or
> version error, install a CLI from around the server's release (`npm install -g appwrite-cli@<version>`;
> check the Appwrite release notes for the matching CLI). I couldn't test the pair.

## Step 4. Hello in three languages

**The code.** Work in a folder outside git (the CLI writes state there):

```powershell
New-Item -ItemType Directory -Force $HOME\appwrite-lab\functions | Out-Null
Copy-Item -Recurse day-10-local-platform\platform\appwrite-functions\* $HOME\appwrite-lab\functions\
Copy-Item heyjobs-labs\day26\appwrite.config.json $HOME\appwrite-lab\
cd $HOME\appwrite-lab
(Get-Content appwrite.config.json) -replace 'REPLACE_WITH_PROJECT_ID', $env:APPWRITE_PROJECT_ID |
  Set-Content appwrite.config.json -Encoding Ascii
```

| Piece | Meaning |
|---|---|
| `Copy-Item -Recurse SRC\* DEST\` | copy every function folder (`cp -r`) |
| `(Get-Content F) -replace 'A', $B \| Set-Content F` | replace the placeholder with your project ID (Bash: `sed -i`). The parentheses read the whole file **before** it is overwritten |
| `-Encoding Ascii` | no byte-order mark: some JSON parsers reject it |

File: `functions/python-hello/src/main.py`

```python
def main(context):                                  # the runtime calls main(context) once per request
    if context.req.path == "/ping":                 # request path, e.g. "/ping"
        return context.res.text("pong")             # plain-text response, status 200
    name = context.req.query.get("name", "world")   # ?name=Ada → "Ada"
    context.log(f"greeting {name}")                 # shows in the execution's logs in the console
    return context.res.json({"message": f"Hello, {name}!", "runtime": "python"})   # JSON response
```

`functions/node-hello/src/main.js` is the same in Node (`export default async ({ req, res, log }) => ...`,
`req.query.name ?? 'world'`), and `functions/go-hello/main.go` the same in Go
(`func Main(Context openruntimes.Context) openruntimes.Response`, package `handler`).

File: [`appwrite.config.json`](appwrite.config.json) (mine; the course has one only for the
guestbook). One entry per function:

```json
{
  "$id": "python-hello",            // the function ID (stable: executions use it)
  "runtime": "python-3.12",         // must be one of compute.functionsRuntimes
  "path": "functions/python-hello", // the folder that gets packed and uploaded
  "entrypoint": "src/main.py",      // the file the runtime loads, relative to path
  "commands": "",                   // build command (e.g. "pip install -r requirements.txt"); none needed here
  "execute": ["any"],               // who may execute: anyone, no key (fine for hello; never for real data)
  "timeout": 15,                    // seconds before the execution is killed (Exercise 2)
  "ignore": ["tests", ...]          // not uploaded
}
```

(JSON has no comments: the `//` notes are only here in the tutorial.)

**Test before you deploy** (fast, no Appwrite needed): every function has a fake `context`
(`tests/fakectx.py`):

```powershell
python -m venv .venv; .\.venv\Scripts\Activate.ps1; pip install -q pytest
cd functions\python-hello; pytest -q; cd ..\..
#  ...                                                                      [100%]
#  3 passed in 1.73s                        ← run on 2026-12-11
cd functions\node-hello; npm test; cd ..\..
#  ✔ ping (1.5203ms)  ...  ℹ pass 3  ℹ fail 0     ← run on 2026-12-11
cd functions\go-hello; go mod tidy; go build ./...; cd ..\..     # writes go.sum (the course leaves it out); no output = OK (run on 2026-12-11)
```

**Deploy** all three:

```powershell
appwrite push function --function-id python-hello
appwrite push function --function-id node-hello
appwrite push function --function-id go-hello
```

`push function` creates the function if needed, uploads the folder as a new **deployment**, streams
the build log (`--no-logs` to skip) and activates it when the build is ready (`--activate`).
Expected (not run): a build log ending in something like `Deployment ... ready` per function. The
first build of each runtime is slow: the Job's image is pulled on the kind node.

**Execute.** With the CLI:

```powershell
appwrite functions create-execution --function-id python-hello --path "/?name=Ada" --method GET
```

The answer is an execution object; the interesting fields are `responseStatusCode` (200),
`responseBody` (`{"message": "Hello, Ada!", "runtime": "python"}`) and `logs` (`greeting Ada`).

The same over plain HTTP, which is what any client does (the function allows `any`, so no key):

```powershell
$AW = 'http://appwrite.localhost:8080/v1'
$H  = @{ 'X-Appwrite-Project' = $env:APPWRITE_PROJECT_ID }
foreach ($fn in 'python-hello', 'node-hello', 'go-hello') {
  $body = @{ path = '/?name=Ada'; method = 'GET'; async = $false } | ConvertTo-Json
  $e = Invoke-RestMethod -Method Post "$AW/functions/$fn/executions" -Headers $H -ContentType application/json -Body $body
  "{0,-13} {1} {2} {3} ms" -f $fn, $e.responseStatusCode, $e.responseBody, [int]($e.duration * 1000)
}
#  python-hello  200 {"message": "Hello, Ada!", "runtime": "python"} ... ms      ← expected (not run)
#  node-hello    200 {"message":"Hello, Ada!","runtime":"node"} ... ms
#  go-hello      200 {"message":"Hello, Ada!","runtime":"go"} ... ms
```

| Piece | Meaning |
|---|---|
| `@{ ... } \| ConvertTo-Json` | build the JSON body in PowerShell: no quote problems (rule 4) |
| `POST /v1/functions/<id>/executions` | "run this function once"; `path`/`method` are what the function sees as `req` |
| `async = $false` | wait for the answer (with `true` you get an ID and poll) |
| `"{0,-13} {1}" -f ...` | format a line: slot 0 padded to 13 characters |

Run it twice: the second call is much faster. The first one paid the **cold start** (starting
the runtime container); the second hit a **warm** container.

## Step 5. Where does it run?

```powershell
kubectl -n appwrite-builds get jobs,pods                 # one Job per build; kept 15 min (builds.retention)
kubectl -n appwrite-executor get pods                    # appwrite-executor-...  2/2 Running
kubectl -n appwrite-executor exec deploy/appwrite-executor -c dind -- docker ps --format "{{.Names}}  {{.Image}}  {{.Status}}"
#  <project>-<deployment>  openruntimes/python:v5-3.12  Up 40 seconds        ← expected shape (not run)
#  <project>-<deployment>  openruntimes/node:v5-22      Up 35 seconds
#  executor               openruntimes/executor:1.1.2  Up 20 minutes
```

| Piece | Meaning |
|---|---|
| `exec deploy/appwrite-executor -c dind -- docker ps` | run `docker ps` inside the pod's `dind` container: the Docker daemon that holds the runtimes |
| `--format "{{.Names}} ..."` | Docker's Go template; fine in PowerShell because it's one argument without inner double quotes |

So the answer to "where does my function run?" is: **a Docker container, inside a privileged
Docker daemon, inside a pod, inside the kind node container, inside Docker Desktop's VM.** Kubernetes
sees only the executor pod: no pod per function, no per-function `kubectl logs`, no per-function
NetworkPolicy. Wait more than a minute (plus the hourly maintenance pass) and the idle runtime
disappears; the next call is a cold start again.

## Step 6. Write a row

The database first. The guestbook has `setup_tables.py`; `write-row` needs database `hello`, table
`greetings`, column `name`. My PowerShell helper [`setup-hello-table.ps1`](setup-hello-table.ps1)
makes them with the same API routes (it reads `$env:APPWRITE_PROJECT_ID` and `$env:APPWRITE_API_KEY`):

```powershell
& C:\Workspace\aiops-training\heyjobs-labs\day26\setup-hello-table.ps1
#  ready: name                               ← expected (not run)
```

File: `functions/write-row/src/main.py`, the important part:

```python
endpoint = (os.environ.get("APPWRITE_ENDPOINT") or os.environ["APPWRITE_FUNCTION_API_ENDPOINT"]).rstrip("/")
#            ↑ our override (Step 7)               ↑ what Appwrite injects: http://appwrite.localhost/v1
request = urllib.request.Request(
    f"{endpoint}/tablesdb/{db}/tables/{table}/rows",                  # POST a row
    data=json.dumps({"rowId": "unique()", "data": {"name": name}}).encode(),
    headers={
        "x-appwrite-project": os.environ["APPWRITE_FUNCTION_PROJECT_ID"],   # injected by Appwrite
        "x-appwrite-key": context.req.headers.get("x-appwrite-key", ""),    # the per-execution key (B3)
    },
)
# HTTPError → 502 {"error": "database write failed", "status": <code>}
# OSError   → 502 {"error": "cannot reach Appwrite from the runtime", "endpoint": ...}
```

Deploy and call it (the config gives it `scopes: ["rows.write"]`; check the exact scope name in the
console's scope list for your version):

```powershell
appwrite push function --function-id write-row
$body = @{ path = '/'; method = 'POST'; headers = @{ 'content-type' = 'application/json' }; body = '{"name":"Ada"}' } | ConvertTo-Json
(Invoke-RestMethod -Method Post "$AW/functions/write-row/executions" -Headers $H -ContentType application/json -Body $body).responseBody
#  {"error": "cannot reach Appwrite from the runtime", "endpoint": "http://appwrite.localhost/v1"}    ← expected (not run)
```

The inner `body` is a JSON **string** inside the JSON (the function receives it as its request
body). Writing it with single quotes in PowerShell and handing it to `ConvertTo-Json` is safe: no
program call, so nothing strips the quotes.

That 502 is B4 in real life. Next step.

## Step 7. Callback

**7a. Measure, don't guess.** `net-probe` tries DNS + TCP to targets from a function variable (not
from the request, so nobody can use it to scan your network):

```powershell
appwrite push function --function-id net-probe
appwrite functions create-variable --function-id net-probe --key PROBE_TARGETS `
  --value "appwrite.localhost:80,appwrite-api.appwrite.svc.cluster.local:80,traefik.traefik.svc.cluster.local:80,example.com:443"
appwrite push function --function-id net-probe       # variables apply to NEW deployments: redeploy
(Invoke-RestMethod -Method Post "$AW/functions/net-probe/executions" -Headers $H -ContentType application/json `
  -Body (@{ path = '/'; method = 'GET' } | ConvertTo-Json)).responseBody | ConvertFrom-Json | Select-Object -ExpandProperty results
```

What I expect (not run), and why:

| Target | DNS | Connect | Why |
|---|---|---|---|
| `appwrite.localhost:80` | `127.0.0.1` (or fails) | **refused** | "localhost" inside the runtime = the runtime itself |
| `appwrite-api.appwrite.svc.cluster.local:80` | `10.96.x.x` | **timed out** | resolves via cluster DNS, but the executor NetworkPolicy drops private ranges |
| `traefik.traefik.svc.cluster.local:80` | `10.96.133.116` | **timed out** | same policy |
| `example.com:443` | public IP | connected | public addresses are allowed |

A timeout (dropped) versus refused (nobody listening) tells you *which* of the two problems you hit.

**7b. Option A: in-cluster Service + one more door.** File: [`values-callback.yaml`](values-callback.yaml)

```yaml
compute:
  executor:
    networkPolicy:
      extraEgress:                       # appended to the chart's executor egress rules
        - to:
            - namespaceSelector:
                matchLabels: {kubernetes.io/metadata.name: appwrite}     # pods in namespace appwrite ...
              podSelector:
                matchLabels:                                            # ... that are the API
                  app.kubernetes.io/name: appwrite
                  app.kubernetes.io/instance: appwrite
                  app.kubernetes.io/component: api
          ports:
            - {port: 8080, protocol: TCP}  # the API CONTAINER port: the Service maps 80 → 8080, and policies see the pod port
```

```powershell
cd C:\Workspace\aiops-training
helm upgrade appwrite oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 -n appwrite `
  -f day-10-local-platform\platform\appwrite\values-local.yaml -f heyjobs-labs\day26\values-laptop.yaml `
  -f heyjobs-labs\day26\values-callback.yaml --wait --timeout 15m
kubectl -n appwrite-executor get networkpolicy appwrite-executor -o yaml | Select-String -Pattern 'port: 8080' -Context 0,8
cd $HOME\appwrite-lab
appwrite functions create-variable --function-id write-row --key APPWRITE_ENDPOINT --value http://appwrite-api.appwrite.svc.cluster.local/v1
appwrite push function --function-id write-row
(Invoke-RestMethod -Method Post "$AW/functions/write-row/executions" -Headers $H -ContentType application/json -Body $body).responseBody
#  {"id": "...", "name": "Ada"}              ← expected (not run)
```

`helm upgrade` must get **all** the values files again (Helm doesn't remember `-f` files
between commands unless you use `--reuse-values`, which has its own surprises).

I checked with `helm template` that the rule lands in the rendered `appwrite-executor`
NetworkPolicy, and that the chart itself calls the API as `http://appwrite-api.appwrite.svc`
(`_APP_JOBS_ENDPOINT`), and that `_APP_OPTIONS_ROUTER_PROTECTION` is `disabled`, so the API answers
a request whose Host is the Service name.

**7c. Option B: make the default endpoint work.** Leave the function alone; make
`appwrite.localhost` resolve to Traefik inside the cluster (a CoreDNS `rewrite`), and allow egress
to the Traefik pod (port 8000). The Host header is then already right. It's cluster-wide (every
pod's `appwrite.localhost` changes) and touches `kube-system`: more blast radius for a lab. I chose
**A**; the trade-off is in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md) Exercise 4.

## Step 8. Guestbook

The "laptop-built app": an API as one function, data in TablesDB, deployed with the CLI.

```powershell
Copy-Item -Recurse C:\Workspace\aiops-training\day-10-local-platform\platform\appwrite-app $HOME\appwrite-guestbook
cd $HOME\appwrite-guestbook
(Get-Content appwrite.config.json) -replace 'REPLACE_WITH_PROJECT_ID', $env:APPWRITE_PROJECT_ID | Set-Content appwrite.config.json -Encoding Ascii
python setup_tables.py
#  ready: name, message                     ← expected (not run)
appwrite push function --function-id guestbook
```

`setup_tables.py` reads `APPWRITE_ENDPOINT` / `APPWRITE_PROJECT_ID` / `APPWRITE_API_KEY` from the
environment (Step 2), creates database `guestbook`, table `entries`, columns `name` (100) and
`message` (500), treats `409 Conflict` as "already there", then polls until both columns are
`available` (Appwrite creates them asynchronously). It needs the hosts entry from Step 1 (Python
can't resolve `appwrite.localhost` otherwise).

File: `functions/guestbook/src/main.py` routes: `GET /healthz` (answers without touching the store:
for monitors), `GET /entries`, `POST /entries` (validates `name` 1–100 and `message` 1–500, else
400). `store.py` has two stores behind one interface: `MemoryStore` (a list in the warm runtime
container: lost on restart, not shared between containers) and `AppwriteStore` (rows via the REST
API). `STORE=appwrite` switches (Exercise 5).

```powershell
function Invoke-Guestbook($Method, $Path, $Json) {
  $b = @{ path = $Path; method = $Method; async = $false }
  if ($Json) { $b.headers = @{ 'content-type' = 'application/json' }; $b.body = $Json }
  $e = Invoke-RestMethod -Method Post "$AW/functions/guestbook/executions" -Headers $H -ContentType application/json -Body ($b | ConvertTo-Json)
  "$($e.responseStatusCode) $($e.responseBody)"
}
Invoke-Guestbook GET /healthz
Invoke-Guestbook POST /entries '{"name":"Ada","message":"first"}'
Invoke-Guestbook GET /entries
#  200 {"status": "ok"}                                                    ← expected (not run)
#  201 {"id": "1", "name": "Ada", "message": "first"}
#  200 {"entries": [{"id": "1", "name": "Ada", "message": "first"}]}
```

`function Invoke-Guestbook(...) { ... }` is a small PowerShell helper so each call is one line.

## Step 9. Watch it

**Gatus** (Day 21) gets two checks from `appwrite-app/gatus-endpoint.yaml`: `appwrite-api` (GET
`/v1/health/version` through Traefik's Service with `Host: appwrite.localhost`) and
`guestbook-function` (POST an execution of `/healthz`; healthy when the API answers 201 **and**
`[BODY].responseStatusCode == 200`). Replace `PROJECT_ID` and add both under `endpoints:` in your
Gatus config. (Gatus isn't on my cluster right now: reinstall it from Day 21 for Exercise 6.)

**k6** smoke test, in a container. `--add-host appwrite.localhost:host-gateway` makes the name
point at your laptop *inside* the container, so the URL and Host header are right:

```powershell
docker run --rm -i --add-host appwrite.localhost:host-gateway -v "${PWD}\k6:/scripts" grafana/k6 `
  run -e BASE=http://appwrite.localhost:8080/v1 -e "PROJECT=$env:APPWRITE_PROJECT_ID" /scripts/smoke.js
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}\k6:/scripts"` | mount the `k6` folder (braces required: `"$PWD:..."` is a parse error) |
| `-e BASE=... -e PROJECT=...` | k6 variables, read as `__ENV.BASE` in the script |
| thresholds in the script | fail if more than 1% of requests fail or p95 > 1500 ms |

Expected (not run): 2 virtual users for 30 s, each iteration a POST and a GET, checks
`execution created`, `function answered 201`, `list answered 200`, and a green threshold summary.

## Step 10. Production map

| Here (laptop) | In production |
|---|---|
| built-in PostgreSQL StatefulSet | managed Postgres (RDS/Cloud SQL) with backups and PITR |
| built-in Redis | managed Redis (ElastiCache/Memorystore) |
| built-in ClickHouse | ClickHouse Cloud or a sized cluster |
| built-in SeaweedFS | S3 / GCS / R2 bucket with versioning (Exercise 7) |
| executor on privileged DinD | dedicated executor nodes (taints), or Sysbox runtime; Appwrite Cloud |
| `appwrite.localhost:8080`, HTTP | a real domain, TLS from cert-manager, `forceHttps: true`, `routerProtection: true` |
| API key typed into a shell | keys in a secret manager (OpenBao, Day 16), short expiry |
| `execute: ["any"]` | `users` or specific teams; rate limits |
| one replica of everything | HPA on api/worker, PDBs, 2+ executors |

---

# Part D: Clean up

```powershell
helm uninstall appwrite -n appwrite
kubectl delete namespace appwrite appwrite-executor appwrite-builds     # PVCs (= all data) go with them
kubectl -n platform scale deploy/forgejo-runner --replicas=1            # give CI back
Remove-Item -Recurse -Force $HOME\appwrite-lab, $HOME\appwrite-guestbook -ErrorAction SilentlyContinue
Remove-Item Env:\APPWRITE_API_KEY, Env:\APPWRITE_PROJECT_ID -ErrorAction SilentlyContinue
```

And in an **admin** PowerShell, remove the hosts line:

```powershell
(Get-Content C:\Windows\System32\drivers\etc\hosts) | Where-Object { $_ -notmatch 'appwrite\.localhost' } |
  Set-Content C:\Windows\System32\drivers\etc\hosts -Encoding Ascii
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `getaddrinfo ENOTFOUND appwrite.localhost` (CLI) / `getaddrinfo failed` (Python) / *remote name could not be resolved* (PowerShell) | Windows' resolver doesn't do `*.localhost` | hosts-file entry (Step 1a); or `127.0.0.1:8080` + `Host` header for Invoke-RestMethod |
| `helm install`: pods `Pending`, `Insufficient memory` | ~4 Gi of requests on an 8 GB node | Part A: runner to 0, `values-laptop.yaml`, stop other clusters |
| executor pod not Ready for many minutes | pulling every runtime image inside DinD | wait; list fewer runtimes; `kubectl -n appwrite-executor logs deploy/appwrite-executor -c dind` |
| `appwrite.ps1 cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| CLI logs in to `cloud.appwrite.io` | no `--endpoint` | `appwrite login --endpoint http://appwrite.localhost:8080/v1` |
| `Runtime not supported` on push | runtime missing from `compute.functionsRuntimes` | add it to the values, `helm upgrade` (with all `-f` files) |
| build fails for `go-hello`: missing go.sum entry | the course omits `go.sum` | `go mod tidy` in the folder before pushing |
| `write-row` → 502 `cannot reach Appwrite from the runtime` | callback problem (B4) | Step 7, option A |
| `write-row` → 502 `database write failed`, `status: 401` | the function's scopes miss `rows.write` | add the scope, redeploy |
| `write-row` → 502 `status: 404` | database/table/column don't exist | `setup-hello-table.ps1` |
| new function variable has no effect | variables apply to new deployments | `appwrite push function` again |
| JSON body arrives broken / `Invalid JSON` | quotes stripped by PowerShell 5.1 | build bodies with `@{...} \| ConvertTo-Json` |
| `The token '&&' is not a valid statement separator` | Windows PowerShell 5.1 | `A; if ($?) { B }` |
| execution status `failed`, *Operation timed out* | ran longer than `timeout` | Exercise 2; raise `timeout` or go async |

---

# Part F: Cheat sheet

```powershell
# install / upgrade (always pass every values file)
helm upgrade --install appwrite oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 -n appwrite --create-namespace `
  -f day-10-local-platform\platform\appwrite\values-local.yaml -f heyjobs-labs\day26\values-laptop.yaml --wait --timeout 15m
helm show values oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 > $env:TEMP\appwrite-values.yaml
curl.exe -s http://appwrite.localhost:8080/v1/health/version

# CLI
appwrite login --endpoint http://appwrite.localhost:8080/v1
appwrite push function --function-id ID
appwrite functions create-execution --function-id ID --path "/?name=Ada" --method GET
appwrite functions create-variable --function-id ID --key K --value V      # then push again
appwrite functions list-deployments --function-id ID
appwrite functions update-function-deployment --function-id ID --deployment-id DEP   # roll back / forward

# execute over HTTP (function allows "any")
$H = @{ 'X-Appwrite-Project' = $env:APPWRITE_PROJECT_ID }
Invoke-RestMethod -Method Post http://appwrite.localhost:8080/v1/functions/ID/executions -Headers $H `
  -ContentType application/json -Body (@{ path = '/'; method = 'GET' } | ConvertTo-Json)

# where it runs
kubectl -n appwrite-builds get jobs
kubectl -n appwrite-executor exec deploy/appwrite-executor -c dind -- docker ps
```
