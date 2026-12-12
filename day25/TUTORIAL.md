# Day 25 tutorial: an internal platform for hosting apps and APIs

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

In many companies, getting a new service online means tickets: one for a repo, one for a database,
one for DNS, one for monitoring, and a week of waiting. Each team then runs its own copy of
Postgres, slightly differently, unpatched. This day builds the alternative a platform team offers:
a **paved road**. One command creates a new app from a **golden-path template** (tests, CI,
hardened Deployment, ingress, NetworkPolicy, health checks, docs and ADRs already in place); one
command gives it its **own database and role on a shared Postgres**, with credentials delivered as a
Secret. You also take inventory of duplicated data services and consolidate them, and look at
**Appwrite** as a self-hosted backend-as-a-service. Afterwards you can create, deploy and provision
an app in minutes, explain the isolation between tenants on shared infrastructure, and argue when a
team should get a dedicated database instead.

Learning objectives:

- explain "paved road" / golden path vs tickets, and what a template must contain;
- create an app with `platform.ps1 new` (Python or Go, optionally with a Flagger canary) and deploy it;
- run shared Postgres, object storage (SeaweedFS) and NATS for many apps;
- provision a per-app database + role + Secret, idempotently, with a connection limit;
- prove tenant isolation (`REVOKE ALL ... FROM PUBLIC`) and see a noisy neighbour;
- inventory and consolidate duplicated databases;
- judge shared vs dedicated vs managed, in writing (ADRs).

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8.3 GB), kind cluster
`kind-ai-ops-training` (one node). Nothing was applied to the cluster (it was shared with other work
that day). What I ran: my `platform.ps1 new` (Python app with `-Database`, Go app with `-Canary`:
files, placeholders and labels checked, real output in Step 2); my `provision-db.ps1` **against a
local `postgres:17-alpine` container** (database, role, connection limit, `REVOKE ... FROM PUBLIC`,
the isolation error, the connection-limit error and a pgbench noisy-neighbour run: real outputs in
Steps 5–6 and the homework); and the Appwrite function tests (`guestbook` 4, `net-probe` 3,
`python-hello` 3, `write-row` 4 passed). Not run: the shared services, Appwrite and the
consolidation in the cluster; the Go template's `go test` (written, not compiled). Those outputs
are marked **expected (not run)**.

**All commands are for Windows PowerShell 5.1.** The course's `platform` script and the
`shared-services/bin/*.sh` helpers are Bash ("Run it from Git Bash or WSL"): I ported the ones
this day needs to PowerShell ([`platform.ps1`](platform.ps1), [`provision-db.ps1`](provision-db.ps1)).
Course files live in `C:\Workspace\aiops-training\day-10-local-platform\platform`; I never edit
them.

