# Day 26 homework: answers, in detail

Assignments: `day-26-appwrite-hands-on/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day26/`. Commands are
Windows PowerShell 5.1 and assume the variables from tutorial Step 2 (`$env:APPWRITE_PROJECT_ID`,
`$env:APPWRITE_API_KEY`) and these two:

```powershell
$AW = 'http://appwrite.localhost:8080/v1'
$H  = @{ 'X-Appwrite-Project' = $env:APPWRITE_PROJECT_ID }
```

**Status on 2026-12-11:** Appwrite was **not** installed on the cluster (other work shared it and
memory was short), so no exercise was run end to end. What was checked: every values file renders
with `helm template` against chart 2.1.0; the course functions' unit tests pass; the CLI commands
exist in CLI 29.0.0's `--help`. Outputs of a running Appwrite are marked *expected (not run)*.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Function in a fourth language | PHP function + test | ✅ `php-hello/` (written; its container test didn't finish) |
| 2 | Break it, the timeout | a slow function + notes | ✅ `slow-hello/`; notes: ❌ yours to record |
| 3 | Least privilege | scope list + the failure | model answer below |
| 4 | Callback decision | option A or B + green probe | ✅ `values-callback.yaml` (option A); the green probe is yours |
| 5 | Guestbook on the database | rows in the console | steps below |
| 6 | Rollback drill | red then green in Gatus | steps below |
| 7 | Production swap, on paper | values file | ✅ `values-external-s3.yaml` |

---

## Exercise 1: Function in a fourth language

> Write the same hello function in PHP, Deno or Bun by following the runtime's starter template.

### Solution

PHP, because the starter template is the simplest: the entry file **returns** a function that the
runtime calls with `$context`. File [`php-hello/src/index.php`](php-hello/src/index.php):

```php
return function ($context) {
    if ($context->req->path === '/ping') {
        return $context->res->text('pong');
    }
    $name = $context->req->query['name'] ?? 'world';      // ?? = "if missing, use"
    $context->log('greeting ' . $name);
    return $context->res->json(['message' => "Hello, {$name}!", 'runtime' => 'php']);
};
```

Compared with Appwrite's PHP starter, I left out `require vendor/autoload.php` and the SDK
client: hello needs no packages, so there's no `composer install` build step.

**Test it without Appwrite** (a fake `$context`, same idea as `fakectx.py`), in a container so you
test with the runtime's PHP version (my machine has PHP 7.0 on PATH, which isn't the 8.3 the
function will run on):

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day26\php-hello
docker run --rm -v "${PWD}:/app" -w /app php:8.3-cli php tests/test_index.php
#  PASS greets the world by default        ← expected (not run: the image pull was stopped for lack of memory)
#  PASS greets by name and logs
#  PASS ping
```

**Deploy it.** The runtime must be enabled first: add `php-8.3` to `compute.functionsRuntimes`
(make a small values file or edit a copy of `values-local.yaml`), then `helm upgrade` with all
values files. Then add to `appwrite.config.json` in `$HOME\appwrite-lab`:

```json
{ "$id": "php-hello", "name": "php-hello", "runtime": "php-8.3", "path": "functions/php-hello",
  "entrypoint": "src/index.php", "commands": "", "execute": ["any"], "timeout": 15, "enabled": true,
  "logging": true, "ignore": ["tests"] }
