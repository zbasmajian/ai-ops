# Day 21 homework: answers, in detail

Assignments: `day-21-is-my-app-up-gatus/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). Commands are Windows PowerShell 5.1.

**Status (2026-12-11):** Exercise 1's app and tests are real and the tests **pass** (`6 passed`, run
with the Python venv in `day-02-docker-basics/python-hello/.venv` on a temp copy). The image was not
built and nothing was deployed (shared cluster, low memory), so Exercises 2–7 give the config, the
commands and the **expected** results; the Gatus log lines and Keep states are yours to capture.

| # | Exercise | Deliverable | Status |
|---|---|---|---|
| 1 | Endpoints and probes in your own app | `ex1-greeter-api/` | ✅ code + tests (pass) + manifest |
| 2 | Three Gatus endpoints | config snippet | below |
| 3 | Fail one on purpose | log lines | commands below |
| 4 | Webhook to Keep | firing + resolved | commands below |
| 5 | Deduplicate with a ClickHouse alert | incident + decision | below |
| 6 | Tune against flapping | tuned values + reasoning | below |
| 7 | Break it | diagnosis | below |

---

## Exercise 1: Endpoints and probes in your own app

> Add `/healthz`, `/readyz` and `/version` to one of your own apps (not the hello apps), give its
> Deployment startup, liveness and readiness probes; one test per endpoint, including a failing
> readiness test.

### Solution: [`ex1-greeter-api/`](ex1-greeter-api/)

My `greeter.py` from `hello-labs` (Day 10) turned into a small API, **greeter-api**:

| File | What |
|---|---|
| `app.py` | `/greet?name=` (the business endpoint), `/healthz` (no checks), `/readyz` (checks `DEPENDENCY_URL` with a 1 s timeout; 503 `{"status":"not ready","dependency":"unavailable"}` if it fails), `/version` (`APP_VERSION`, `GIT_SHA`) |
| `greeter.py` | copied from `hello-labs` |
| `test_app.py` | 6 tests: greet, healthz, readyz without dependency, **readyz failing** (dependency on `127.0.0.1:9`, connection refused → 503), **healthz stays 200 when the dependency is down**, version |
| `Dockerfile` | python:3.12-slim, gunicorn, runs as user 65532 |
| `k8s.yaml` | Deployment with startup (`/healthz`, 2 s × 30), liveness (`/healthz`, 10 s × 3, timeout 2), readiness (`/readyz`, 5 s × 2, timeout 2); `DEPENDENCY_URL=http://hello-py.apps/healthz`; Service; Ingress `greeter.localhost` |

The test I'm proudest of is `test_healthz_stays_ok_when_dependency_is_down`: it pins down the rule
"liveness must not follow dependencies".

### Run the tests

```powershell
cd heyjobs-labs\day21\ex1-greeter-api
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt pytest==8.3.3
pytest -q
deactivate
cd C:\Workspace\aiops-training
```

Real output (2026-12-11, same packages, temp copy):

```
......                                                                   [100%]
6 passed in 13.02s
```

