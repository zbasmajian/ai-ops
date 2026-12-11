# LEARNING: Appwrite hands-on (Day 26)

A reference for Day 26: Appwrite on kind with Helm, **Functions** in three languages, where they
really run, writing rows with the function's own key, the **callback** problem, and the guestbook
app built and shipped from the laptop with the CLI. Companion to `day04/LEARNING.md` (Appwrite with
the Docker installer) and `day10` (the platform). Written for future me, in PowerShell.

---

## 0. Tools

| Tool | How I get it | Notes |
|---|---|---|
| **Helm** | already installed (v4.3.2) | OCI charts need no `helm repo add`: `oci://ghcr.io/appwrite/charts/appwrite` |
| **Appwrite CLI** | `npm install -g appwrite-cli` (29.0.0 on 2026-12-11) | it's a Node program: needs the **hosts entry** for `appwrite.localhost` |
| **Node / npm** | `C:\Users\...\node-v26...` | `npm test` for `node-hello` |
| **Python 3.12** + venv | `python -m venv .venv; .\.venv\Scripts\Activate.ps1` | pytest for the Python functions |
| **Go** | `winget install GoLang.Go` | only for `go mod tidy` (the course has no `go.sum`) |
| **k6** | `grafana/k6` container | `--add-host appwrite.localhost:host-gateway` |

The hosts entry (admin PowerShell, once): `Add-Content C:\Windows\System32\drivers\etc\hosts "`n127.0.0.1 appwrite.localhost"`.
Browsers and `curl.exe` resolve `*.localhost` themselves; **Node, Python and PowerShell don't**.

---

## 1. Install and size

```powershell
helm upgrade --install appwrite oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 -n appwrite --create-namespace `
  -f day-10-local-platform\platform\appwrite\values-local.yaml -f heyjobs-labs\day26\values-laptop.yaml --wait --timeout 15m
```

- Three namespaces: `appwrite` (everything), `appwrite-executor` (privileged DinD that runs the
  functions), `appwrite-builds` (a Job per build).
- ~15 workloads, **~4.3 Gi of memory requests** with the course values (from `helm template`);
  ~3.7 Gi with my `values-laptop.yaml` (exiftool + test pods off, executor 512 Mi).
- Before installing: `kubectl -n platform scale deploy/forgejo-runner --replicas=0`. Nexus is
  already at 0.
- `helm upgrade` needs **every** `-f` file again. Later files win.
- The executor is Ready only after it pulled **all** runtime images in `functionsRuntimes`: list
  only what I use.

---

## 2. Functions: the contract

```python
def main(context):                       # Python: main(context)
    context.req.path / .method / .query / .headers / .body_json
    context.log("...")                   # → execution logs
    return context.res.json({...}, 201)  # or .text("...")
```

Node: `export default async ({ req, res, log }) => ...`. Go: `func Main(Context openruntimes.Context) openruntimes.Response`.
PHP: the file `return function ($context) { ... };`. Same shape everywhere.

- **Test without Appwrite**: a fake context (`tests/fakectx.py`, a JS object, a PHP anonymous class).
- `appwrite.config.json` describes functions: `$id`, `runtime`, `path`, `entrypoint`, `commands`
  (build), `execute` (who may call), `timeout`, `scopes`, `ignore`.
- Variables (`create-variable`) only reach **new** deployments: push again.

```powershell
appwrite push function --function-id ID                                     # deploy (build + activate)
appwrite functions create-execution --function-id ID --path "/?name=Ada" --method GET
appwrite functions list-deployments --function-id ID
appwrite functions update-function-deployment --function-id ID --deployment-id DEP   # rollback = activate an older one
```

Executing over HTTP from PowerShell (body built with `ConvertTo-Json`, never a quoted JSON string
to a program):

```powershell
Invoke-RestMethod -Method Post "$AW/functions/ID/executions" -Headers @{ 'X-Appwrite-Project' = $env:APPWRITE_PROJECT_ID } `
  -ContentType application/json -Body (@{ path = '/entries'; method = 'GET' } | ConvertTo-Json)
```

---

## 3. Where it really runs

```
 Docker Desktop VM ─▶ kind node container ─▶ pod appwrite-executor (ns appwrite-executor)
                                              └─ container "dind" (privileged Docker daemon)
                                                  └─ one container per active runtime (openruntimes/python:v5-3.12 ...)
```

`kubectl -n appwrite-executor exec deploy/appwrite-executor -c dind -- docker ps` shows them.
Kubernetes sees one pod, not one per function: no per-function logs, limits or policies from
Kubernetes. Idle 60 s + the hourly maintenance pass → container removed → next call is a cold start.

---

## 4. Keys, scopes, callback

- Each execution gets a short-lived key in `x-appwrite-key` with the function's **scopes**.
  `write-row` needs only `rows.write` (name per the console's scope list). Missing scope → the API
  answers **401** and `write-row` returns 502 `database write failed`, `status: 401`.
- `APPWRITE_FUNCTION_API_ENDPOINT` = `http://appwrite.localhost/v1` → inside the runtime that's
  the runtime itself (refused), and the executor **NetworkPolicy** drops private IPs (Service and
  pod ranges) anyway (timeout).
- **refused = DNS/nobody listening; timeout = dropped by policy.** `net-probe` tells them apart.
- My fix (option A): function variable `APPWRITE_ENDPOINT=http://appwrite-api.appwrite.svc.cluster.local/v1`
  + `values-callback.yaml` (`compute.executor.networkPolicy.extraEgress` to the API pods, **port 8080** =
  the container port, not the Service's 80).

---

## 5. Gotchas

1. `*.localhost` → hosts file, or `127.0.0.1:8080` + `-Headers @{ Host = 'appwrite.localhost' }`.
2. JSON in PowerShell 5.1: build with `@{...} | ConvertTo-Json`; quotes are stripped when passed to programs.
3. `go-hello` needs `go mod tidy` first (no `go.sum` in the course).
4. New runtime (PHP for Exercise 1) = add it to `compute.functionsRuntimes` + `helm upgrade`.
5. `MemoryStore` is per warm container: a redeploy or idle timeout empties it; two containers see
   different lists. That's why `STORE=appwrite` exists.
6. CLI 29 vs server 2.6.1: big gap; pin an older CLI if a route is unknown.

---

## 6. Mental model

```
 laptop (CLI, PowerShell) ──deploy──▶ api ──build Job──▶ appwrite-builds
                         ──execute─▶ api ──▶ executor (DinD) ──▶ runtime container ──callback?──▶ api
                                                                     ↑ needs: a reachable name + a policy hole + scopes
```

Appwrite gives a team a backend without running one, **but the platform team owns the hard
parts**: the privileged executor, its network rules, the datastores' backups, and the key scopes.

---

## 7. My results

| What | Result |
|---|---|
| Unit tests (agent run, 2026-12-11) | python-hello 3, write-row 4, net-probe 3, guestbook 4, setup_tables 1 passed; node-hello 3 passed; go-hello builds |
| Appwrite installed, version from `/v1/health/version` | ... |
| Pods / memory after install (`kubectl -n appwrite get pods`, `docker stats --no-stream`) | ... |
| Cold vs warm execution time (python-hello) | ... ms / ... ms |
| `docker ps` in the executor: runtime containers seen | ... |
| net-probe results before the fix | ... |
| write-row after option A | ... |
| What broke for me | ... |