**Time:** about 3 hours (plus 1 hour for the optional Appwrite part). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The golden-path template, file by file](#step-1-the-template)
  - [Step 2. `platform.ps1 new`](#step-2-platform-new)
  - [Step 3. Test, build, deploy the new app](#step-3-deploy)
  - [Step 4. The shared data services](#step-4-shared-services)
  - [Step 5. A database for the app](#step-5-provision-db)
  - [Step 6. Isolation between tenants](#step-6-isolation)
  - [Step 7. Inventory and consolidation](#step-7-consolidation)
  - [Step 8. Appwrite (optional, heavy)](#step-8-appwrite)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Days 7 and 10 (Traefik, Forgejo); Day 22's Flux/Flagger only if you use `-Canary`; Day 24's
  ideas (restricted namespaces, non-root images).
- `kubectl`, `kind`, `docker`, `git`, `python`. No `jq`, `sed`, `openssl` or `bash` needed: the
  PowerShell versions use `ConvertFrom-Json`, `.Replace()` and .NET's random generator.
- `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` once, if scripts are blocked.

### A1. Memory

| What | Requests / limits (from the manifests) |
|---|---|
| shared Postgres | 128 Mi / 512 Mi |
| SeaweedFS | 128 Mi / 1 Gi |
| NATS | 64 Mi / 256 Mi |
| a template app (2 replicas) | 2 × 64 Mi / 128 Mi |
| consolidation "before" (3 × Postgres) | 3 × 128 Mi, no limit |
| **Appwrite** (optional) | many pods (API, workers, executor, MariaDB, Redis, ...): **several GB**, see Step 8 |

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0          # the runner first
kubectl -n platform get deploy                                        # nexus 0/0
kubectl -n flagger-system scale deploy --all --replicas=0             # if Day 22 is still running and you don't need canaries
docker stats --no-stream
```

Don't run Appwrite together with everything else on 8 GB.

---

# Part B: The ideas

## B1. Tickets vs a paved road

```
 TICKETS                                   PAVED ROAD
 "I need a repo"     → wait               platform.ps1 new orders-api -Database
 "I need a database" → wait                 → repo files: app, tests, CI, Dockerfile, k8s/, docs/, ADRs
 "I need DNS/TLS"    → wait                 → platform.ps1 db orders-api → database + role + Secret
 "add monitoring"    → forgotten            → push; Flux deploys; Gatus checks /readyz
 every team: its own way, its own Postgres  every app: the same shape, shared and patched services
```

The road is **optional but easier** than going off-road: that's what makes people use it. It
encodes the earlier days: non-root image (24), restricted namespace (24), probes (21), canary (22),
Renovate (23), NetworkPolicy (6), docs and ADRs.

## B2. Shared, dedicated, managed

| | Shared server, DB per app | Dedicated server per app | Managed service (RDS, Cloud SQL) |
|---|---|---|---|
| Cost | lowest | ×N servers, each mostly idle | pay per instance, no ops |
| Isolation | logical (roles, `REVOKE`), **shared CPU/memory/connections** | process-level | instance-level |
| Patching | once, for everyone | N times (often never) | the provider |
| Noisy neighbour | yes (Step 6) | no | no |
| Blast radius of an outage | everyone on it | one app | one app |

Shared is right for many small apps; dedicated/managed for strict compliance or heavy load
(Homework 4).

---

# Part C: The walkthrough

```powershell
$P      = 'C:\Workspace\aiops-training\heyjobs-labs\day25\platform.ps1'
$COURSE = 'C:\Workspace\aiops-training\day-10-local-platform\platform'
$APPS   = 'C:\Workspace\aiops-training\heyjobs-labs\apps'          # where new apps go (outside the course repo)
```

`& $P ...` runs the script whose path is in `$P` (`&` = "call this"). Re-set these three lines in
a new window.

## Step 1. The template

`app-template/` (in `$COURSE`), with `__APP__` as the placeholder for the app's name:

| File | What it gives the app |
|---|---|
| `app.py` | Flask starter: `/` (replace me), `/healthz` (process alive), `/readyz` (can serve: checks the DB **only if** `PGHOST` is set), `/version` (`APP_VERSION`, `GIT_SHA`) |
| `tests/test_app.py` | `/healthz`, `/readyz`, `/version` without a DB; `/readyz` is 503 when `PGHOST` points nowhere |
| `requirements.txt` | `flask==3.1.3`, `psycopg2-binary==2.9.10` (exact pins) |
| `Dockerfile` | `python:3.12-slim`, deps first, `USER 10001:10001`, build args for version/sha (digest pinning left to you: Day 24) |
| `.forgejo/workflows/ci.yaml` | `test` on every push/PR; a `docs` gate on PRs using a builder image from Nexus (Day 28) |
| `renovate.json` | `config:recommended` + `docker:pinDigests`, Monday mornings |
| `k8s/namespace.yaml` | namespace `__APP__`, **`pod-security.kubernetes.io/enforce: restricted`**, `platform/owner` label |
| `k8s/deployment.yaml` | 2 replicas; startup/liveness/readiness probes; `runAsNonRoot`, `runAsUser: 10001`, seccomp, no SA token, read-only root FS + `/tmp` emptyDir; requests/limits |
| `k8s/service.yaml`, `k8s/ingressroute.yaml` | Service port 80 → `http`; `__APP__.localhost` through Traefik |
| `k8s/networkpolicy.yaml` | default deny; allow Traefik in on 8080; allow DNS out and `platform-data` out on 5432/8333/4222 |
| `gatus-endpoint.yaml` | a Gatus check on `/readyz` (Day 21) |
| `docs/` | `api.md`, `architecture.md` (mermaid), `runbook.md`, `adr/0000-template.md`, `adr/0001-record-architecture-decisions.md` |
| `README.md` | owner, URL, health endpoints, runbook link, how it's deployed |

Note what's **not** in `deployment.yaml`: no `envFrom` for the database Secret. You add it when the
app gets a database (Step 5).

## Step 2. `platform.ps1 new`

The course's `platform new` copies the template, replaces `__APP__` with `sed`, and labels the
namespace `platform/uses-data: "true"` when you ask for a DB or bucket. My PowerShell version does
the same, plus Homework 1's `-Lang go` and `-Canary`:

```powershell
& $P help
& $P new orders-api -Dir $APPS -Database
& $P new stock-api  -Dir $APPS -Lang go -Canary
```

Real output (2026-12-11, into a temp folder):

```
created ...\orders-api  (lang: python)
next: cd ...\orders-api; python -m venv .venv; .\.venv\Scripts\Activate.ps1; pip install -r requirements.txt pytest; pytest -q
next: platform.ps1 db orders-api
created ...\stock-api  (lang: go, canary)
next: cd ...\stock-api; docker run --rm -v "${PWD}:/src" -w /src golang:1.23 go test ./...
```

and an invalid name is refused: `invalid app name 'Bad'. See: platform.ps1 help`. The Python app's
`k8s\namespace.yaml` got the extra label (real):

```yaml
  labels:
    pod-security.kubernetes.io/enforce: restricted
    platform/owner: replace-me
    platform/uses-data: "true"
```

How `platform.ps1 new` works:

| Piece | Meaning |
|---|---|
| `param([string] $Command, [string] $Name, [string] $Dir = '.', [ValidateSet('python','go')] $Lang, [switch] $Database, ...)` | named options like `-Dir`; `ValidateSet` refuses anything else; `[switch]` = an on/off flag |
| `-cmatch '^[a-z][a-z0-9-]{1,30}$'` | the course's name rule; **`-cmatch`** is case-sensitive (`-match` would accept `Bad`) |
| `Copy-Item -Recurse (Join-Path $Template '*') $dest` + a second copy of `.*` items | `*` doesn't include hidden dot-files in `Copy-Item`; `.gitignore`, `.dockerignore`, `.forgejo` need the second line |
| `[IO.File]::ReadAllText` / `.Replace('__APP__', $Name)` / `WriteAllText` | the `sed -i` part: plain text replace, **no BOM**, line endings untouched. `.Replace()` is literal (no regex surprises) |
| `-Lang go` | removes `app.py`, `requirements.txt`, `tests\`, `Dockerfile`, `.dockerignore`; copies `template-extras\lang-go\` (`main.go`, `main_test.go`, `go.mod`, a distroless `Dockerfile`, a Go CI workflow) |
| `-Canary` | adds `template-extras\canary\k8s\canary.yaml`, replaces `ingressroute.yaml` with the `TraefikService` variant, deletes `service.yaml` (Flagger owns it) |
| `-Database` | why not `-Db`? I first wrote `-Db`, and PowerShell refused: *The parameter 'Db' cannot be specified because it conflicts with the parameter alias of the same name for parameter 'Debug'*. Every script with `param()` gets `-Debug` (alias `-db`) for free |

Check: no placeholder left anywhere (real: 0):

```powershell
@(Select-String -Path (Get-ChildItem -Recurse -File -Force $APPS\orders-api).FullName -Pattern '__APP__' -SimpleMatch).Count
```

## Step 3. Test, build, deploy the new app

```powershell
cd $APPS\orders-api
docker run --rm -v "${PWD}:/src" -w /src python:3.12-slim sh -c "pip install -q -r requirements.txt pytest && python -m pytest -q -p no:cacheprovider"
#  ..                                                                       [100%]
#  2 passed                                                       (expected)
docker build -t localhost:30500/orders-api:0.1.0 --build-arg APP_VERSION=0.1.0 .
kind load docker-image localhost:30500/orders-api:0.1.0 --name ai-ops-training     # or docker push, with Nexus up
kubectl apply -f k8s\
kubectl -n orders-api rollout status deploy/orders-api
curl.exe -s http://orders-api.localhost:8080/version
#  {"git_sha":"unknown","version":"0.1.0"}                        (expected)
```

| Piece | Meaning |
|---|---|
| `kubectl apply -f k8s\` | apply every file in the folder (namespace first: kubectl sorts by name, `namespace.yaml` comes after `ingressroute.yaml`... so the first apply may complain that the namespace doesn't exist yet: run it twice, or apply `k8s\namespace.yaml` first) |
| `kind load docker-image` | Day 23 Step 7: no registry needed for a tag that isn't `latest` |

The README says "first time only; afterwards, change the tag in the config repo": the GitOps way is
to copy `k8s\` into `hello-config\apps\orders-api\` with a `kustomization.yaml` and a Flux
Kustomization (Day 22 Homework 2).

The Go app (not run; `golang:1.23` is ~1.2 GB):

```powershell
cd $APPS\stock-api
docker run --rm -v "${PWD}:/src" -w /src golang:1.23 sh -c "go vet ./... && go test -cover ./..."
docker build -t localhost:30500/stock-api:0.1.0 .
```

## Step 4. The shared data services

`$COURSE\shared-services\` (applied with kustomize: `kustomization.yaml` lists the five files):

| File | Object(s) | Notes |
|---|---|---|
| `00-namespace.yaml` | ns `platform-data`, PSA **restricted** | |
| `postgres.yaml` | StatefulSet `postgres` (`postgres:17-alpine`, UID 70, 2 Gi PVC) + Service | admin password from Secret `postgres-admin`; one replica, no backups: learning only (production: CloudNativePG or managed) |
| `seaweedfs.yaml` | StatefulSet `seaweedfs` (`chrislusf/seaweedfs:4.48`, S3 on 8333, 5 Gi) | MinIO's community repo is archived, so SeaweedFS; it writes its S3 identity file from Secret `seaweedfs-admin` at start |
| `nats.yaml` | StatefulSet `nats` (`nats:2.11-alpine`, JetStream, 1 Gi) | one account for the lab |
| `networkpolicy.yaml` | only namespaces labelled `platform/uses-data: "true"` may connect, on 5432/8333/4222 | the label `-Database` adds |

**Secrets first.** The course's `bin/create-secrets.sh` uses `openssl rand`; in PowerShell:

```powershell
function New-Hex([int] $bytes) {
  $b = New-Object byte[] $bytes
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
  -join ($b | ForEach-Object { $_.ToString('x2') })
}
kubectl apply -f $COURSE\shared-services\00-namespace.yaml
kubectl -n platform-data get secret postgres-admin 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { kubectl -n platform-data create secret generic postgres-admin "--from-literal=POSTGRES_PASSWORD=$(New-Hex 24)" }
kubectl -n platform-data get secret seaweedfs-admin 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { kubectl -n platform-data create secret generic seaweedfs-admin "--from-literal=s3-access-key=$(New-Hex 8)" "--from-literal=s3-secret-key=$(New-Hex 24)" }
```

| Piece | Meaning |
|---|---|
| `RandomNumberGenerator...GetBytes` | cryptographic random bytes (`Get-Random` is **not** for secrets) |
| `.ToString('x2')` | each byte as two hex digits: 24 bytes → 48 characters (= `openssl rand -hex 24`) |
| `get secret ... 2>$null`, then `$LASTEXITCODE` | "does it exist?" without printing an error; create only if not. **Don't** recreate `postgres-admin` later: the password inside an existing database wouldn't change |
| `"--from-literal=K=$(New-Hex 24)"` | the value is generated inline and never printed or stored in history |

Then the services:

```powershell
kubectl apply -k $COURSE\shared-services
kubectl -n platform-data rollout status sts/postgres --timeout=300s
kubectl -n platform-data get pods,svc,pvc
#  pod/nats-0        1/1 Running
#  pod/postgres-0    1/1 Running
#  pod/seaweedfs-0   1/1 Running                                       (expected)
```

`-k DIR` = build the folder with kustomize, then apply.

## Step 5. A database for the app

`bin/provision-db.sh` (Bash) → my [`provision-db.ps1`](provision-db.ps1), with Homework 2's
connection limit. The SQL it sends to `psql` in `sts/postgres` (dry run, real output):

```powershell
& $P db orders-api -DryRun
```

```
-- would run against sts/postgres in namespace platform-data:
\set ON_ERROR_STOP on
\set db 'orders_api'
\set role 'orders_api'
\set pw '***'
\set connlimit 20
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'role', :'pw')
 WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role') \gexec
SELECT format('ALTER ROLE %I PASSWORD %L', :'role', :'pw') \gexec
SELECT format('ALTER ROLE %I CONNECTION LIMIT %s', :'role', :connlimit) \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'role')
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db') \gexec
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'db') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'db', :'role') \gexec
-- would create Secret orders-api-db in namespace orders-api with PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD
```

Line by line:

| Line | Meaning |
|---|---|
| `\set ON_ERROR_STOP on` | psql stops at the first error (and exits non-zero) |
| `\set db 'orders_api'` | a psql variable. Dashes become underscores: `orders-api` isn't a nice SQL identifier |
| `SELECT format('CREATE ROLE %I ... %L', :'role', :'pw') WHERE NOT EXISTS (...) \gexec` | build the SQL text, then `\gexec` **runs** each result row as a statement. `%I` quotes an identifier, `%L` a literal: no SQL injection through names or passwords. `WHERE NOT EXISTS` = only the first time (idempotent) |
| `ALTER ROLE ... PASSWORD` | always: re-running keeps role and Secret in sync |
| `ALTER ROLE ... CONNECTION LIMIT 20` | Homework 2: the role may hold at most 20 connections (why 20: comment in the script) |
| `CREATE DATABASE ... OWNER role` | the app's role owns its database |
| `REVOKE ALL ON DATABASE ... FROM PUBLIC` | **the isolation line**: by default every role may connect to every database (`PUBLIC` has CONNECT). This removes that |
| `GRANT CONNECT ... TO role` | only the owner role connects |

The password: read back from the existing Secret if there is one (so re-runs don't break a running
app), else 32 random hex characters; it reaches psql through **stdin** (`Get-Sql $password |
kubectl exec -i ... psql -f -`), never as a command-line argument (visible in process lists).

Run it for real, then give the app the Secret:

```powershell
& $P db orders-api
#  database 'orders_api' ready (connection limit 20); Secret orders-api/orders-api-db created or updated   (expected)
```

The template's Deployment doesn't read it yet. Add `envFrom` with a patch **file** (JSON patches on
the command line break in 5.1):

```powershell
@'
spec:
  template:
    spec:
      containers:
        - name: app
          envFrom:
            - secretRef: {name: orders-api-db}
'@ | Set-Content -Encoding ascii $env:TEMP\envfrom.yaml
kubectl -n orders-api patch deploy orders-api --patch-file $env:TEMP\envfrom.yaml
kubectl -n orders-api rollout status deploy/orders-api
curl.exe -s http://orders-api.localhost:8080/readyz
#  {"status":"ready"}       ← now it really connects to Postgres (expected)
```

(Better: put the same `envFrom` in `k8s\deployment.yaml` and commit it. psycopg2 reads `PGHOST`,
`PGUSER`, ... from the environment by itself, which is why `psycopg2.connect()` in `app.py` has no
arguments.) On a CNI that enforces NetworkPolicy, `/readyz` only works because of the
`platform/uses-data` label.

## Step 6. Isolation between tenants

I tested the SQL above against a local `postgres:17-alpine` container (`provision-db.ps1 -LocalContainer`,
a testing switch that uses `docker exec` instead of `kubectl exec`). Real output, 2026-12-11:

```
rolname | rolconnlimit          datname |      datacl
--------+-------------          --------+-------------------
beta    |            2          beta    | {beta=CTc/beta}
alpha   |           20          alpha   | {alpha=CTc/alpha}
```

`datacl` lists who may do what: `beta=CTc/beta` = role beta may **C**reate, **T**emp, **c**onnect,
granted by beta. A database with default privileges would also show `=Tc/...` (empty name =
`PUBLIC`): it's gone.

Role `alpha` trying database `beta` (real):

```
psql: error: connection to server at "127.0.0.1", port 5432 failed: FATAL:  permission denied for database "beta"
DETAIL:  User does not have CONNECT privilege.
```

The connection limit (beta set to 2, two sessions open, a third tries; real):

```
psql: error: connection to server at "127.0.0.1", port 5432 failed: FATAL:  too many connections for role "beta"
```

The same checks on the cluster are Homework 3. And the limit of sharing: one tenant's heavy query
slowed another tenant's reads about **3×** in my test (Homework 5): roles isolate **data**, not
**CPU**.

## Step 7. Inventory and consolidation

The "before" picture: three teams, three private Postgres servers, each with the password
`password` in plain YAML (`consolidation/team-postgres.yaml.tpl`). The course's `before.sh` uses
`sed`; in PowerShell:

```powershell
$tpl = Get-Content -Raw $COURSE\consolidation\team-postgres.yaml.tpl
foreach ($team in 'alpha', 'beta', 'gamma') { $tpl.Replace('__TEAM__', $team) | kubectl apply -f - }
```

Inventory (`inventory.sh` needs jq and `column`; `platform.ps1 inventory` is the port):

```powershell
& $P inventory
```

Expected (not run):

```
== StatefulSets and Deployments whose image looks like a datastore
KIND        NAMESPACE     NAME       IMAGE
Deployment  team-alpha    db         postgres:17-alpine
Deployment  team-beta     db         postgres:17-alpine
Deployment  team-gamma    db         postgres:17-alpine
StatefulSet platform-data nats       nats:2.11-alpine
StatefulSet platform-data postgres   postgres:17-alpine
StatefulSet platform-data seaweedfs  chrislusf/seaweedfs:4.48
== Persistent volume claims
...
== Memory requested by datastore-looking pods (MiB, rough)
704
```

Three servers that each do almost nothing, each to patch, back up and monitor, each with a weak
password. **Consolidate**: one database + role per team on the shared server, move the data, delete
the old server:

```powershell
foreach ($team in 'alpha', 'beta', 'gamma') {
  $env:APP_NS = "team-$team"                       # put the Secret in the team's namespace
  & 'C:\Workspace\aiops-training\heyjobs-labs\day25\provision-db.ps1' $team
}
Remove-Item Env:\APP_NS

# move alpha's data, entirely inside the cluster (no PowerShell pipe in the middle: see the note)
kubectl -n platform-data exec sts/postgres -- sh -c "PGPASSWORD=password pg_dump --no-owner --no-privileges -h db.team-alpha.svc.cluster.local -U postgres alpha | psql -X -q -U alpha -d alpha"
```

| Piece | Meaning |
|---|---|
| `$env:APP_NS = 'team-alpha'` | `provision-db.ps1` puts the Secret in that namespace (the app runs there) |
| `pg_dump ... -h db.team-alpha.svc...` | dump from the old server, over the cluster network, from inside the shared Postgres pod |
| `--no-owner --no-privileges` | don't try to recreate the old owner (`postgres`) and grants |
| `\| psql -U alpha -d alpha` | restore **as the app role**, so it owns the tables (local socket inside the pod, no password needed there) |
| why not `kubectl exec ... pg_dump \| kubectl exec -i ... psql` from PowerShell | Windows PowerShell 5.1 re-encodes text passing between two programs (ASCII by default): any non-ASCII character in the data turns into `?`. Keep binary-ish pipes inside one container's shell |

Then switch each team's app to the new Secret (`envFrom: team-alpha/alpha-db`), check it, and
delete the old servers:

```powershell
foreach ($team in 'alpha', 'beta', 'gamma') { $tpl.Replace('__TEAM__', $team) | kubectl delete --ignore-not-found -f - }
```

(Careful: the template also contains the `team-*` **Namespace**, so this deletes the namespaces,
including the Secrets you just created there. In a real migration you'd delete only the old
Deployment and Service.)

## Step 8. Appwrite (optional, heavy)

Appwrite is an open-source backend-as-a-service (auth, databases, storage, functions). The course
installs it with its Helm chart (`appwrite/values-local.yaml`):

```yaml
appwrite:
  domain: appwrite.localhost            # browsers resolve *.localhost
  certificatesEmail: student@example.com
  forceHttps: false                     # no TLS locally
  config:
    _APP_COMPUTE_CPUS: 1                # cap what one function may use...
    _APP_COMPUTE_MEMORY: 512            # ...so one runtime can't take the executor pod
ingress: {enabled: true, className: traefik}
compute:
  functionsRuntimes: [node-22, python-3.12, go-1.26]   # the executor pulls an image PER runtime before it's ready
  sitesRuntimes: [static-1, node-22]
browser: {enabled: false}               # saves memory (only renders Site preview screenshots)
```

```powershell
helm install appwrite oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 `
  --namespace appwrite --create-namespace -f $COURSE\appwrite\values-local.yaml --wait --timeout 15m
```

(`--version 2.1.0` = `APPWRITE_CHART_VERSION` in `tools/versions.env`. **Not run**: with
Forgejo, Traefik and the shared services, my 8 GB Docker VM can't hold Appwrite's API, workers,
executor, database and cache as well. Stop everything else first, or skip it.)

What does run without Appwrite: the function tests. Each function folder has a `tests/fakectx.py`
that imitates the Open Runtimes context object, so `main(context)` can be called in a test. Run
**per folder** (from the parent folder pytest finds two modules named `test_main` and stops):

```powershell
foreach ($d in "$COURSE\appwrite-app\functions\guestbook", "$COURSE\appwrite-functions\net-probe", "$COURSE\appwrite-functions\python-hello", "$COURSE\appwrite-functions\write-row") {
  Push-Location $d; python -m pytest -q -p no:cacheprovider; Pop-Location
}
#  4 passed / 3 passed / 3 passed / 4 passed            ← real (2026-12-11, on a temp copy)
```

`Push-Location`/`Pop-Location` = `cd` there and back (Bash: `pushd`/`popd`).

---

# Part D: Clean up

```powershell
kubectl delete ns orders-api stock-api --ignore-not-found
foreach ($team in 'alpha', 'beta', 'gamma') { kubectl delete ns "team-$team" --ignore-not-found }
kubectl delete -k $COURSE\shared-services            # services + namespace; PVCs (the data) go with the namespace
helm uninstall appwrite -n appwrite; kubectl delete ns appwrite      # only if you installed it
Remove-Item -Recurse -Force $APPS -ErrorAction SilentlyContinue      # the generated apps (keep them if you'll push them)
Remove-Item $env:TEMP\envfrom.yaml -ErrorAction SilentlyContinue
kubectl -n platform scale deploy/forgejo-runner --replicas=1
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `./platform`: WSL error, or *bash: not found* | Bash script; `bash` in PowerShell = WSL | `platform.ps1` |
| *The parameter 'Db' cannot be specified because it conflicts with the parameter alias of the same name for parameter 'Debug'* | `-db` is reserved (alias of `-Debug`) in every PowerShell script | it's `-Database` in `platform.ps1` |
| `platform.ps1 new` accepts `Orders` | `-match` is case-insensitive | the script uses `-cmatch` |
| New app lacks `.gitignore` / `.forgejo` | `Copy-Item dir\*` skips dot-files | the script copies `.*` separately |
| `kubectl apply -f k8s\`: *namespaces "x" not found* | files applied in name order, namespace after others | apply `k8s\namespace.yaml` first, or run twice |
| Pods rejected in the app namespace | PSA restricted (Day 24) | the template is compliant; your changes must stay so |
| `/readyz` 503 after `platform db` | the Deployment doesn't read the Secret | add `envFrom` (Step 5) |
| `/readyz` 503 with `envFrom` | NetworkPolicy: namespace missing `platform/uses-data: "true"` | `kubectl label ns APP platform/uses-data=true` (or `new -Database`) |
| *permission denied for database* | that's the isolation working (or the wrong `PGUSER`) | check the Secret's `PGDATABASE`/`PGUSER` match |
| *too many connections for role* | the connection limit (Homework 2) | fix the app's pool size, or raise `-ConnectionLimit` on purpose |
| Restored data shows `?` instead of `é` | PowerShell 5.1 re-encoded a pipe between two programs | dump/restore inside one container (Step 7) |
| `create secret postgres-admin` again → app logins fail | a new admin password doesn't change the one inside the existing DB | never recreate it; the check in Step 4 prevents that |
| `pytest` from `appwrite-app\`: *3 errors during collection* | duplicate test module names across folders | run per function folder |
| Appwrite pods `Pending`/OOM | not enough memory | skip it, or stop everything else |

---

# Part F: Cheat sheet

```powershell
$P = 'C:\Workspace\aiops-training\heyjobs-labs\day25\platform.ps1'
& $P new NAME -Dir DIR [-Lang go] [-Canary] [-Database]
& $P db NAME [-DryRun]
& $P inventory

# shared services
kubectl apply -k C:\Workspace\aiops-training\day-10-local-platform\platform\shared-services
kubectl -n platform-data exec -it sts/postgres -- psql -U postgres -c '\l'           # databases + access privileges
kubectl -n platform-data exec -it sts/postgres -- psql -U postgres -c 'SELECT rolname, rolconnlimit FROM pg_roles WHERE rolcanlogin'

# read a Secret value
$b64 = kubectl -n APP get secret APP-db -o jsonpath='{.data.PGUSER}'
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))

# random secret material (instead of openssl rand -hex N)
$b = New-Object byte[] 24; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b); -join ($b | % { $_.ToString('x2') })
```
