# Day 20 homework: answers, in detail

Assignments: `day-20-alerting-with-keep/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). Files I wrote for these answers are in this folder:

| File | For |
|---|---|
| `queries/09-error-logs-5m.sql`, `workflows/18-error-logs.yaml`, `runbooks/backend-error-logs.md` | Ex 2–3: error-log alert |
| `queries/10-node-not-ready.sql`, `workflows/19-node-not-ready.yaml`, `runbooks/node-not-ready.md` | Ex 2–3: node-not-ready alert |
| `oncall/schedule.json` | Ex 5 |

**Status (2026-12-11):** Keep was not installed (shared cluster), so firing/resolved states, payloads
and logs are **not captured**; the answers give the method and the expected result. **Real:**
`rotate.py` was run (on a copy) with my `schedule.json` for four dates (Exercise 5). The two new
queries and workflows follow the course's pattern exactly but were **not run** against ClickHouse:
run them by hand first (`Get-Content heyjobs-labs\day20\queries\09-error-logs-5m.sql | ch`).

---

## Exercise 1: Interview, then catalog

> Interview questions for a developer and an infrastructure engineer (≥ 5 each), "interview" two
> people (or role-play with an AI and challenge it), and an alert catalog with ≥ 10 rows, including
> two security alerts and one platform alert (node not ready) you will implement.

### Questions for a developer

1. Which user journeys must never break (checkout, login, search), and how would a user notice?
2. What does "slow" mean for each of them, in milliseconds, and for which percentile?
3. Which errors are normal (validation, 404) and which mean something is broken?
4. Which dependencies does your service call, and what happens to users when each one fails?
5. When you were last woken up (or should have been), what did you look at first?
6. Which log fields would you need to debug a failed request (ids, customer, version)?
7. How do you roll back, and how long does it take?

### Questions for an infrastructure engineer

1. Which platform failures take down every app at once (node, DNS, ingress, storage)?
2. How much headroom do nodes have, and how fast can capacity be added?
3. What should never be silent: which "no data" is itself an incident (dead man's switch)?
4. Which security events must reach a human (failed logins, privilege changes, secrets access)?
5. What are the maintenance windows, and which alerts should be muted then?
6. Who owns what when an alert fires at 3 a.m. (app team vs platform team)?

**Challenging the answers** (if you role-play with an AI): ask "how would a user notice?" for every
proposed alert, and drop the ones with no answer; ask for a number and a window for every threshold.

### Alert catalog (template: name, signal/query, condition, severity, owner, runbook, action)

| # | Alert | Signal / source | Condition | Severity | Owner | Runbook | Status |
|---|---|---|---|---|---|---|---|
| 1 | High error rate, shop-frontend | traces (`01`) | > 5% of ≥ 20 requests, 5 min | critical | shop | high-error-rate.md | course (10) |
| 2 | Slow checkout | traces (`02`) | p95 `/checkout` > 300 ms, 5 min | warning | shop | slow-requests.md | course (11) |
| 3 | No telemetry from shop-frontend | traces + logs (`03`) | 0 spans and 0 logs, 5 min | critical | shop + platform | no-traffic.md | course (12) |
| 4 | Containers restarting | metrics (`04`) | any restart in `apps`, 15 min | warning | shop | pod-restarts.md | course (13) |
| 5 | Probable OOMKill | metrics (`05`) | restart + memory > 85% limit | high | shop | oomkilled.md | course (14) |
| 6 | Replicas unavailable | metrics (`06`) | available < desired, 3 min | high | shop | replicas-unavailable.md | course (15) |
| 7 | Synthetic traffic missing | traces (`08`) | < 50 k6 requests, 5 min | info | shop | synthetic-traffic.md | course (17) |
| 8 | **Error logs from shop-backend** | logs (`09`) | > 10 ERROR lines, 5 min | warning | shop | backend-error-logs.md | **mine (18)** |
| 9 | **Node not Ready** (platform) | metrics (`10`) | `k8s.node.condition_ready` ≠ 1 or silent, 3 min | critical | platform | node-not-ready.md | **mine (19)** |
| 10 | Outside-in check failed | Gatus (Day 21) | 3 failed probes in a row | critical | shop | Day 21 | Day 21 |
| 11 | **Security:** brute force on Keep/Grafana login | logs of the auth service | > 20 failed logins from one IP, 5 min | high | security | (to write) | design |
| 12 | **Security:** secret read by an unexpected identity | Kubernetes audit log | `get secret` in `observability`/`keep` by a user/SA not on the allow-list | high | security + platform | (to write) | design |
| 13 | Disk filling (ClickHouse PVC) | metrics (`k8s.volume.*` from kubeletstats) | > 85% used | warning | platform | (to write) | design |

The two security alerts are designs: this lab has no audit log or login-log pipeline yet (kind's API
server audit log must be enabled in the kind config, and its log shipped to ClickHouse).

---

## Exercise 2: Two new alerts that fire and resolve

> Two new alerts as ClickHouse queries and Keep workflows, `fire`/`resolve` pattern; trigger both;
> capture firing and resolved.

### The two alerts

- **Error logs from shop-backend** ([`queries/09-error-logs-5m.sql`](queries/09-error-logs-5m.sql),
  [`workflows/18-error-logs.yaml`](workflows/18-error-logs.yaml)): count of ERROR/FATAL log lines from
  `shop-backend` in 5 minutes, fire above 10, plus one example message in the description.
- **Node not Ready** ([`queries/10-node-not-ready.sql`](queries/10-node-not-ready.sql),
  [`workflows/19-node-not-ready.yaml`](workflows/19-node-not-ready.yaml)): per node, the latest
  `k8s.node.condition_ready` and its last timestamp; fire if any node isn't 1 **or** hasn't reported
  for 3 minutes (a silent node is as bad as a NotReady one).

Both always return **one row** (aggregate without `GROUP BY` at the top), so one of `fire`/`resolve`
always runs.

### Load them

The course's `kustomization.yaml` lists files explicitly, so work on a copy:

```powershell
Copy-Item -Recurse day-20-alerting-with-keep\alerting\keep heyjobs-labs\day20\keep
Copy-Item heyjobs-labs\day20\workflows\*.yaml heyjobs-labs\day20\keep\workflows\
notepad heyjobs-labs\day20\keep\kustomization.yaml
#   add under files:   - workflows/18-error-logs.yaml
#                      - workflows/19-node-not-ready.yaml
Get-Content heyjobs-labs\day20\queries\09-error-logs-5m.sql | ch           # check the SQL by hand first
Get-Content heyjobs-labs\day20\queries\10-node-not-ready.sql | ch          # nodes_known should be 1
kubectl apply -k heyjobs-labs\day20\keep
kubectl -n keep rollout restart deploy/keep-backend
```

From now on apply **your** copy (`heyjobs-labs\day20\keep`), not the course folder, or the next
`kubectl apply -k` from the course folder drops your two workflows again.

### Trigger them

```powershell
# alert 18: backend errors (each failed /price writes 2 ERROR lines; at 3.5 req/s × 30% that's > 10 per 5 min fast)
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3
# ... wait ~2 min, UI: "Error logs from shop-backend" firing; then
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0
# ... ~6 min later: resolved

