# Day 22 homework: answers, in detail

Assignments: `day-22-progressive-delivery-flux-flagger/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs\day22\`. Commands are for
Windows PowerShell 5.1; the config repo is `C:\Workspace\aiops-training\heyjobs-labs\hello-config`.

**Status on 2026-12-11:** Flux and Flagger were **not installed** (the cluster was shared with other
work that day), so none of the exercises was run in the cluster. What I did check: the rolling
update numbers (arithmetic, below), that my exercise folders render with `kubectl kustomize`, and
the Flagger webhook payload format against the Flagger docs. Everything marked *expected* is what
you should see, not something I captured. Fill in your own proof under each exercise.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Rolling update math | the numbers + a `kubectl get pods -w` capture | [`ex1-rolling.yaml`](ex1-rolling.yaml) to run; numbers below |
| 2 | A Flux-synced app | `apps/hello-py/` in `hello-config` + its Flux Kustomization | [`ex2-hello-py/`](ex2-hello-py/) |
| 3 | A canary that promotes | the weights in order | [`ex3-hello-py-canary/`](ex3-hello-py-canary/) |
| 4 | Three failing canaries | notes per failure | commands below |
| 5 | Revert in git | `git revert` + Flux revision = cluster | commands below |
| 6 | Tell Keep | an `event` webhook | snippet below (needs Day 20's Keep) |
| 7 | Break it | diagnosis notes | commands below |

---

## Exercise 1: Rolling update math

> For 4 replicas, write the number of pods that can be unavailable and the maximum total during an
> update for `maxSurge: 50%, maxUnavailable: 0` and for `maxSurge: 0, maxUnavailable: 1`. Prove one
> of them with `kubectl get pods -w`.

### Solution: the numbers

Rules: `maxSurge` as a percentage rounds **up**, `maxUnavailable` as a percentage rounds **down**.
"Maximum total" = `replicas + maxSurge`; "can be unavailable" = `maxUnavailable`.

| Strategy (replicas = 4) | maxSurge | maxUnavailable | Max pods at once | Min available | Can be unavailable |
|---|---|---|---|---|---|
| `maxSurge: 50%, maxUnavailable: 0` | ⌈4 × 0.5⌉ = **2** | 0 | **6** | 4 | **0** |
| `maxSurge: 0, maxUnavailable: 1` | 0 | **1** | **4** | 3 | **1** |

- The first never loses capacity but needs room for 2 extra pods (on a full node they stay
  `Pending` and the rollout stalls). It replaces pods in batches of up to 2.
- The second needs no extra room but runs at 3/4 capacity during the update, one pod at a time.
- Both can't be 0: Kubernetes rejects `maxSurge: 0, maxUnavailable: 0` (no way to make progress).

### Solution: the proof

[`ex1-rolling.yaml`](ex1-rolling.yaml): namespace `rolling-lab`, 4 podinfo pods, the first strategy,
and `minReadySeconds: 10` so each step is slow enough to see.

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day22
kubectl apply -f ex1-rolling.yaml
kubectl -n rolling-lab rollout status deploy/web          # 4/4 first

# window 2: watch
kubectl -n rolling-lab get pods -w

# window 1: trigger a rollout (a new pod template)
kubectl -n rolling-lab set image deploy/web podinfod=ghcr.io/stefanprodan/podinfo:6.8.0
```

`kubectl set image` is fine here: this namespace isn't managed by Flux (never do it to podinfo
itself, Flux would undo it).

Expected for variant A (not run): right after the change, **2 new pods** appear
(`ContainerCreating` → `Running 0/1` → `1/1`) while all **4 old ones stay `Running 1/1`**: 6 pods.
Only after the new ones have been Ready for 10 s are 2 old ones `Terminating`, then 2 more new ones
start, and so on. Count the `1/1` lines at any moment: never fewer than 4.

To make the count easy, a second watcher that prints totals every 2 s:

```powershell
while ($true) {
  $p = kubectl -n rolling-lab get pods --no-headers
  $ready = @($p | Where-Object { $_ -match '\s1/1\s+Running' }).Count
  "{0:HH:mm:ss}  total={1}  ready={2}" -f (Get-Date), @($p).Count, $ready
  Start-Sleep 2
}
```

