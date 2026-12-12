# Day 22 tutorial: GitOps with Flux, and canary releases with Flagger

A step-by-step walkthrough you can do from zero. Every file is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Until today a "deploy" meant someone running `kubectl apply` and hoping. This day replaces that
with two ideas that most serious platform teams use. **GitOps**: a controller in the cluster (Flux)
*pulls* the desired state from a Git repository and keeps the cluster equal to it, so a release
is a reviewed commit and a rollback is a `git revert`. **Progressive delivery**: a second
controller (Flagger) never swaps a whole app at once; it sends 10%, 20%, ... of real traffic to the
new version, checks the error rate and latency at every step, and promotes or rolls back on its
own. Afterwards you can set up a Flux-managed config repo on your own Forgejo, release an app by
changing one line in git, watch a canary promote, and make one fail on purpose and see it roll back.

Learning objectives:

- explain push-based vs pull-based deployment, and what "the cluster matches git" means;
- install Flux and point it at a Git repository (`GitRepository` + `Kustomization`);
- install a tool (Flagger) *through* Flux with a `HelmRelease`;
- read a Flagger `Canary`: interval, threshold, stepWeight, maxWeight, metrics, webhooks;
- release through the canary, watch the weights, and trigger an automatic rollback;
- diagnose "I pushed and nothing happened" from the Flux objects' status.

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8.3 GB, 4 CPUs), kind cluster
`kind-ai-ops-training` (Kubernetes v1.37.0, **one node**, kindnet), Traefik chart 43.1.0 (v3.8.0).
Other work was running on the same cluster that day, so **nothing in this tutorial was installed
in the cluster**: no Flux, no Flagger, no podinfo. What I actually ran: the PowerShell patterns
(variables, file edits, `${v}` in strings); `kubectl kustomize` on the config repo folders and on
my exercise folders (they render); the course's `pytest -q test_gate.py` (5 passed); downloading
Flux v2.10.0's `install.yaml` and reading its controller images and resources; `helm template` of
the Flagger 1.45.0 and loadtester 0.39.0 charts (images below are from that render); and read-only
`kubectl get` on the running Traefik (it **already** has the metrics annotations, see Step 4).
Every Flux/Flagger output below is marked **expected (not run)**: it is the shape the lesson and
the Flux/Flagger docs give, not something I captured. Your names, hashes and times will differ.

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). Run them from the repo
root (`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else. Where the course says
user `student`, use **`labadmin`** (your Forgejo admin from Day 10).

**Time:** about 3 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Install Flux (controllers, and optionally the CLI)](#step-1-install-flux)
  - [Step 2. The config repo, file by file](#step-2-the-config-repo)
  - [Step 3. Put the config repo in Forgejo](#step-3-push-the-config-repo)
  - [Step 4. Traefik metrics for Flagger](#step-4-traefik-metrics)
  - [Step 5. Tell Flux to watch the repo](#step-5-flux-sync)
  - [Step 6. Release 6.8.0 through the canary](#step-6-release)
  - [Step 7. A canary that fails and rolls back](#step-7-rollback)
  - [Step 8. Make git match the cluster again](#step-8-revert)
  - [Step 9. The optional ClickHouse gate (tests only)](#step-9-ch-gate)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- The Day 7 cluster `kind-ai-ops-training` with **Traefik** on host port 8080.
- The Day 10 platform in namespace `platform`: **Forgejo** at <http://forgejo.localhost:8080>
  (in-cluster `http://forgejo.platform.svc.cluster.local:3000`), user `labadmin`.
- `kubectl`, `git`, `helm` (`Get-Command helm` should print a path; on my machine it's the winget
  one). `curl.exe` ships with Windows 10.
- Internet access from the cluster: it pulls Flux from `ghcr.io/fluxcd`, Flagger and podinfo from
  `ghcr.io`, and the chart index from `https://flagger.app`.

### A1. Memory

Docker has ~8 GB and Forgejo + the runner are already running. Today adds:

| What | Pods | Rough memory |
|---|---|---|
| Flux (`install.yaml` installs 7 controllers) | 7 | ~0.4–0.7 GB in total (each requests 64 Mi, limit 1 Gi) |
| Flagger + its bundled Prometheus | 2 | ~0.2–0.4 GB |
| flagger-loadtester | 1 | ~50 MB |
| podinfo primary + canary | 2–4 | small (requests 32 Mi each) |

That fits if nothing else heavy runs. Scale down first what you don't need today:

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0     # the CI runner + its Docker-in-Docker: the biggest thing you don't need today
kubectl -n platform get deploy                                   # nexus should already show 0/0
docker stats --no-stream                                         # the kind node container's MEM USAGE is the number to watch
```

(Bring the runner back at the end: `--replicas=1`. Forgejo itself must stay up: Flux reads from it.)

### A2. The PowerShell rules that matter today

| # | Rule | Why |
|---|---|---|
| 1 | `$NAME = value`, never `NAME=$(...)` | Bash syntax; PowerShell says *"The term 'NAME=...' is not recognized"* |
| 2 | No `&&`: write `A; if ($?) { B }` or separate lines | Windows PowerShell 5.1 has no `&&` (that's PowerShell 7) |
| 3 | **`curl.exe`**, never `curl` | `curl` is an alias for `Invoke-WebRequest` |
| 4 | Talk to Forgejo's API with `Invoke-RestMethod http://127.0.0.1:8080/...` plus `-Headers @{ Host = 'forgejo.localhost' }` | Windows' own name lookup doesn't resolve `*.localhost` (browsers, curl.exe and git do) |
| 5 | Never pass JSON with `"` inside to a native program (`curl.exe -d '{"a":1}'`, `kubectl patch -p '{...}'`) | Windows PowerShell 5.1 **strips the inner double quotes**. Use `Invoke-RestMethod -Body`, or write the patch to a file and use `kubectl patch --patch-file` |
| 6 | `"${v}_x"` when a variable is followed by `_`, letters or digits | `"$v_x"` is read as the variable `$v_x` (which doesn't exist → empty). Checked: `"flux_$v_windows.zip"` prints `flux_.zip` |
| 7 | `watch` doesn't exist | use `kubectl get ... -w` (Ctrl+C to stop) or `while ($true) { ...; Start-Sleep 5 }` |

---

# Part B: The ideas

## B1. Release risk, and the three ways to roll out

```
 big bang         ████████████  v1  →  ████████████  v2           everyone gets v2 at once
 rolling update   ████████ v1 + ████ v2  → ... → ████████████ v2   pods replaced a few at a time (Kubernetes default)
 canary           v1 90% ─┬─ v2 10%  → 20% → ... → 50% → promote   a SHARE OF TRAFFIC moves, metrics decide
```

A rolling update protects you from pods that don't **start** (readiness probes). It doesn't protect
you from a version that starts fine and then returns 500s or is slow: by the time you notice, all
pods are v2. A **canary** sends a small, growing share of real traffic to v2 and **measures** it.

## B2. Push vs pull (GitOps)

```
 PUSH (Days 1–21)                          PULL (GitOps, today)
 laptop/CI ──kubectl apply──▶ cluster      git repo ◀──polls every 1m── Flux (in the cluster) ──applies──▶ cluster
 needs cluster credentials outside         credentials stay inside; git is the only way in
 drift: whoever applied last wins          drift is undone: Flux re-applies what git says
```

**Flux** is a set of controllers. The two you meet today:

| Flux object | Controller | Means |
|---|---|---|
| `GitRepository` | source-controller | "clone this repo/branch every `interval`, keep the latest commit as an artifact" |
| `Kustomization` (`kustomize.toolkit.fluxcd.io`) | kustomize-controller | "apply folder `path` of that artifact, every `interval`; `prune` = delete what was removed from git" |
| `HelmRepository` + `HelmRelease` | source- + helm-controller | "install/upgrade this chart at this version with these values" (Helm, but from git) |

Careful: there are **two different things called Kustomization**. `kustomize.config.k8s.io`
(a `kustomization.yaml` file: "these files make up this folder") and Flux's
`kustomize.toolkit.fluxcd.io` (a cluster object: "apply that folder"). Today uses both.

(You used **ArgoCD** in the `argocd-gitops` lab: same idea. ArgoCD's `Application` ≈ Flux's
`GitRepository` + `Kustomization`. ArgoCD has a UI; Flux is "just controllers + CRDs".)

## B3. How Flagger runs a canary

You write a normal Deployment (`podinfo`) and a `Canary` that points at it. Flagger then:

1. **Initialises**: copies your Deployment to `podinfo-primary` (that one serves users), scales
   `podinfo` to **0**, and creates Services `podinfo` / `podinfo-primary` / `podinfo-canary` plus a
   Traefik `TraefikService` named `podinfo` that splits traffic by weight.
2. **Waits** for the pod template of `podinfo` to change (your commit changes the image).
3. Scales `podinfo` (now "the canary") up, runs **pre-rollout** webhooks (smoke test).
4. Every `interval` (15 s): runs **rollout** webhooks (load test), checks the **metrics** from
   Prometheus. All good → weight += `stepWeight` (10%). A failed check → counts towards `threshold`.
5. Weight reached `maxWeight` (50%) and still good → **promote**: copy the new spec to
   `podinfo-primary`, route 100% back to primary, scale the canary to 0. Status `Succeeded`.
6. `threshold` (3) failed checks → **roll back**: 100% to primary, canary to 0. Status `Failed`.

The metrics come from **Traefik's** request counters, scraped by a small Prometheus that the
Flagger chart installs. So: no Traefik metrics → no analysis (Step 4).

---

# Part C: The walkthrough

## Step 1. Install Flux

### 1a. The controllers

The course pins Flux **v2.10.0** (`tools/versions.env`: `FLUX_INSTALL_URL`). One file installs
everything; you don't need the CLI for it:

```powershell
kubectl apply -f https://github.com/fluxcd/flux2/releases/download/v2.10.0/install.yaml
kubectl -n flux-system rollout status deploy/source-controller --timeout=300s
kubectl -n flux-system get deploy
```

| Piece | Meaning |
|---|---|
| `kubectl apply -f https://...` | kubectl can read a manifest straight from a URL |
| `install.yaml` | the namespace `flux-system`, all Flux CRDs (`GitRepository`, `Kustomization`, `HelmRelease`, ...), RBAC, and the controller Deployments |
| `rollout status ... --timeout=300s` | wait until that controller is up (image pulls take a minute) |

Expected (not run; the image tags are the ones I read from the v2.10.0 `install.yaml`):

```
NAME                          READY   UP-TO-DATE   AVAILABLE
helm-controller               1/1     1            1           ← ghcr.io/fluxcd/helm-controller:v1.7.1
image-automation-controller   1/1     1            1           ← v1.3.0 (not used today)
image-reflector-controller    1/1     1            1           ← v1.3.0 (not used today)
kustomize-controller          1/1     1            1           ← v1.10.1
notification-controller       1/1     1            1           ← v1.10.0
source-controller             1/1     1            1           ← v1.10.1
source-watcher                1/1     1            1           ← v2.3.1 (not used today)
```

Three of them are for features you don't use today. To save memory:

```powershell
kubectl -n flux-system scale deploy image-automation-controller image-reflector-controller source-watcher --replicas=0
```

(Nothing re-scales them: without `flux bootstrap`, Flux doesn't manage itself.)

### 1b. The CLI (optional, handy)

Everything today works with `kubectl` alone, but the `flux` CLI gives nicer status
(`flux get all`) and a "check now" command (`flux reconcile`). Check first:

```powershell
Get-Command flux -ErrorAction SilentlyContinue      # prints nothing = not installed (it wasn't on my machine)
```

Install it from the GitHub release (a single `flux.exe` in a zip):

```powershell
$v = '2.10.0'
curl.exe -sSLo "$env:TEMP\flux.zip" "https://github.com/fluxcd/flux2/releases/download/v${v}/flux_${v}_windows_amd64.zip"
New-Item -ItemType Directory -Force "$HOME\tools\flux" | Out-Null
Expand-Archive -Force "$env:TEMP\flux.zip" "$HOME\tools\flux"
$env:Path += ";$HOME\tools\flux"           # this window only; add it to your user PATH to keep it
flux --version                             # flux version 2.10.0
flux check                                 # ✔ all checks passed (expected, not run)
```

| Piece | Meaning |
|---|---|
| `"...v${v}/flux_${v}_windows_amd64.zip"` | the braces end the variable name. Without them `$v_windows_amd64` would be one (empty) variable (rule 6, checked) |
| `curl.exe -sSLo FILE URL` | silent, but show errors (`-S`), follow GitHub's redirect (`-L`), save to FILE (`-o`) |
| `Expand-Archive -Force ZIP DIR` | unzip (Bash: `unzip -o`) |
| `$env:Path += ";DIR"` | add a folder to PATH for this PowerShell window |

(I checked the zip URL exists: HTTP 200 on 2026-12-11. The newest release that day was v2.10.2;
the course pins v2.10.0, keep CLI and controllers on the same version. There may also be a winget
package; I didn't confirm one, the zip always works.)

## Step 2. The config repo

The course folder `day-22-progressive-delivery-flux-flagger/gitops/config-repo/` becomes your
repository **`hello-config`**. Layout:

```
hello-config/
├── clusters/heyjob-local/README.md     what the repo is (documentation only)
├── infrastructure/                     tools: Flagger + its load tester
│   ├── kustomization.yaml
│   └── flagger.yaml
└── apps/podinfo/                       the app and its release policy
    ├── kustomization.yaml
    ├── deployment.yaml
    ├── ingressroute.yaml
    └── canary.yaml
```

### `infrastructure/flagger.yaml`: tools installed from git

```yaml
apiVersion: v1
kind: Namespace
metadata: {name: flagger-system}           # Flagger lives here
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository                       # "where charts come from" (like `helm repo add flagger https://flagger.app`)
metadata: {name: flagger, namespace: flagger-system}
spec:
  interval: 1h                             # refresh the chart index hourly
  url: https://flagger.app
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease                          # "install this chart" (like `helm upgrade --install`), done by helm-controller
metadata: {name: flagger, namespace: flagger-system}
spec:
  interval: 10m                            # re-check every 10 min (and undo manual changes)
  chart:
    spec:
      chart: flagger
      version: "1.45.0"                    # PINNED: a new chart only arrives by a commit
      sourceRef: {kind: HelmRepository, name: flagger}
  values:                                  # the chart's values, like `-f values.yaml`
    meshProvider: traefik                  # Flagger drives Traefik weighted routing (TraefikService)
    metricsServer: http://flagger-prometheus:9090    # where it reads metrics: the bundled Prometheus
    prometheus:
      install: true                        # install that small Prometheus too (prom/prometheus:v2.41.0: old, a patching item)
---
apiVersion: v1
kind: Namespace
metadata: {name: podinfo}                  # the app's namespace is created here, by "infrastructure"
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata: {name: flagger-loadtester, namespace: podinfo}
spec:
  interval: 10m
  dependsOn: [{name: flagger, namespace: flagger-system}]    # install after Flagger is Ready
  chart:
    spec:
      chart: loadtester                    # a pod with `hey` and `curl` that Flagger's webhooks call
      version: "0.39.0"
      sourceRef: {kind: HelmRepository, name: flagger, namespace: flagger-system}
```

What `helm template` rendered for me from these versions: `ghcr.io/fluxcd/flagger:1.45.0` with
args `-mesh-provider=traefik -metrics-server=http://flagger-prometheus:9090`,
`docker.io/prom/prometheus:v2.41.0`, and `ghcr.io/fluxcd/flagger-loadtester:0.39.0` behind a
Service on **port 80** (that's why the webhook URLs are just `http://flagger-loadtester.podinfo/`).

`infrastructure/kustomization.yaml` just lists `flagger.yaml` (a plain kustomize file list).

### `apps/podinfo/deployment.yaml`: the app

```yaml
apiVersion: apps/v1
kind: Deployment
metadata: {name: podinfo, namespace: podinfo, labels: {app: podinfo}}
spec:
  minReadySeconds: 5                       # a new pod must stay Ready 5 s before it counts
  revisionHistoryLimit: 3                  # keep 3 old ReplicaSets
  progressDeadlineSeconds: 120             # a rollout stuck for 2 min is "failed"
  selector: {matchLabels: {app: podinfo}}
  template:
    metadata:
      labels: {app: podinfo}
    spec:
      securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: podinfod
          image: ghcr.io/stefanprodan/podinfo:6.7.1      # ← THE line a release changes
          command: ["./podinfo", "--port=9898", "--level=info"]
          ports: [{name: http, containerPort: 9898}]
          env:
            - {name: PODINFO_UI_COLOR, value: "#34577c"}   # changing this also makes a new revision
          readinessProbe: {httpGet: {path: /readyz, port: http}, periodSeconds: 5, failureThreshold: 2}
          livenessProbe: {httpGet: {path: /healthz, port: http}, periodSeconds: 10, failureThreshold: 3}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          resources:
            requests: {cpu: 20m, memory: 32Mi}
            limits: {memory: 128Mi}
```

No `replicas:` on purpose: Flagger scales the primary/canary itself.

### `apps/podinfo/ingressroute.yaml`: the front door

```yaml
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata: {name: podinfo, namespace: podinfo}
spec:
  entryPoints: [web]                       # Traefik's port 80 inside the node = host 8080
  routes:
    - match: Host(`podinfo.localhost`)
      kind: Rule
      services:
        - {name: podinfo, kind: TraefikService, port: 80}   # NOT a Service: the weighted splitter Flagger creates
```

Until Flagger has created the `TraefikService`, this route has nowhere to go (Traefik logs an error
for it). That's normal for the first minute.

### `apps/podinfo/canary.yaml`: the release policy

```yaml
apiVersion: flagger.app/v1beta1
kind: Canary
metadata: {name: podinfo, namespace: podinfo}
spec:
  provider: traefik
  targetRef: {apiVersion: apps/v1, kind: Deployment, name: podinfo}   # the Deployment it watches
  progressDeadlineSeconds: 120             # canary pods must be ready within 2 min, or it rolls back
  service:
    port: 80                               # the Services Flagger creates listen on 80...
    targetPort: 9898                       # ...and forward to the container's 9898
  analysis:
    interval: 15s                          # one check (and one step) every 15 s
    threshold: 3                           # 3 failed checks → roll back
    maxWeight: 50                          # go up to 50% canary traffic...
    stepWeight: 10                         # ...in steps of 10: 10, 20, 30, 40, 50, then promote
    metrics:
      - name: request-success-rate         # built-in: % of non-5xx responses, from Traefik's metrics
        interval: 1m                       # computed over the last minute
        thresholdRange: {min: 99}          # below 99% = a failed check
      - name: request-duration             # built-in: p99 latency in ms
        interval: 1m
        thresholdRange: {max: 500}         # above 500 ms = a failed check
    webhooks:
      - name: smoke-test
        type: pre-rollout                  # once, BEFORE any traffic goes to the canary
        url: http://flagger-loadtester.podinfo/
        timeout: 15s
        metadata:
          type: bash                       # the load tester runs `cmd` with bash and waits for it
          cmd: "curl -s http://podinfo-canary.podinfo/version | grep -q version"   # non-zero exit = fail
      - name: load-test
        type: rollout                      # at EVERY interval during the analysis
        url: http://flagger-loadtester.podinfo/
        timeout: 5s
        metadata:
          type: cmd                        # starts `hey` in the background (if not already running)
          cmd: "hey -z 5m -q 10 -c 2 -host podinfo.localhost http://traefik.traefik"
          logCmdOutput: "true"
```

| `hey` piece | Meaning |
|---|---|
| `-z 5m` | run for 5 minutes |
| `-q 10 -c 2` | 2 workers, 10 requests/s each: ~20 req/s |
| `-host podinfo.localhost` | set the `Host` header, so Traefik picks the podinfo route |
| `http://traefik.traefik` | Traefik's Service in namespace `traefik`, port 80: traffic goes **through Traefik**, so it is split by weight and counted in Traefik's metrics |

Why load? With no requests there's no success rate to compute, and Flagger treats "no data" as a
failed check. The load tester guarantees traffic even when no human is clicking.

The quotes inside `cmd:` are YAML; they're inside a file, so PowerShell never sees them.

## Step 3. Push the config repo

Make the folder a git repository of its own, **next to** `hello-labs`:

```powershell
cd C:\Workspace\aiops-training
Copy-Item -Recurse day-22-progressive-delivery-flux-flagger\gitops\config-repo heyjobs-labs\hello-config
cd heyjobs-labs\hello-config
git init -b main
git add -A
git commit -m "Add podinfo with a Flagger canary policy and Flagger via Flux"
```

| Line | What it does |
|---|---|
| `Copy-Item -Recurse SRC DEST` | `DEST` doesn't exist yet, so it becomes a copy of `SRC` (Bash: `cp -R`) |
| `git init -b main` | new repository whose first branch is `main` (Flux watches `main`) |
| `git add -A` / `git commit` | first commit with everything |

Create the (private) repository in Forgejo. Same API pattern as Day 10, step 2:

```powershell
$FJ_PW = [Net.NetworkCredential]::new('', (Read-Host "Forgejo password for labadmin" -AsSecureString)).Password
$FJ   = 'http://127.0.0.1:8080/api/v1'
$FJ_H = @{
  Host          = 'forgejo.localhost'
  Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("labadmin:$FJ_PW"))
}
Invoke-RestMethod -Method Post "$FJ/user/repos" -Headers $FJ_H -ContentType application/json `
  -Body '{"name":"hello-config","private":true}' | Select-Object full_name, private
#  full_name             private
#  ---------             -------
#  labadmin/hello-config    True               (expected, not run)
```

| Piece | Meaning |
|---|---|
| `Read-Host ... -AsSecureString` + `NetworkCredential` | ask for the password without echoing it, keep it in `$FJ_PW` (not in history) |
| `127.0.0.1:8080` + `Host = 'forgejo.localhost'` | rule 4: Traefik routes on the Host header |
| `-Body '{"name":...}'` | JSON is safe here: `Invoke-RestMethod` is a PowerShell command, nothing strips the quotes |
| `"private":true` | the course uses `false`. Private makes Flux's credentials **matter**, which Homework Exercise 7 needs |

Push it. Git resolves `forgejo.localhost` itself, and Git Credential Manager asks for (or
remembers) the password, so **no token in the URL** (the lesson puts one in the URL and removes it
afterwards: easy to forget, and it ends up in `.git\config`):

```powershell
git remote add origin http://forgejo.localhost:8080/labadmin/hello-config.git
git push -u origin main
#  To http://forgejo.localhost:8080/labadmin/hello-config.git
#   * [new branch]      main -> main
#  branch 'main' set up to track 'origin/main'.
```

### A read-only token for Flux

Flux shouldn't use your admin password. Make a token that can only **read** repositories, and
store it as the Secret `forgejo-auth` that `flux-sync.yaml` refers to:

```powershell
$tok = Invoke-RestMethod -Method Post "$FJ/users/labadmin/tokens" -Headers $FJ_H -ContentType application/json `
  -Body '{"name":"flux-hello-config","scopes":["read:repository"]}'
kubectl -n flux-system create secret generic forgejo-auth `
  --from-literal=username=labadmin --from-literal=password=$($tok.sha1)
Remove-Variable tok                 # the token now lives only in the Secret
```

| Piece | Meaning |
|---|---|
| `POST /users/labadmin/tokens` | create a personal access token (needs basic auth, which `$FJ_H` has) |
| `"scopes":["read:repository"]` | the token can clone/read, nothing else |
| `$tok.sha1` | the token value: Forgejo shows it **once**, in this answer |
| `--from-literal=username=... --from-literal=password=...` | the two keys Flux's basic-auth Secret must have |
| `$(...)` inside a command | insert the value of the expression |

If it says `already exists` (a retry), delete it first:
`kubectl -n flux-system delete secret forgejo-auth`, or change the token's `name` (names are unique).

## Step 4. Traefik metrics

Flagger's checks read Traefik's request metrics through the Prometheus it installs, which scrapes
pods annotated `prometheus.io/scrape: "true"`. The course file `gitops/traefik-metrics-values.yaml`
adds those annotations. **Check first** whether your Traefik already has them:

```powershell
kubectl -n traefik get pod -l app.kubernetes.io/name=traefik -o jsonpath='{.items[0].metadata.annotations}' | ConvertFrom-Json | Format-List
```

What I got on 2026-12-11 (Traefik chart 43.1.0, real output):

```
prometheus.io/path   : /metrics
prometheus.io/port   : 9100
prometheus.io/scrape : true
```

and the container args already include `--entryPoints.metrics.address=:9100/tcp` and
`--metrics.prometheus=true`. **This chart version sets them by default, so the upgrade below is
not needed** on my cluster. (The course used `| jq` to pretty-print; `ConvertFrom-Json |
Format-List` does the same without jq.)

If yours prints nothing, apply the course's values on top of Day 7's. **Pin `--version`** to the
chart you already have, otherwise `helm upgrade` quietly moves you to the newest chart:

```powershell
helm list -n traefik                       # CHART column, e.g. traefik-43.1.0  → version 43.1.0
helm upgrade traefik traefik/traefik -n traefik --version 43.1.0 `
  -f day-07-traefik-ingress\traefik\values-kind.yaml `
  -f day-22-progressive-delivery-flux-flagger\gitops\traefik-metrics-values.yaml
kubectl -n traefik rollout status deploy/traefik
```

Two `-f` files are merged left to right: Day 7's values, then today's extra keys (later wins).

## Step 5. Flux sync

`flux-sync.yaml` is the **one** thing you apply by hand. Use my copy, where the owner is
`labadmin`: [`flux-sync.yaml`](flux-sync.yaml) (the course's says `student`).

```yaml
kind: GitRepository
metadata: {name: hello-config, namespace: flux-system}
spec:
  interval: 1m                                 # poll Forgejo every minute
  url: http://forgejo.platform.svc.cluster.local:3000/labadmin/hello-config.git   # INSIDE name: Flux runs in a pod
  ref: {branch: main}
  secretRef: {name: forgejo-auth}              # the Secret from Step 3
---
kind: Kustomization
metadata: {name: infrastructure, namespace: flux-system}
spec:
  interval: 5m
  sourceRef: {kind: GitRepository, name: hello-config}
  path: ./infrastructure
  prune: true                                  # removed from git → removed from the cluster
  wait: true                                   # Ready only when everything it applied is healthy
  timeout: 5m
---
kind: Kustomization
metadata: {name: apps, namespace: flux-system}
spec:
  interval: 1m
  dependsOn: [{name: infrastructure}]          # waits until "infrastructure" is Ready (Flagger's CRDs exist)
  path: ./apps/podinfo
  prune: true
  timeout: 3m
```

```powershell
cd C:\Workspace\aiops-training
kubectl apply -f heyjobs-labs\day22\flux-sync.yaml
kubectl -n flux-system get gitrepository,kustomization
```

Expected right after (the shape the lesson shows; not run by me):

```
NAME                                                  URL                                                        READY   STATUS
gitrepository.source.toolkit.fluxcd.io/hello-config   http://forgejo.platform.svc.cluster.local:3000/...         True    stored artifact for revision 'main@sha1:3f2a9c1...'
NAME                                                 READY   STATUS
kustomization.kustomize.toolkit.fluxcd.io/infrastructure   False   Reconciliation in progress
kustomization.kustomize.toolkit.fluxcd.io/apps             False   dependency 'flux-system/infrastructure' is not ready
```

Watch until both are `True` (a few minutes: Flagger and Prometheus images are pulled):

```powershell
kubectl -n flux-system get kustomization -w           # Ctrl+C when both say True
# or, with the CLI:  flux get all -A
kubectl -n flux-system get helmrelease -A              # flagger and flagger-loadtester: Ready True
kubectl -n flagger-system get pods                     # flagger-..., flagger-prometheus-...
```

The `revision 'main@sha1:...'` is your commit: compare with `git -C heyjobs-labs\hello-config log -1 --format=%h`.

**What Flagger did to podinfo** (it initialised the canary as soon as `apps` was applied):

```powershell
kubectl -n podinfo get canary,deploy,svc,traefikservice
```

Expected (not run):

```
NAME                         STATUS        WEIGHT   LASTTRANSITIONTIME
canary.flagger.app/podinfo   Initialized   0        2026-...
NAME                                 READY   UP-TO-DATE   AVAILABLE
deployment.apps/flagger-loadtester   1/1     1            1
deployment.apps/podinfo              0/0     0            0          ← yours, scaled to 0 by Flagger
deployment.apps/podinfo-primary      1/1     1            1          ← the copy that serves users
NAME                      TYPE        PORT(S)
service/podinfo           ClusterIP   80/TCP
service/podinfo-canary    ClusterIP   80/TCP
service/podinfo-primary   ClusterIP   80/TCP
NAME                                    AGE
traefikservice.traefik.io/podinfo       1m
```

Call it through Traefik:

```powershell
curl.exe -s http://podinfo.localhost:8080/version
#  {"commit":"...","version":"6.7.1"}                              (expected)
Invoke-RestMethod http://127.0.0.1:8080/version -Headers @{ Host = 'podinfo.localhost' }   # the same, PowerShell-style
```

Open <http://podinfo.localhost:8080> in the browser too: podinfo's page shows its version and the
UI colour.

> **"Don't `kubectl edit` what Flux manages."** Try it: `kubectl -n podinfo delete ingressroute
> podinfo`. Within a minute (`apps` interval) Flux applies it again. Git wins. That's drift
> correction.

## Step 6. Release 6.8.0

A release is a commit that changes one line:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-config
$f = 'apps\podinfo\deployment.yaml'
(Get-Content -Raw $f) -replace 'podinfo:6\.7\.1', 'podinfo:6.8.0' | Set-Content -NoNewline $f
git diff                    # one line: -image: ...:6.7.1  +image: ...:6.8.0
git commit -am "Release podinfo 6.8.0"
git push
```

| Piece | Meaning |
|---|---|
| `Get-Content -Raw $f` | the whole file as one string (without `-Raw` you get a list of lines and lose the original line endings) |
| `-replace 'podinfo:6\.7\.1', 'podinfo:6.8.0'` | regex replace; `\.` = a literal dot (a bare `.` means "any character") |
| `Set-Content -NoNewline $f` | write it back exactly, no extra newline at the end. Checked on 2026-12-11: no BOM added, LF line endings kept |
| `git commit -am` | stage every changed tracked file (`-a`) and commit with a message (`-m`) |

(Bash's `sed -i 's/6.7.1/6.8.0/'` does the same. The course's own docs show a
`Get-Content ... | Set-Content` line without `-Raw`/`-NoNewline`, which also works but rewrites
line endings to CRLF.)

Don't wait for the 1-minute poll if you're impatient:

```powershell
flux reconcile kustomization apps --with-source            # with the CLI
# without the CLI: tell the GitRepository "check now" by touching an annotation
kubectl -n flux-system annotate gitrepository hello-config "reconcile.fluxcd.io/requestedAt=$(Get-Date -Format o)" --overwrite
```

Watch the canary:

```powershell
kubectl -n podinfo get canary podinfo -w
```

Expected (not run; Flagger's standard progression for these settings):

```
NAME      STATUS        WEIGHT   LASTTRANSITIONTIME
podinfo   Initialized   0        ...
podinfo   Progressing   0        ...      ← canary scaled up, smoke test
podinfo   Progressing   10       ...
podinfo   Progressing   20       ...
podinfo   Progressing   30       ...
podinfo   Progressing   40       ...
podinfo   Progressing   50       ...
podinfo   Promoting     0        ...      ← new spec copied to podinfo-primary
podinfo   Finalising    0        ...
podinfo   Succeeded     0        ...
```

Each step is one `interval` (15 s), so ~2–3 minutes in total. In a second window, watch what users
get (both versions answer during the canary):

```powershell
while ($true) { (Invoke-RestMethod http://127.0.0.1:8080/version -Headers @{ Host = 'podinfo.localhost' }).version; Start-Sleep -Milliseconds 500 }
#  6.7.1 6.7.1 6.8.0 6.7.1 ... more 6.8.0 as the weight rises ... then only 6.8.0     (Ctrl+C)
```

The story is in the events:

```powershell
kubectl -n podinfo describe canary podinfo         # look at Events at the bottom
kubectl -n flagger-system logs deploy/flagger --tail=30
```

Typical Flagger event messages (expected): `New revision detected! Scaling up podinfo.podinfo`,
`Starting canary analysis for podinfo.podinfo`, `Pre-rollout check smoke-test passed`,
`Advance podinfo.podinfo canary weight 10`, ... `Copying podinfo.podinfo template spec to
podinfo-primary.podinfo`, `Routing all traffic to primary`, `Promotion completed! Scaling down
podinfo.podinfo`.

## Step 7. A canary that fails and rolls back

Make a new revision (any pod-template change counts; here the UI colour) and, while it's
progressing, send errors **through Traefik**:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-config
(Get-Content -Raw apps\podinfo\deployment.yaml) -replace '#34577c', '#b22222' | Set-Content -NoNewline apps\podinfo\deployment.yaml
git commit -am "podinfo: red UI"
git push
kubectl -n podinfo get canary podinfo -w              # wait for "Progressing 10", then in a second window:
```

```powershell
kubectl -n podinfo exec deploy/flagger-loadtester -- hey -z 1m -q 10 -c 2 -host podinfo.localhost http://traefik.traefik/status/500
```

| Piece | Meaning |
|---|---|
| `kubectl exec deploy/flagger-loadtester -- hey ...` | run `hey` inside the load tester pod (it has it installed) |
| `/status/500` | a podinfo endpoint that answers with HTTP 500 on purpose |
| `-host podinfo.localhost http://traefik.traefik` | through Traefik, so the canary's share of these 500s shows up in its success rate |

Expected (not run):

```
podinfo   Progressing   10   ...
podinfo   Progressing   10   ...      ← "Halt advancement ... success rate 71.3% < 99%" (failed check 1)
podinfo   Progressing   10   ...      ← failed check 2
podinfo   Progressing   10   ...      ← failed check 3
podinfo   Failed        0    ...      ← "Rolling back podinfo.podinfo failed checks threshold reached 3"
                                         "Canary failed! Scaling down podinfo.podinfo"
```

Users got the old version the whole time, except for ~10% of requests during < 1 minute. That's
the point.

**Note the state now:** git says "red", `podinfo-primary` runs the previous spec (blue), and the
`podinfo` Deployment holds the red spec at 0 replicas. Git and what users see **disagree**. Step 8
fixes that.

The other two ways to fail (slow responses, a failing smoke test) are Homework Exercise 4.

## Step 8. Make git match the cluster again

Flagger rolled back the **traffic**; it can't roll back **git**. Do it with a revert:

```powershell
git log --oneline -3
#  a1b2c3d podinfo: red UI
#  9f8e7d6 Release podinfo 6.8.0
git revert --no-edit HEAD          # a NEW commit that undoes the red-UI commit
git push
```

`git revert` doesn't rewrite history (no force-push): it adds the inverse commit, so the record
shows "we tried red, it failed, we reverted". Flux applies it; `podinfo`'s template now equals what
the primary already runs. Check that git and cluster agree:

```powershell
git log -1 --format=%h                                              # e.g. 5d4c3b2
kubectl -n flux-system get kustomization apps -o jsonpath='{.status.lastAppliedRevision}'; ""
#  main@sha1:5d4c3b2...                                          (expected: the same commit)
kubectl -n podinfo get deploy podinfo-primary -o jsonpath='{.spec.template.spec.containers[0].env[0].value}'; ""
#  #34577c
kubectl -n podinfo get canary podinfo
```

(The `; ""` after a `jsonpath` prints an empty line, because jsonpath output has no newline.)

What Flagger does with the reverted spec: it sees a new pod-template revision and runs a normal
analysis with it (expected to promote, since it's the known-good spec), ending `Succeeded`. Record
what *you* see: that's Homework Exercise 5.

## Step 9. The optional ClickHouse gate

`gitops/ch-gate/` is an extra Flagger **rollout webhook**: a small Python HTTP server that, when
Flagger calls it, asks ClickHouse (Day 17's traces) for the canary pods' error rate and answers 200
(pass) or 500 (fail). It needs Day 17's ClickHouse, which isn't on this cluster, so only run its
tests:

```powershell
cd C:\Workspace\aiops-training\day-22-progressive-delivery-flux-flagger\gitops\ch-gate
python -m pytest -q test_gate.py
#  .....                                                                    [100%]
#  5 passed in 0.53s                      ← real output, 2026-12-11 (a copy in $env:TEMP; needs `pip install pytest`)
```

What the tests pin down (worth reading `gate.py` for):

| Test | Rule |
|---|---|
| `not_enough_data_passes_with_a_note` | fewer than `min_requests` spans → 200 with "not enough data" (don't fail a canary nobody used) |
| `error_rate_above_threshold_fails` | 10/100 errors with max 5% → 500 |
| `at_or_below_threshold_passes` | exactly 5% → 200 |
| `query_excludes_primary_pods` | only pods whose name has no `-primary-`: judge the **canary**, not everybody |
| `service_name_is_validated` | a service name with `'` is rejected: no SQL injection through the webhook's metadata |

And in `do_POST`: *any* exception → 500. A gate that can't decide must **fail**, never pass
silently.

If you do have Day 17's ClickHouse, the Secret line from `ch-gate.yaml`, in PowerShell (decode the
Day 17 password without `base64 -d`, never typing it):

```powershell
kubectl create namespace gates
$b64 = kubectl -n observability get secret clickhouse-credentials -o jsonpath='{.data.password}'
$pw  = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
kubectl -n gates create secret generic ch-gate --from-literal=CLICKHOUSE_PASSWORD=$pw
Remove-Variable b64, pw
kubectl -n gates create configmap ch-gate-code --from-file=day-22-progressive-delivery-flux-flagger\gitops\ch-gate\gate.py
kubectl apply -f day-22-progressive-delivery-flux-flagger\gitops\ch-gate\ch-gate.yaml
```

---

# Part D: Clean up

Order matters: remove the Flux objects first (with `prune: true`, deleting a Flux Kustomization
deletes what it applied), then Flux itself.

```powershell
cd C:\Workspace\aiops-training
kubectl delete -f heyjobs-labs\day22\flux-sync.yaml          # apps + infrastructure: podinfo, Flagger, load tester go away
kubectl get ns podinfo flagger-system                         # wait until both are gone (NotFound)
kubectl delete crd canaries.flagger.app metrictemplates.flagger.app alertproviders.flagger.app   # Helm leaves CRDs behind
kubectl delete -f https://github.com/fluxcd/flux2/releases/download/v2.10.0/install.yaml          # Flux, its CRDs, flux-system
kubectl -n platform scale deploy/forgejo-runner --replicas=1   # the runner back
```

Keep `heyjobs-labs\hello-config` and the Forgejo repo: Days 23 and 25 add apps to it. If you want
Flux to stay for Day 23, skip the last three Flux lines and only scale the runner when you need CI.

To revoke the Flux token: Forgejo → avatar → **Settings → Applications** → delete
`flux-hello-config`.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `The term 'TOKEN=...' is not recognized` | Bash variable syntax | `$TOKEN = ...` |
| `flux_.zip` / 404 when downloading the CLI | `"$v_windows"` read as variable `$v_windows` | `"${v}_windows"` |
| `Invoke-RestMethod`: *remote name could not be resolved: 'forgejo.localhost'* | Windows doesn't resolve `*.localhost` | `http://127.0.0.1:8080/...` + `-Headers @{ Host = 'forgejo.localhost' }` |
| `git push`: `Push to create is not enabled` + 403 | repo not created yet | create `hello-config` (Step 3), push again |
| `GitRepository` READY False, `authentication required` / `401` | wrong or missing `forgejo-auth`, or token without `read:repository` | recreate the Secret (Step 3); `kubectl -n flux-system describe gitrepository hello-config` |
| `GitRepository` READY False, `repository not found` | URL still says `student` | use my `flux-sync.yaml` (owner `labadmin`) |
| `GitRepository` Stalled, reason `InsecureConnectionsDisallowed` | your source-controller runs with `--insecure-allow-http=false` (plain `http://` refused) | the stock `install.yaml` I read doesn't set it; if yours does, see the course note in `flux-sync.yaml` (TLS, SSH key, or OCIRepository) |
| `apps`: `dependency 'flux-system/infrastructure' is not ready` for minutes | Flagger/Prometheus still pulling, or a HelmRelease failed | `kubectl -n flux-system get helmrelease -A`; `kubectl -n flagger-system get pods` |
| HelmRelease: `failed to fetch Helm repository index` | no internet from the cluster / `flagger.app` down | `kubectl -n flagger-system describe helmrepository flagger` |
| `no matches for kind "Canary"` in `apps` | applied before Flagger's CRDs existed | that's what `dependsOn` prevents; check `infrastructure` is Ready |
| `podinfo.localhost:8080` → 404 | TraefikService not created yet (canary not initialised) | `kubectl -n podinfo get canary`; wait for `Initialized` |
| Canary stuck `Progressing 0`, "Halt advancement ... no values found for metric" | no traffic, or Prometheus doesn't see Traefik | load tester running? Step 4 annotations present? `kubectl -n flagger-system logs deploy/flagger` |
| Canary fails at once with `pre-rollout` errors | smoke test command fails | `kubectl -n podinfo logs deploy/flagger-loadtester` |
| You edited a file but the cluster didn't change | not committed, or not pushed | `git status`, `git log origin/main -1`; Flux reads **only** the remote |
| You `kubectl edit`ed something and it reverted | Flux re-applied git (drift correction) | change it in git |
| `kubectl patch -p '{"spec":...}'` fails with *invalid character* | PowerShell 5.1 stripped the inner quotes | `--patch-file FILE.yaml`, or `-p '{\"spec\":...}'` |
| `helm upgrade` changed Traefik's version | no `--version` | always pin `--version` to `helm list`'s chart version |
| Pods `Pending`, node memory full | everything at once on 8 GB | Part A: scale the runner and the unused Flux controllers to 0 |

---

# Part F: Cheat sheet

```powershell
# Flux
kubectl apply -f https://github.com/fluxcd/flux2/releases/download/v2.10.0/install.yaml
kubectl -n flux-system get gitrepository,kustomization,helmrelease -A
kubectl -n flux-system describe gitrepository hello-config                 # why is it not Ready?
kubectl -n flux-system annotate gitrepository hello-config "reconcile.fluxcd.io/requestedAt=$(Get-Date -Format o)" --overwrite   # check now
kubectl -n flux-system logs deploy/source-controller --tail=20
kubectl -n flux-system logs deploy/kustomize-controller --tail=20
flux get all -A ; flux reconcile kustomization apps --with-source ; flux logs --level=error    # with the CLI
flux suspend kustomization apps ; flux resume kustomization apps                              # pause/unpause GitOps

# A release
(Get-Content -Raw $f) -replace 'OLD', 'NEW' | Set-Content -NoNewline $f
git commit -am "Release X"; if ($?) { git push }

# Flagger
kubectl -n podinfo get canary -w
kubectl -n podinfo describe canary podinfo
kubectl -n flagger-system logs deploy/flagger -f
kubectl -n podinfo exec deploy/flagger-loadtester -- hey -z 1m -q 10 -c 2 -host podinfo.localhost http://traefik.traefik/status/500   # make it fail

# Rollback in git
git revert --no-edit HEAD; if ($?) { git push }

# Through Traefik from PowerShell
Invoke-RestMethod http://127.0.0.1:8080/version -Headers @{ Host = 'podinfo.localhost' }
curl.exe -s http://podinfo.localhost:8080/version
```