```

```powershell
Copy-Item -Recurse C:\Workspace\aiops-training\heyjobs-labs\day26\php-hello $HOME\appwrite-lab\functions\
cd $HOME\appwrite-lab; appwrite push function --function-id php-hello
appwrite functions create-execution --function-id php-hello --path "/?name=Ada" --method GET
#  responseBody: {"message":"Hello, Ada!","runtime":"php"}      ← expected (not run)
```

### Things to notice

- Four languages, one contract: request in (`path`, `query`, `headers`, `body`), response out
  (`text`/`json`), `log()`. That's Open Runtimes' design.
- Every extra runtime costs an image pull in the executor (memory and disk): a platform team
  decides which runtimes it supports.
- Check `appwrite functions list-runtimes` for the exact runtime IDs your server enabled.

---

## Exercise 2: Break it, the timeout

> Add a `sleep` longer than the function's timeout and execute it.

### Solution

[`slow-hello/src/main.py`](slow-hello/src/main.py) sleeps `SLEEP_SECONDS` (default 20); give it
the same config entry as `python-hello` but `"$id": "slow-hello"`, `"path": "functions/slow-hello"`,
`"timeout": 15`.

```powershell
Copy-Item -Recurse C:\Workspace\aiops-training\heyjobs-labs\day26\slow-hello $HOME\appwrite-lab\functions\
cd $HOME\appwrite-lab; appwrite push function --function-id slow-hello
$t = Measure-Command {
  $e = Invoke-RestMethod -Method Post "$AW/functions/slow-hello/executions" -Headers $H -ContentType application/json `
    -Body (@{ path = '/'; method = 'GET'; async = $false } | ConvertTo-Json)
}
"{0} {1} {2} after {3:n1} s" -f $e.status, $e.responseStatusCode, $e.errors, $t.TotalSeconds
#  failed 500 Operation timed out after 15 seconds... after ~15 s       ← expected shape (not run)
```

`Measure-Command { ... }` times the block (Bash: `time`). Then open the execution in the console
(Functions → slow-hello → Executions): status **failed**, duration ≈ 15 s, and the log line
`sleeping 20s` may be missing because logs are collected when the function returns.

### What to write down

- The status, the HTTP code the **function** reported, and the error text.
- That the caller waited the full 15 s: a synchronous execution blocks the client.
- Then: `SLEEP_SECONDS=10` (variable + push) → success in ~10 s; and `async = $true` → you get
  an execution ID at once and poll `GET $AW/functions/slow-hello/executions/<id>`.

### Things to notice

- The timeout is the platform's protection against stuck code, not a bug to "fix" by raising it.
  Long work belongs in async executions, or in a workflow engine (Day 27).
- Synchronous executions also have a server-side cap: check the Appwrite docs for your version
  before relying on long sync calls.

---

## Exercise 3: Least privilege

> Give `write-row` the narrowest scopes that work, then remove one and read the failure.

### Model answer

`write-row` does exactly one API call: `POST /tablesdb/{db}/tables/{table}/rows`. So the narrowest
set is **one scope: `rows.write`** (that's what my `appwrite.config.json` gives it). It doesn't need
`rows.read` (the POST returns the new row anyway), nor `tables.*`, `databases.*` or anything else.
Check the exact name in the console (function → Settings → Scopes): Appwrite's TablesDB scopes are
`tables.*`, `rows.*`, `columns.*`; older versions used `collections.*`/`documents.*`.

```powershell
# works
$body = @{ path = '/'; method = 'POST'; headers = @{ 'content-type' = 'application/json' }; body = '{"name":"Ada"}' } | ConvertTo-Json
(Invoke-RestMethod -Method Post "$AW/functions/write-row/executions" -Headers $H -ContentType application/json -Body $body).responseBody
#  {"id": "...", "name": "Ada"}

# remove the scope: in the console untick rows.write (or set "scopes": [] and push), then again:
#  {"error": "database write failed", "status": 401}                 ← expected (not run)
# function logs: "Appwrite answered 401"
```

The 401 comes from the API: the execution's key lacks the scope (Appwrite's message is along the
lines of *"... does not have the required scopes (rows.write)"*). `write-row` hides the details
from the caller and logs only the code: good practice (don't leak internals), and the function log
is where you read it.

### Things to notice

- Scopes are per function, and the key lives only for the execution: nothing to leak in code or
  git.
- Least privilege is cheap to test: remove, watch it fail with a clear 401, put back.
- Different failure, different code: **401** = scopes, **404** = table missing, **502 + "cannot
  reach"** = network (Exercise 4).

---

## Exercise 4: Callback decision

> Implement option A or B from Part 3 and show the probe turning green.

(The lesson's Part 3 text isn't in the repo. "Option A / B" below is my reading of it from the
course files `write-row/src/main.py`, `store.py` and `net-probe`, and the chart's executor
NetworkPolicy.)

### The two options

| | **A: in-cluster Service + one policy rule** | **B: make `appwrite.localhost` work in the cluster** |
|---|---|---|
| Change | function variable `APPWRITE_ENDPOINT=http://appwrite-api.appwrite.svc.cluster.local/v1`; `values-callback.yaml` adds `extraEgress` executor → API pods, TCP 8080 | CoreDNS `rewrite name appwrite.localhost traefik.traefik.svc.cluster.local`; `extraEgress` executor → Traefik pods, TCP 8000 |
| Blast radius | Appwrite only, in its own values file | every pod in the cluster resolves the name differently; edits `kube-system` |
| Path | runtime → API (one hop) | runtime → Traefik → API (Host header already right) |
| Per function | yes: each function needs the variable | no: the injected default works |
| Prod equivalent | internal service URL + egress rule | split-horizon DNS for the public name |

**I chose A**: smallest change, owned by the Appwrite release, easy to review and to undo.

### Solution (option A)

```powershell
cd C:\Workspace\aiops-training
helm upgrade appwrite oci://ghcr.io/appwrite/charts/appwrite --version 2.1.0 -n appwrite `
  -f day-10-local-platform\platform\appwrite\values-local.yaml -f heyjobs-labs\day26\values-laptop.yaml `
  -f heyjobs-labs\day26\values-callback.yaml --wait --timeout 15m
cd $HOME\appwrite-lab
appwrite functions create-variable --function-id net-probe --key PROBE_TARGETS `
  --value "appwrite.localhost:80,appwrite-api.appwrite.svc.cluster.local:80"
appwrite push function --function-id net-probe
(Invoke-RestMethod -Method Post "$AW/functions/net-probe/executions" -Headers $H -ContentType application/json `
  -Body (@{ path = '/'; method = 'GET' } | ConvertTo-Json)).responseBody | ConvertFrom-Json | Select-Object -ExpandProperty results
```

### Proof to record

Expected (not run), before and after:

```
target                                       before                     after option A
appwrite.localhost:80                        connected: False (refused) connected: False (refused)   ← unchanged: still "itself"
appwrite-api.appwrite.svc.cluster.local:80   connected: False (timed out) connected: True             ← green
```

Then `write-row` with `APPWRITE_ENDPOINT` set → `{"id": "...", "name": "Ada"}` and the row in the
console (Databases → hello → greetings).

Verified on 2026-12-11 without a cluster: `helm template` puts the rule into the
`appwrite-executor` NetworkPolicy (`ports: [{port: 8080}]`, `podSelector ... component: api`); the
API container port is 8080; the chart already calls the API by that Service name
(`_APP_JOBS_ENDPOINT: http://appwrite-api.appwrite.svc`); `_APP_OPTIONS_ROUTER_PROTECTION` is
`disabled` so an unknown Host isn't rejected.

---

## Exercise 5: Switch the guestbook to the database

> Set `STORE=appwrite` (and the endpoint variable), create entries, redeploy, and verify the rows in
> the console.

### Solution

1. The guestbook's config has `"scopes": []`. `AppwriteStore` reads and writes rows: set
   `"scopes": ["rows.read", "rows.write"]` in `$HOME\appwrite-guestbook\appwrite.config.json`.
2. Variables and redeploy (option A from Exercise 4 must be in place):

```powershell
cd $HOME\appwrite-guestbook
appwrite functions create-variable --function-id guestbook --key STORE --value appwrite
appwrite functions create-variable --function-id guestbook --key APPWRITE_ENDPOINT --value http://appwrite-api.appwrite.svc.cluster.local/v1
appwrite push function --function-id guestbook
Invoke-Guestbook POST /entries '{"name":"Ada","message":"stored in TablesDB"}'     # helper from tutorial Step 8
Invoke-Guestbook POST /entries '{"name":"Bob","message":"me too"}'
appwrite push function --function-id guestbook          # redeploy: a NEW runtime container
Invoke-Guestbook GET /entries
#  200 {"entries": [{"id": "...", "name": "Bob", ...}, {"id": "...", "name": "Ada", ...}]}   ← expected (not run): survived the redeploy
```

3. Console → Databases → `guestbook` → `entries`: two rows. Or from PowerShell with your admin key:

```powershell
(Invoke-RestMethod "$AW/tablesdb/guestbook/tables/entries/rows" -Headers @{
  'X-Appwrite-Project' = $env:APPWRITE_PROJECT_ID; 'X-Appwrite-Key' = $env:APPWRITE_API_KEY }).rows |
  Select-Object '$id', name, message, '$createdAt'
```

(`'$id'` in single quotes: in double quotes PowerShell would try to expand `$id`.)

### Things to notice

- With `STORE=memory` the same redeploy empties the list: the data lived in the old container.
- The function variable `APPWRITE_ENDPOINT` is not a secret; the key comes per execution. Nothing
  sensitive is configured anywhere.
- `latest()` sends `queries[]` as JSON strings: that's Appwrite 1.8+ query syntax; older servers
  want a different format (the code comment says so).

---

## Exercise 6: Rollback drill

> Deploy a deliberately broken version of `guestbook`, watch the Gatus check go red, and roll back
> to the previous deployment.

### Solution

Prereq: Gatus from Day 21 running with the `guestbook-function` check from
`appwrite-app/gatus-endpoint.yaml` (`PROJECT_ID` replaced). It fails when the execution's
`responseStatusCode` isn't 200.

```powershell
cd $HOME\appwrite-guestbook
appwrite functions list-deployments --function-id guestbook --json          # note the current (good) deployment $id
$good = 'paste-the-good-deployment-id'
# break /healthz on purpose
(Get-Content functions\guestbook\src\main.py) -replace 'return context.res.json\(\{"status": "ok"\}\)', 'return context.res.json({"status": "broken"}, 500)' |
  Set-Content functions\guestbook\src\main.py
appwrite push function --function-id guestbook
Invoke-Guestbook GET /healthz        # 500 {"status": "broken"}
# watch Gatus: guestbook-function turns red at the next interval (60 s)
appwrite functions update-function-deployment --function-id guestbook --deployment-id $good
Invoke-Guestbook GET /healthz        # 200 {"status": "ok"}  → Gatus green again
```

| Piece | Meaning |
|---|---|
| `-replace 'regex', 'text'` | PowerShell's regex replace; `\(` `\{` escape regex specials |
| `update-function-deployment --deployment-id` | make an **older, already built** deployment active again: no rebuild, seconds |

Then fix the source (`git checkout`-style: copy `main.py` from the course folder again) so the next
push doesn't redeploy the broken code.

### What to record

The times: broken push, first red in Gatus, rollback, first green. The point: rollback = "activate
the previous deployment", which only works because Appwrite keeps old deployments (mind
`deployment-retention`).

---

## Exercise 7: A production swap, on paper

> Write the values file that moves storage to an external S3 bucket without any real credentials.

### Solution

[`values-external-s3.yaml`](values-external-s3.yaml), built from `helm show values` (the
`storage:` block) and the chart's `docs/storage.md`:

```yaml
storage:
  device: s3                       # Functions and Sites need s3
  s3:
    mode: external                 # no SeaweedFS in the release
    bucket: acme-appwrite-prod
    accessKeyId:     {secretName: appwrite-s3, secretKey: s3-access-key}    # an existing Secret, made out of band
    secretAccessKey: {secretName: appwrite-s3, secretKey: s3-secret-key}
    external:
      endpoint: ""                 # empty = AWS; otherwise the provider's S3 URL
      region: eu-central-1
      pathStyle: ""                # let Appwrite infer it
compute:
  executor:
    existingSecret: appwrite-executor-secrets    # executor namespace can't read Secrets in "appwrite": its own copy
```

Checked on 2026-12-11: `helm template` with this file renders without errors, the SeaweedFS
StatefulSet disappears, and the pods get `_APP_STORAGE_S3_BUCKET`, `_APP_STORAGE_S3_REGION` and
the keys from `secretKeyRef` `appwrite-s3`.

### Things to notice

- No keys in git: `secretName` points at a Secret created by your secret manager (Day 16's
  OpenBao, External Secrets). Better still on AWS: IRSA/workload identity instead of static keys
  (check whether the chart supports it).
- The bucket's own settings (versioning, lifecycle, encryption, public-access block) are bucket
  policy, not chart values: write them in Terraform next to it.
- Migration is a separate job: copy the SeaweedFS bucket contents to the new bucket (e.g.
  `aws s3 sync` / `rclone`) during a write freeze, then switch.