- `kubectl ... --no-headers` gives one text line per pod; `@(...)` makes it a list even with one line.
- `-match '\s1/1\s+Running'` keeps lines whose READY column is `1/1`.
- `"{0:HH:mm:ss}" -f (Get-Date)` prints the time.

Variant B: edit the file to `maxSurge: 0` / `maxUnavailable: 1` and `kubectl apply -f
ex1-rolling.yaml`. That alone starts no rollout: only the strategy changed, not the pod template.
(Careful: the file still says image `6.7.1`, so if you already moved to `6.8.0`, the apply itself
*is* the next rollout. Either way, watch it.) Expected: total stays **4**, ready drops to **3** while one pod is
replaced, one at a time.

Clean up: `kubectl delete ns rolling-lab`.

Your capture: paste the `total=... ready=...` lines here: ...

---

## Exercise 2: A Flux-synced app

> Add a second app (your own app, or the hello apps with the probes from Day 21) to `hello-config`
> under `apps/`, with its own Flux Kustomization.

### Solution

I picked `hello-py` (image `hello-py-app:1.1`, which exists locally). Files:
[`ex2-hello-py/`](ex2-hello-py/): `namespace.yaml` (`hello`), `deployment.yaml` (2 replicas,
startup/liveness/readiness probes on `/healthz`), `service.yaml`, `ingressroute.yaml`
(`hello-py.localhost`), `kustomization.yaml`, and `flux-kustomization.yaml` (the Flux object).

Why a **separate** Flux Kustomization instead of adding to `apps`: `apps` points at
`./apps/podinfo` only. A second object `apps-hello-py` → `./apps/hello-py` means the two apps
reconcile, fail and get suspended **independently** (a broken hello-py doesn't block podinfo).

```powershell
# 1. the image has no registry: put it into the kind node
kind load docker-image hello-py-app:1.1 --name ai-ops-training

# 2. add the folder to the config repo (everything except the Flux object itself)
$cfg = 'C:\Workspace\aiops-training\heyjobs-labs\hello-config'
New-Item -ItemType Directory -Force "$cfg\apps\hello-py" | Out-Null
Copy-Item C:\Workspace\aiops-training\heyjobs-labs\day22\ex2-hello-py\* "$cfg\apps\hello-py\" -Exclude flux-kustomization.yaml
cd $cfg
kubectl kustomize apps\hello-py          # check it renders before pushing
git add apps\hello-py
git commit -m "Add hello-py under Flux"
git push

# 3. the app's own Flux Kustomization (applied once by hand, like flux-sync.yaml)
kubectl apply -f C:\Workspace\aiops-training\heyjobs-labs\day22\ex2-hello-py\flux-kustomization.yaml
kubectl -n flux-system get kustomization apps-hello-py -w
```

| Piece | Meaning |
|---|---|
| `kind load docker-image IMG --name ai-ops-training` | copy a local image into the kind node's containerd, so `imagePullPolicy: IfNotPresent` finds it |
| `Copy-Item SRC\* DEST\ -Exclude X` | copy the folder's files except `flux-kustomization.yaml` (it's a cluster object, not part of the app folder) |
| `kubectl kustomize DIR` | render locally what Flux will apply (checked: renders Namespace, Service, Deployment, IngressRoute) |
| `wait: true` in the Flux Kustomization | it reports Ready only when the Deployment's rollout finished, i.e. the **probes passed** |

Expected (not run):

```
NAME            READY   STATUS
apps-hello-py   True    Applied revision: main@sha1:...
```

```powershell
kubectl -n hello get deploy,pods
curl.exe -s http://hello-py.localhost:8080/healthz          # {"status":"ok"}
```

### Things to notice

