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

---

## 3. Gotchas

- `python3 -m venv && source ...` → `python -m venv .venv; .\.venv\Scripts\Activate.ps1`.
- Mount the Gatus config as a **folder**; `subPath` single files never update.
- Config reload takes up to ~1 minute (kubelet sync); memory storage loses history on restart.
- `[RESPONSE_TIME]` is ms; the API's `duration` is **ns**.
- `apps-v2.yaml` contains `kind: Namespace apps`: never `kubectl delete -f` it.
- The Gatus endpoint **name** = Keep's `service` label: that's what lets Keep correlate Gatus and
  ClickHouse alerts into one incident.
- Re-running Day 20's `create-secrets.ps1` changes the Gatus key: recreate `gatus-keep` and restart Gatus.
- A wrong key is silent in Keep: only Gatus's log shows the failed POST.

---

## 4. Results (fill in)

| Thing | Mine |
|---|---|
| Python tests (course) | ... (expected 13 passed) |
| My app tests | 6 passed (2026-12-11) |
| Readiness break: pod READY / endpoints | ... |
| Liveness break: restarts after | ... s |
| hello-go down → Keep firing after / resolved after | ... / ... |
| Tuned values for hello-java (Ex 6) | interval ..., failure-threshold ..., condition ... |

## 5. What broke, and how I found it

- ...