# alert 19: make the node look silent by stopping its metrics (the node itself stays fine)
kubectl -n observability scale deploy/otel-cluster --replicas=0
# ... ~4 min: "Node not Ready in ai-ops-training" firing (detail shows last_seen 3+ minutes ago); then
kubectl -n observability scale deploy/otel-cluster --replicas=1
# ... next run: resolved
```

Making the only node of a kind cluster really NotReady (e.g. `docker exec ai-ops-training-control-plane systemctl stop kubelet`)
breaks everything else too, including the collector that would report it: on one node, "silent" is
the realistic test. Record the evidence: a screenshot of the alert in **firing** and in **resolved**,
plus the two emails in Mailpit for 19 (critical → workflow 20 emails it; 18 is a warning, no email).

### Expected (not run)

| | Firing | Resolved |
|---|---|---|
| 18 | ~2 min after the fault (first run where > 10 lines are inside the window) | ~5–6 min after the fault is off (the window must empty) |
| 19 | ~4 min after stopping `otel-cluster` (3 min silence + ≤ 60 s interval) | ≤ 60 s after the first new point |

---

## Exercise 3: Runbook and severity

Runbooks: [`runbooks/backend-error-logs.md`](runbooks/backend-error-logs.md) and
[`runbooks/node-not-ready.md`](runbooks/node-not-ready.md), from `_template.md`. The workflows'
`labels.runbook` point to them (change the URL to wherever your notes repo is hosted; a runbook link
must open from a phone at 3 a.m.).

| Alert | Severity | One-sentence justification |
|---|---|---|
| Error logs from shop-backend | **warning** | It's a cause-side signal that often precedes user impact but isn't user impact itself; the user-facing error-rate alert (critical) covers the urgent case. |
| Node not Ready | **critical** | On this cluster one node is all capacity, so a NotReady (or silent) node means every service is down or blind right now. |

---

## Exercise 4: A notification sink and a captured payload

Point one alert at the echo sink: workflow 20 already sends every critical/high status change there,
so trigger the error-rate alert (TUTORIAL Step 7) and save what the sink received:

```powershell
kubectl -n keep logs deploy/echo-sink --tail=200 | Out-File -Encoding utf8 heyjobs-labs\day20\echo-raw.txt
notepad heyjobs-labs\day20\echo-raw.txt         # copy the one JSON document of the firing call into echo-payload.json
```

(`Out-File -Encoding utf8` instead of `>`, which writes UTF-16 in Windows PowerShell 5.1.) The echo
image logs one JSON document per request with `path`, `method`, `headers` and the parsed body under
`json`. The body Keep sends is the `with.body` of workflow 20 after templating; expected (not run):

```json
{"name": "High error rate on shop-frontend", "status": "firing", "severity": "critical",
 "service": "shop-frontend", "runbook": "https://github.com/railflow/aiops-training/blob/main/day-20-alerting-with-keep/alerting/runbooks/high-error-rate.md"}