- If `/readyz` exists in your image (Day 21's 1.2 added it), point `readinessProbe` at it. I used
  `/healthz` for all three because 1.2 isn't built on this machine.
- Should the Flux Kustomization itself be in git? In a real setup, yes (a `clusters/heyjob-local/`
  folder that Flux applies first: "app of apps"). Here it's applied by hand to keep one level.

---

## Exercise 3: A canary that promotes

> Release a new version of your own app through the canary and record the weights in order.

### Solution

Turn Exercise 2's hello-py into a canary: [`ex3-hello-py-canary/`](ex3-hello-py-canary/) adds
`canary.yaml` (same policy as podinfo, load test against `hello-py.localhost/healthz`), replaces
`ingressroute.yaml` (now → `TraefikService`), and a `kustomization.yaml` **without** `service.yaml`
(Flagger owns the Services now; Flux pruning it and Flagger re-creating it would fight).

```powershell
$cfg = 'C:\Workspace\aiops-training\heyjobs-labs\hello-config'
cd $cfg
Copy-Item C:\Workspace\aiops-training\heyjobs-labs\day22\ex3-hello-py-canary\* apps\hello-py\ -Force
git rm -q apps\hello-py\service.yaml
git add apps\hello-py
git commit -m "hello-py: release through a Flagger canary"
git push
kubectl -n hello get canary hello-py -w        # Initialized, then hello-py-primary serves
```

Now release a "new version". Any pod-template change is a new revision; a version bump is the
honest one. Without a new image build, bump the `APP_VERSION` env (the app reports it on
`/version`):

```powershell
$f = 'apps\hello-py\deployment.yaml'
(Get-Content -Raw $f) -replace 'value: "1.1"', 'value: "1.1.1"' | Set-Content -NoNewline $f
git commit -am "Release hello-py 1.1.1"; if ($?) { git push }
kubectl -n hello get canary hello-py -w
```

(With a real new image: `docker build -t hello-py-app:1.2 ...`, `kind load docker-image
hello-py-app:1.2 --name ai-ops-training`, change `image:` in the commit.)

Expected weights in order (not run): `0 (Progressing) → 10 → 20 → 30 → 40 → 50 → Promoting 0 →
Finalising 0 → Succeeded 0`.

Record with timestamps:

```powershell
kubectl -n hello get canary hello-py -w --output-watch-events | ForEach-Object { "{0:HH:mm:ss} {1}" -f (Get-Date), $_ }
```

Your list: ...

### Things to notice

- Promotion took about `5 steps × 15 s` + promotion. Halve `interval` and it's faster, but each
  check sees less traffic.
- `kubectl -n hello get deploy` during the canary: `hello-py` (the canary) up, `hello-py-primary`
  serving; afterwards `hello-py` is 0 again and `hello-py-primary` has the new spec.

---

## Exercise 4: A canary that rolls back, on purpose

> Make a failing canary three different ways (HTTP 500s, slowness over the p99 limit, and a failing
> `pre-rollout` smoke test).

### Solution

Use podinfo: it has built-in endpoints for errors (`/status/{code}`) and delays (`/delay/{seconds}`).
Each attempt needs a **new revision** (change the UI colour each time) and then the fault.

**a) HTTP 500s.** Tutorial Step 7: new revision, then while `Progressing`:

```powershell
kubectl -n podinfo exec deploy/flagger-loadtester -- hey -z 1m -q 10 -c 2 -host podinfo.localhost http://traefik.traefik/status/500
```

Expected: `Halt advancement podinfo-canary.podinfo success rate xx% < 99%` three times →
`Rolling back ... failed checks threshold reached 3` → `Failed`.

**b) Slowness over the p99 limit (500 ms).**

```powershell
kubectl -n podinfo exec deploy/flagger-loadtester -- hey -z 1m -q 5 -c 2 -host podinfo.localhost http://traefik.traefik/delay/1
```

`/delay/1` answers after 1 s → p99 ≈ 1000 ms > 500. Expected: `Halt advancement ... request
duration 1.0xs > 500ms` (×3) → `Failed`.