(The 13 s is the request to the dead port plus Flask start-up on a busy laptop; it's 1–2 s on an idle one.)

### Deploy it

```powershell
docker build -t greeter-api:1.0 heyjobs-labs\day21\ex1-greeter-api
kind load docker-image greeter-api:1.0 --name ai-ops-training
kubectl apply -f heyjobs-labs\day21\ex1-greeter-api\k8s.yaml
kubectl -n apps rollout status deploy/greeter-api
curl.exe -s http://greeter.localhost:8080/version
#  {"commit":"local","service":"greeter-api","version":"1.0"}       ← expected
# readiness follows hello-py: take hello-py away and watch greeter-api go 0/1 without restarting
kubectl -n apps scale deploy/hello-py --replicas=0
kubectl -n apps get pods -l app=greeter-api -w        # READY 0/1, RESTARTS 0; Ctrl+C
kubectl -n apps scale deploy/hello-py --replicas=1
```

Add `.venv/` to the folder's `.gitignore` before you commit.

---

## Exercise 2: Three Gatus endpoints

> A health check, a version assertion, and a business check with a response-time condition; one via
> Service DNS, one via the Traefik `Host` header.

Add to **your copy** of the config (`heyjobs-labs\day21\gatus\config\config.yaml`, TUTORIAL Step 7)
under `endpoints:`:

```yaml
  # ---- Group "mine": greeter-api ----
  - name: greeter-api                          # health, through the Service DNS name
    group: mine
    url: "http://greeter-api.apps/healthz"
    interval: 30s
    conditions:
      - "[STATUS] == 200"
      - "[BODY].status == ok"
    alerts:
      - type: custom
  - name: greeter-api-version                  # version assertion
    group: mine
    url: "http://greeter-api.apps/version"
    interval: 1m
    conditions:
      - "[STATUS] == 200"
      - "[BODY].service == greeter-api"
      - "[BODY].version == 1.0"
  - name: greeter-api-greet                    # business check, through the FRONT DOOR (Traefik + Host header)
    group: mine
    url: "http://traefik.traefik/greet?name=gatus"
    headers:
      Host: "greeter.localhost"
    interval: 30s
    conditions:
      - "[STATUS] == 200"
      - "[BODY].message == Hello, gatus!"
      - "[RESPONSE_TIME] < 300"
    alerts:
      - type: custom
```

```powershell
kubectl apply -k heyjobs-labs\day21\gatus
kubectl -n gatus logs deploy/gatus -f          # the three new endpoints appear within ~1 min
```

Why these three: health says the process lives; the version check catches "the deploy didn't happen"
(or rolled back); the business check is what a **user** does, through the same path users take
(Traefik), with a latency budget. If only the business check fails, the problem is in the edge
(Ingress, Traefik) or in the logic, not in the pod's liveness.

---

## Exercise 3: Fail one on purpose

Two ways; do one of each kind if you can.

```powershell
# a) wrong version string: in your config change   "[BODY].version == 1.0"  →  "[BODY].version == 9.9"
kubectl apply -k heyjobs-labs\day21\gatus
# b) or take the app away
kubectl -n apps scale deploy/greeter-api --replicas=0
kubectl -n gatus logs deploy/gatus -f | Select-String 'greeter'       # Ctrl+C when you have both states
# recover
kubectl -n apps scale deploy/greeter-api --replicas=1                 # and/or put 1.0 back
```

What to capture (expected, not run): for (a), lines for `greeter-api-version` with `success=false`
and an error naming the failed condition (Gatus prints the condition with the actual value, e.g.
`[BODY].version (1.0) == 9.9`); for (b), `greeter-api` and `greeter-api-greet` with `success=false`
and a connection error, then `success=true` again after the scale-up. Save them to
`heyjobs-labs\day21\gatus-fail.txt`:

```powershell
kubectl -n gatus logs deploy/gatus --since=10m | Select-String 'greeter' | Out-File -Encoding utf8 heyjobs-labs\day21\gatus-fail.txt
```

---

## Exercise 4: Webhook to Keep

Use (b) from Exercise 3 (the endpoint has `alerts: - type: custom`) or TUTORIAL Step 8 (`hello-go`).

```powershell
kubectl -n apps scale deploy/greeter-api --replicas=0
# ~1.5 min (3 × 30 s): Keep → Alerts: "greeter-api failed an outside-in check", firing, source gatus
kubectl -n apps scale deploy/greeter-api --replicas=1
# ~1 min (2 × 30 s): resolved
```

Evidence: screenshots of the alert firing and resolved in Keep, the Mailpit emails (it's critical, so
Day 20's workflow 20 sends them), and the echo sink payloads
(`kubectl -n keep logs deploy/echo-sink --tail=80`). Expected timings: firing ≈ `30 s × 3` after the
first failed check; resolved ≈ `30 s × 2` after the first good one; plus up to one interval of luck.

---

## Exercise 5: Deduplicate with a ClickHouse alert

> Cause a failure both a ClickHouse alert and a Gatus alert detect, show them in one Keep incident
> through a correlation rule, then decide: notify per alert or per incident, and implement it.

### The failure

`INJECT_ERROR_RATE=0.6` on **shop-frontend** (not the backend): the Gatus `shop-frontend` check calls
`/checkout`, so with 60% failures it soon has 3 failures in a row; Day 20's error-rate alert sees > 5%.

```powershell
kubectl -n apps set env deploy/shop-frontend INJECT_ERROR_RATE=0.6
# 2–5 minutes later, two alerts with service = shop-frontend:
#   "High error rate on shop-frontend" (source clickhouse) and "shop-frontend failed an outside-in check" (source gatus)
kubectl -n apps set env deploy/shop-frontend INJECT_ERROR_RATE=0
```

### The correlation rule (Keep UI → Correlations → Create rule)

- Name: `same service within 10 minutes`
- Condition: `severity == "critical"` (or any alert), **group by** `service`
- Time window: 10 minutes
- Result (expected): one incident "shop-frontend ..." containing both alerts. Workflow 40 posts one
  `incident-created` message to the echo sink.

It works because the Gatus endpoint **name** is `shop-frontend` and the Gatus body sets
`"service": "[ENDPOINT_NAME]"`: the same value as the ClickHouse alerts' `service`.

### Decision: notify per incident

Per alert, one problem here sends **two** critical emails (and with resolve, four), and a bigger
outage sends dozens: that's how on-call people learn to ignore pages. So: **page once per incident**,
keep per-alert updates out of the pager. Implementation:

- Change the course's `20-notify-critical.yaml` (in your copy) so it doesn't page for alerts that
  are already part of an incident, or narrow its trigger to sources that are never correlated; and
- extend `40-incident-opened.yaml` to also **email the primary**:

```yaml
workflow:
  id: incident-opened
  name: "Announce new incidents (page once per incident)"
  consts:
    primary: "ana@heyjob.local"            # from my rotation (rotate.py)
  triggers:
    - type: incident
      events:
        - created
  actions:
    - name: announce
      provider:
        type: webhook
        config: "{{ providers.echo-sink }}"
        with:
          body:
            event: "incident-created"
            incident: "{{ incident.user_generated_name }}"
            severity: "{{ incident.severity }}"
    - name: page-primary
      provider:
        type: smtp
        config: "{{ providers.mailpit }}"
        with:
          from_email: "keep@heyjob.local"
          from_name: "Keep incidents"
          to_email:
            - "{{ consts.primary }}"
          subject: "[INCIDENT] {{ incident.user_generated_name }}"
          body: "A new incident was opened in Keep: http://keep.localhost:8080/incidents"
```

Trade-off to write down: an incident needs a correlation **window**, so the first page can come a
little later, and a single alert that matches no rule must still page (keep workflow 20 for alerts
**without** an incident). The exact CEL field for "is in an incident" depends on the Keep version:
check its docs, as the course's comments say.

---

## Exercise 6: Tune against flapping

### Make hello-java slow

Simplest: starve its CPU, so its JVM answers `/healthz` sometimes fast, sometimes slow:

```powershell
kubectl -n apps set resources deploy/hello-java --limits=cpu=50m --requests=cpu=20m
kubectl -n apps rollout status deploy/hello-java      # the start-up itself becomes slow: the startup probe (60 s) may need to be longer
1..10 | ForEach-Object { curl.exe -s -o NUL -w "%{time_total}`n" http://hello-java.localhost:8080/healthz }
```

Look at the times: you want them **around** the 500 ms condition, some above, some below. Adjust the
limit (30m–100m) until that's true.

### What flapping looks like

With the course's settings (`interval: 30s`, `failure-threshold: 3`, `success-threshold: 2`,
`[RESPONSE_TIME] < 500`), a check that's slow ~1 in 3 times can still produce 3 slow results in a
row now and then: **firing**, two fast ones: **resolved**, repeat. Each cycle = 2 emails.

### Tuning, and the reasoning

| Setting | Change | Effect |
|---|---|---|
| condition | `[RESPONSE_TIME] < 500` → `< 1500` for the **health** check | health = "alive", not "fast"; latency belongs to a business check and to Day 20's p95 alert (which uses a percentile over 5 minutes: much more stable than one sample) |
| `interval` | 30s → 15s | more samples, so a threshold of N failures covers the same time with better evidence |
| `failure-threshold` | 3 → 5 | must fail 5 × 15 s = **75 s in a row** to page: a blip of 1–2 slow answers doesn't |
| `success-threshold` | 2 → 4 | must succeed 4 × 15 s = 60 s before "resolved": no resolve/fire ping-pong |

Check both directions:

- **Doesn't page on a blip:** with the slow-but-alive hello-java, no alert for 15 minutes.
- **Doesn't miss a real outage:** `kubectl -n apps scale deploy/hello-java --replicas=0`: connection
  refused every time, so it fires after 5 × 15 s ≈ **75–90 s**. Decide whether that's fast enough
  for this service; for a checkout path you'd keep it tighter, for an internal tool looser.

Restore: `kubectl apply -f day-21-is-my-app-up-gatus\gatus\apps-v2.yaml` (puts the original resources
back) and scale to 1.

---

## Exercise 7: Break it

```powershell
kubectl -n gatus create secret generic gatus-keep --from-literal=KEEP_API_KEY=wrong `
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n gatus rollout restart deploy/gatus          # env vars are read at start
kubectl -n apps scale deploy/hello-go --replicas=0
# wait ~2 min; Keep shows NOTHING new
kubectl -n gatus logs deploy/gatus --tail=50 | Select-String -Pattern 'alert|custom|401|403'
```

Expected (not run): the checks fail as usual (`success=false`), and when the alert triggers, Gatus
logs an error from the **custom** alert provider saying the call to the provider returned a non-2xx
status (Keep answers **401** for an unknown API key; the exact wording is Gatus's). Keep's side:
`kubectl -n keep logs deploy/keep-backend --tail=100 | Select-String '401|api key|alerts/event'` may
show the rejected request.

Diagnosis: the outside-in check works, the **delivery** fails. The danger is that nothing looks wrong
in Keep: no alert is the same as "all good". Two lessons: alert on the alerter (Gatus's own `/metrics`
has delivery counters; a test alert per day that must arrive), and rotate keys in **one** step
(update Keep and Gatus together).

Restore:

```powershell
$k = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n keep get secret keep-auth -o jsonpath='{.data.KEEP_GATUS_API_KEY}')))
kubectl -n gatus create secret generic gatus-keep --from-literal=KEEP_API_KEY=$k --dry-run=client -o yaml | kubectl apply -f -
kubectl -n gatus rollout restart deploy/gatus
kubectl -n apps scale deploy/hello-go --replicas=1
Remove-Variable k
```

If hello-go was still down after the restore, Gatus sends the `firing` alert at its next 3 failures
in a row (memory storage: the restart reset its counters), and `resolved` after the scale-up.