```

Mapping it, five lines:

1. **PagerDuty** Events API v2: `routing_key` = the service's integration key (from a Secret), `event_action` = `trigger` if `status == firing`, `resolve` if `resolved`.
2. `dedup_key` = the Keep fingerprint (`name` + `service`), so trigger and resolve hit the **same** PagerDuty incident.
3. `payload.summary` = `name`, `payload.severity` = `severity` (critical/error/warning/info: map `high` → `error`), `payload.source` = `service`.
4. `links: [{href: runbook, text: "Runbook"}]` so the runbook is one tap away on the phone.
5. **Slack** instead: one message `[status] severity: name` + runbook link to the team channel (Keep's slack provider, `optional-notify-slack.yaml`), and update/thread the resolve instead of posting a new message.

---

## Exercise 5: Escalation policy and rotation file

### My `schedule.json` ([`oncall/schedule.json`](oncall/schedule.json))

Three people (Ana, Ben, Cleo), weekly from Monday 2026-12-07, one holiday override: **Cleo is on
holiday 21–27 December** (her normal primary week), so Ben covers primary and Ana is secondary:
Cleo is in **neither** role (the course's example override left the person on holiday as secondary).

### Run for four dates

`rotate.py` reads `schedule.json` from its own folder, so put a copy of the script next to mine:

```powershell
Copy-Item day-20-alerting-with-keep\alerting\oncall\rotate.py heyjobs-labs\day20\oncall\
foreach ($d in '2026-12-08', '2026-12-16', '2026-12-23', '2026-12-30') { python heyjobs-labs\day20\oncall\rotate.py --date $d }
```

Real output (run on 2026-12-11):

```
2026-12-08: primary=ana@heyjob.local secondary=ben@heyjob.local (rotation)
2026-12-16: primary=ben@heyjob.local secondary=cleo@heyjob.local (rotation)
2026-12-23: primary=ben@heyjob.local secondary=ana@heyjob.local (Cleo on holiday (Christmas week): Ben covers primary)
2026-12-30: primary=ana@heyjob.local secondary=ben@heyjob.local (rotation)
```

Something to notice: **Ben is primary two weeks in a row** (14–20 and 21–27 December). The override
is correct but unfair; a real schedule would trade a later week back (an override for Cleo in January)
and the tool should warn when someone is primary twice in a row.

### Escalation policy, in plain words

- A **critical** alert pages the **primary** on-call immediately (email here; phone/push in a real tool).
- **Acknowledged** means a human pressed "acknowledge" in Keep (or the paging tool) to say "I own this
  and I'm working on it". It stops escalation; it does **not** resolve the alert. Only the condition
  clearing (or a human resolving it) does that.
- Not acknowledged within **5 minutes** → page the **secondary** (workflow 30 does this, once, and
  marks the alert `escalated`).
- Not acknowledged within **15 minutes** → the **team lead** (`team-lead@heyjob.local`).
- **High**: same path but during working hours, or with 15/30 minutes. **Warning/info**: no paging;
  they go to the team channel and are reviewed the next working day.
- After any page: a blameless review if users were affected or if it was noise (Exercise 6).

---

## Exercise 6: Game day and blameless review

> "Step 27" is in the lesson text on the course site, not in this repository. A game day that fits
> the files: one person (the facilitator) secretly injects a fault, the other (on call) only has
> Keep, Grafana, the runbooks and `kubectl`.

Suggested script for the facilitator (pick one, don't tell): `INJECT_ERROR_RATE=0.3` on
`shop-backend`; `INJECT_LATENCY_MS=500`; scale `shop-frontend` to 0; apply the OOM demo and allocate;
stop the k6 loop. Note the times: fault on, alert fired, acknowledged, cause found, mitigated, resolved.

### Review template (blameless: describe systems and decisions, not people)

```markdown
# Game day review: <date>, <scenario name>
## Summary            (two sentences: what happened, impact, duration)
## Timeline (UTC)     fault injected HH:MM · alert fired · acknowledged · cause identified · mitigated · resolved
## Detection          which alert fired first? was it the right one? anything that should have fired and didn't?
## Response           which runbook was used? what in it was wrong, missing or slow?
## What went well     ...
## What was hard      ...
## Action items       owner · due date · e.g. "add Grafana link to the runbook", "lower threshold", "new alert X"
```

The questions that make it blameless: "What made this the reasonable thing to do at the time?" and
"What would make the right action the easy action next time?", never "who did it?".

---

## Exercise 7: Break it

> Recreate `keep-providers` with a wrong ClickHouse password, restart keep-backend, diagnose from
> Keep's and ClickHouse's logs, then restore.

`KEEP_PROVIDERS` is JSON, so don't use `kubectl create secret --from-literal` (quotes get stripped in
PowerShell 5.1). Keep the good value in a variable, swap the password with a regex, apply as JSON on
stdin (the same technique as `create-secrets.ps1`):

```powershell
$GOOD = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n keep get secret keep-providers -o jsonpath='{.data.KEEP_PROVIDERS}')))
$BAD  = $GOOD -replace '"password":"[^"]*"', '"password":"wrong"'
function Set-KeepProviders($json) {
  @{ apiVersion = 'v1'; kind = 'Secret'; metadata = @{ name = 'keep-providers'; namespace = 'keep' }; stringData = @{ KEEP_PROVIDERS = $json } } |
    ConvertTo-Json -Depth 5 | kubectl apply -f -
}
Set-KeepProviders $BAD
kubectl -n keep rollout restart deploy/keep-backend
kubectl -n keep rollout status deploy/keep-backend --timeout=300s
```

| Piece | Meaning |
|---|---|
| `-replace '"password":"[^"]*"', ...` | regex on the JSON text: the password value, whatever it is (`create-secrets.ps1` wrote compact JSON, `"key":"value"` with no spaces) |
| `ConvertTo-Json ... \| kubectl apply -f -` | the Secret as JSON on stdin: the inner quotes of `$json` are escaped by `ConvertTo-Json`, nothing is stripped |

(Checked locally on 2026-12-11 without a cluster: the providers JSON that `create-secrets.ps1` builds
is compact, the regex swaps only the password, and the wrapped Secret JSON escapes the inner quotes.)

Diagnose (expected, not run):

```powershell
kubectl -n keep logs deploy/keep-backend --tail=300 | Select-String -Pattern 'clickhouse|516|Authentication'
#  each interval workflow's "query" step fails with ClickHouse error 516:
#  ... otel: Authentication failed: password is incorrect, or there is no user with such name ...
kubectl -n observability logs clickhouse-0 --tail=200 | Select-String 'Authentication failed'
#  (or the file: kubectl -n observability exec clickhouse-0 -- tail -n 50 /var/log/clickhouse-server/clickhouse-server.err.log)
#  ClickHouse's side: failed login for user otel, from the keep-backend pod's IP
```

In the UI, **Workflows** shows the runs as failed with the same error; no alert changes state.
**The dangerous part:** every alert stays in its **last** state, so a real outage now would go
unnoticed while the dashboard of alerts looks calm. That's why Day 21 adds an outside-in check (Gatus)
and why "workflow failing" deserves its own alert.

Restore:

```powershell
Set-KeepProviders $GOOD
kubectl -n keep rollout restart deploy/keep-backend
Remove-Variable GOOD, BAD
```