**c) A failing `pre-rollout` smoke test.** Change the test in git, together with a new revision, so
it fails before any traffic moves:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-config
$c = 'apps\podinfo\canary.yaml'
(Get-Content -Raw $c) -replace 'grep -q version', 'grep -q no-such-field' | Set-Content -NoNewline $c
(Get-Content -Raw apps\podinfo\deployment.yaml) -replace '#[0-9a-f]{6}', '#2e8b57' | Set-Content -NoNewline apps\podinfo\deployment.yaml
git commit -am "podinfo: green UI + a smoke test that fails on purpose"; if ($?) { git push }
kubectl -n podinfo get canary podinfo -w
```

Expected: weight stays **0** the whole time; events say `Halt advancement podinfo.podinfo
pre-rollout check smoke-test failed` (×3) → `Failed`. Users never saw the new version, not even
10% of them. Afterwards **revert the smoke-test change** (Exercise 5).

### Model notes for each

| Failure | Caught by | Traffic the canary got | Time to Failed |
|---|---|---|---|
| 500s | `request-success-rate` < 99 | 10% for ~45 s | ≈ threshold × interval ≈ 45 s after errors start |
| slow | `request-duration` p99 > 500 ms | 10% for ~45 s | same |
| smoke test | `pre-rollout` webhook | **0%** | ≈ 45 s |

- The metric windows are `interval: 1m`: a short burst of errors keeps failing checks for up to a
  minute after it stops.
- Your error % is diluted: the 500s go through the weighted route, and the success rate is computed
  only for the canary's share, from all traffic it got (including the load tester's good requests).
- Write down the exact event messages you saw: ...

---

## Exercise 5: Revert in git

> After an automatic rollback, use `git revert`, push, and show Flux reconcile to a state that
> matches the cluster.

### Solution

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-config
git log --oneline -3
git revert --no-edit HEAD            # undo the commit whose canary failed
git push
kubectl -n flux-system annotate gitrepository hello-config "reconcile.fluxcd.io/requestedAt=$(Get-Date -Format o)" --overwrite

# proof: git and cluster agree
$sha = git rev-parse HEAD
$applied = kubectl -n flux-system get kustomization apps -o jsonpath='{.status.lastAppliedRevision}'
"git:     $sha"
"applied: $applied"
if ($applied -like "*$sha") { 'MATCH' } else { 'not yet: wait a minute and run again' }

kubectl -n podinfo get canary podinfo
kubectl -n podinfo get deploy podinfo podinfo-primary -o custom-columns=NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image,COLOR:.spec.template.spec.containers[0].env[0].value
```

| Piece | Meaning |
|---|---|
| `git revert --no-edit HEAD` | new commit = the inverse of the last one, default message "Revert ..." |
| `git rev-parse HEAD` | the full commit hash |
| `lastAppliedRevision` | what Flux last applied: `main@sha1:<hash>` |
| `-like "*$sha"` | wildcard match: does it end with my hash? |
| `custom-columns=` | a table of exactly the fields I want (no jq needed) |

Expected (not run): `MATCH`; `podinfo` and `podinfo-primary` show the same image and colour;
Flagger may run one short analysis for the reverted spec, ending `Succeeded`.

### Things to notice

- Why revert and not `git reset --hard` + force-push: history stays honest (the failed attempt is
  recorded), nobody else's clone breaks, and it's the same "release = commit" path.
- If you reverted the **smoke-test** change of Exercise 4c too, revert both commits:
  `git revert --no-edit HEAD~1..HEAD` (oldest-first range of the last two).

---

## Exercise 6: Tell Keep

> Configure a Flagger `event` webhook (or alert provider) that posts to Keep's `/alerts/event` when
> a canary fails.

### Status

Day 20's Keep is **not installed** on this cluster, so this is configuration only. Two facts I
checked in the docs (2026-12-11):

