# LEARNING: Health endpoints, probes and Gatus (Day 21)

A reference for Day 21: **`/healthz`, `/readyz`, `/version`**, the three **Kubernetes probes**, and
**Gatus** as an outside-in checker that alerts into **Keep** (Day 20). Companion to Days 17–20.
Written for future me.

---

## 0. The pieces

| Piece | Where | Notes |
|---|---|---|
| hello apps 1.2 / 1.1 | `apps-v2.yaml`, ns `apps` | startup + liveness on `/healthz`, readiness on `/readyz`, `APP_VERSION` env |
| Gatus `ghcr.io/twin/gatus:v5.38.0` | ns `gatus`, http://status.localhost:8080 | config from ConfigMap `gatus-config` (folder mount), memory storage |
| Secret `gatus-keep` | key `KEEP_API_KEY` = Keep's `KEEP_GATUS_API_KEY` | `${KEEP_API_KEY}` in the config |
| My app `greeter-api` | `heyjobs-labs/day21/ex1-greeter-api/` | 6 tests pass |
| My fixed Gatus folder | `heyjobs-labs/day21/gatus/` | `keep` check ignores redirects; alerts carry a `runbook` label |
| Runbook | `heyjobs-labs/day21/runbooks/outside-in-check.md` | the link in every Gatus alert |

Cluster facts used by the config: kube-dns `10.96.0.10`, Traefik Service `traefik.traefik:80`, no
`data` namespace (postgres check red).

---

## 1. Mental model

| | healthz / liveness | readyz / readiness | startup |
|---|---|---|---|
| question | alive? | take traffic now? | finished starting? |
| checks | nothing but "I answer" | own critical deps | same as liveness |
| on failure | **restart** | **out of the Service**, no restart | wait, then restart |
| here | 3 × 10 s | 2 × 5 s | 30 × 2 s |

- Liveness checking a dependency = every pod restarts when the DB blips: an outage you made worse.
- Readiness protects rollouts: a new pod that never gets ready leaves the old one serving.
- Outside-in (Gatus) tells you **whether**; inside-out (Days 17–20) tells you **why**. Gatus still
  works when the telemetry pipeline is dead.
- Gatus alert timing: `interval × failure-threshold` to fire, `interval × success-threshold` to resolve.

---

## 2. Key commands (PowerShell)

```powershell
kubectl -n apps describe pod -l app=hello-py | Select-String 'probe failed|Killing'
kubectl -n apps set env deploy/hello-py PGHOST=no-such-db.apps PGCONNECT_TIMEOUT=1   # readiness break; NAME- to undo
$k = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n keep get secret keep-auth -o jsonpath='{.data.KEEP_GATUS_API_KEY}')))
kubectl -n gatus create secret generic gatus-keep --from-literal=KEEP_API_KEY=$k
kubectl apply -k heyjobs-labs\day21\gatus                 # my copy of the config
kubectl -n gatus logs deploy/gatus -f
(Invoke-RestMethod http://127.0.0.1:8080/api/v1/endpoints/statuses -Headers @{ Host = 'status.localhost' }) | Select-Object name, group
kubectl -n apps scale deploy/hello-go --replicas=0         # outside-in drill (=1 to recover)
```

The same in cmd.exe (what TUTORIAL.md uses):

```bat
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day20\cmd;C:\Workspace\aiops-training\heyjobs-labs\day21\cmd
kubectl -n apps get events --field-selector reason=Unhealthy
kubectl -n apps patch deploy hello-py --type=json -p "[{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/livenessProbe/httpGet/path\",\"value\":\"/nope\"}]"
new-gatus-secret
kubectl apply -k heyjobs-labs\day21\gatus
curl.exe -s http://status.localhost:8080/api/v1/endpoints/statuses | jq -r ".[] | [.group, .name, (.results[-1].success|tostring)] | @tsv"
keep-api "/alerts?limit=50" | jq -r ".[] | select(.source | index(""gatus"")) | [.status, .name] | @tsv"
curl.exe -s http://mail.localhost:8080/api/v1/messages | jq -r ".messages[:3][] | [.Created, .Subject] | @tsv"
```

---

## 3. Gotchas

- `python3 -m venv && source ...` → `python -m venv .venv; .\.venv\Scripts\Activate.ps1`.
- Mount the Gatus config as a **folder**; `subPath` single files never update.
- Config reload takes up to ~1 minute (kubelet sync); memory storage loses history on restart.
- `[RESPONSE_TIME]` is ms; the API's `duration` is **ns**.
- `apps-v2.yaml` contains `kind: Namespace apps`: never `kubectl delete -f` it.
- The Gatus endpoint **name** = Keep's `service` label: that's what lets Keep correlate Gatus and
  ClickHouse alerts into one incident.
- Re-running Day 20's `new-keep-secrets` changes the Gatus key: run `new-gatus-secret` again and restart Gatus.
- A config reload keeps the result history but **not** the alert state: a firing alert is sent again.
- Delete Gatus only after the `resolved` went out, or Keep's alert stays firing and keeps escalating.
- A wrong key is silent in Keep: only Gatus's log shows the failed POST.

---

## 4. Results (run in cmd.exe, 2026-12-21)

| Thing | Mine |
|---|---|
| Python tests (course) | 13 passed |
| My app tests | 6 passed |
| Readiness break: pod READY / endpoints | new pod `0/1 Running`, 0 restarts; EndpointSlice `ready=false`; old pod kept serving |
| Liveness break: restarts after | hello-py: 2 restarts in 3.5 min (404 → `failed liveness probe, will be restarted`); hello-go/java: never (catch-all route) |
| hello-go down → Keep firing after / resolved after | ~1 min after the pod was gone (3 × 30 s) / ~1.5 min after scale to 1 (rollout + 2 × 30 s) |
| Emails | `[firing] critical: hello-go failed an outside-in check` → `[ESCALATED] ...` to bob after 5 min → `[resolved] ...` |
| Config hot reload | ~30 s after `kubectl apply -k`, no pod restart |
| Tuned values for hello-java (Ex 6) | interval ..., failure-threshold ..., condition ... |

## 5. What broke, and how I found it

- **The `keep` check was always red**: the API's `errors` field said `lookup keep.localhost on
  10.96.0.10:53: no such host`. Gatus followed Keep's 307 to a `*.localhost` URL that only exists
  on the PC. Fix: `client: {ignore-redirect: true}`, then `[STATUS]` is the 307.
- **Gatus alert in Keep, but no email**: `keep-api /workflows` showed workflow 20 `error`; its
  `/runs` said `Could not find key 'alert.labels.runbook'`. Gatus's body had no runbook label. Fix:
  add one (every alert should link a runbook anyway).
- **Liveness on `/nope` didn't restart hello-go**: `curl.exe -w "%{http_code}"` → 200. Go and Java
  have a catch-all `/` route. Only hello-py's Flask answers 404.
- **hello-py restarted once on deploy**: events said `failed startup probe`. Busy node: gunicorn not
  listening within 60 s, and the startup probe's default 1 s timeout.
- `describe pod -l app=hello-py | findstr "Readiness probe failed"` found nothing with two pods;
  `get events --field-selector reason=Unhealthy` did.
- After a Docker Desktop restart: ~10 min of `kubectl` timeouts (everything starting at once), and
  OpenBao's dev-mode secrets were gone.