- Flagger's `event` webhook POSTs JSON for **every** event: `{"name", "namespace", "phase",
  "checksum", "metadata": {"eventMessage", "eventType", "timestamp"}}`, with `phase` one of
  Initialized, Waiting, Progressing, Promoting, Finalising, Succeeded, **Failed**. The Flagger docs
  list no field for custom HTTP **headers** on webhooks.
- Keep's `/alerts/event` authenticates with an `X-API-KEY` header; some Keep provider guides use an
  `?api_key=` query parameter instead (e.g. the ThousandEyes guide). Since Flagger can't add a
  header, the query parameter is the way in; confirm it works on your Keep version.

### Solution

1. **See the payload first**, with Day 20's echo sink (no key needed):

   ```yaml
   # add under analysis.webhooks in apps/podinfo/canary.yaml
       - name: tell-echo
         type: event
         url: http://echo-sink.keep/
   ```

   `kubectl -n keep logs deploy/echo-sink` then shows one JSON body per Flagger event.

2. **Then Keep.** Create a Keep API key with the `webhook` role (Keep UI → Settings → API keys).
   The service name of Keep's backend depends on the chart: `kubectl -n keep get svc`. Then:

   ```yaml
       - name: tell-keep
         type: event
         url: http://keep-backend.keep:8080/alerts/event?api_key=REPLACE_ME
   ```

3. **Only failures.** The `event` webhook fires on everything; filter in Keep: a Keep workflow or
   alert rule that matches `phase == "Failed"` (or the event message containing "Rolling back").
   Alternatively use a `rollback`-adjacent signal: Flagger's alerting (`analysis.alerts` with an
   `AlertProvider`, `severity: error`) sends only errors, but its providers are chat tools
   (Slack/Teams/Discord/...), not Keep.

### Things to notice

- **The key is now in git.** Acceptable in a private lab repo with a webhook-only key; in a company,
  put a tiny relay in the cluster that adds the header from a Secret, or use an `AlertProvider`
  with `secretRef` (the address lives in a Secret, not in git).
- Test it with Exercise 4a: you should get ~10 events per canary, one with `"phase": "Failed"`.

---

## Exercise 7: Break it

> Make the Flux Secret `forgejo-auth` wrong, push a change, and diagnose why nothing rolls out.

### Solution

```powershell
# 1. break it (replace the Secret in place)
kubectl -n flux-system create secret generic forgejo-auth --from-literal=username=labadmin `
  --from-literal=password=wrong --dry-run=client -o yaml | kubectl apply -f -

# 2. push a change that SHOULD roll out
cd C:\Workspace\aiops-training\heyjobs-labs\hello-config
(Get-Content -Raw apps\podinfo\deployment.yaml) -replace '#[0-9a-f]{6}', '#8a2be2' | Set-Content -NoNewline apps\podinfo\deployment.yaml
git commit -am "podinfo: purple UI"; if ($?) { git push }

# 3. diagnose, top-down: is the change in git? did Flux get it? did it apply it?
git log origin/main -1 --format=%h                           # yes, it's in Forgejo
kubectl -n flux-system get gitrepository,kustomization
kubectl -n flux-system describe gitrepository hello-config   # Conditions + Events
kubectl -n flux-system logs deploy/source-controller --tail=20
```

| Piece | Meaning |
|---|---|
| `create secret ... --dry-run=client -o yaml \| kubectl apply -f -` | build the Secret as YAML without sending it, then apply: **replaces** an existing Secret (plain `create` would say "already exists") |
| `git log origin/main -1` | what the remote has (after the push) |

Expected (not run): the `GitRepository` is `READY False` with a message like `failed to checkout
and determine revision: unable to clone '...hello-config.git': authentication required` (exact
wording depends on the Flux version). The two `Kustomization`s stay **`READY True`**, still on the
**old** revision. podinfo keeps serving the old version, the canary never starts.

### Diagnosis (model answer)

- **Nothing fails loudly.** The apps look healthy because they *are* healthy: they're the last good
  state. Only the *source* is broken, so the symptom is "my change never arrives". The giveaway is
  `lastAppliedRevision` ≠ `git rev-parse origin/main`.
- Work top-down: **git** (is the commit in the remote?) → **source** (`GitRepository` Ready? which
  revision?) → **apply** (`Kustomization` Ready? which revision?) → **rollout** (Canary).
- In a company, alert on `GitRepository`/`Kustomization` not Ready for N minutes (Flux's
  notification-controller `Alert` + `Provider`, or Prometheus metrics `gotk_reconcile_condition`).
  Same lesson as Day 10's runner: a stalled pipeline shows no red.

Fix, then confirm the purple version canaries through:

```powershell
$tok = Invoke-RestMethod -Method Post "$FJ/users/labadmin/tokens" -Headers $FJ_H -ContentType application/json `
  -Body '{"name":"flux-hello-config-2","scopes":["read:repository"]}'
kubectl -n flux-system create secret generic forgejo-auth --from-literal=username=labadmin `
  --from-literal=password=$($tok.sha1) --dry-run=client -o yaml | kubectl apply -f -
Remove-Variable tok
kubectl -n flux-system annotate gitrepository hello-config "reconcile.fluxcd.io/requestedAt=$(Get-Date -Format o)" --overwrite
kubectl -n flux-system get gitrepository hello-config -w
```

(`$FJ` / `$FJ_H` from tutorial Step 3; set them again in a new window. A new token `name` because
the first one exists.)

Your notes: the exact message you saw: ...
