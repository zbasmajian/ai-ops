# LEARNING: Alerting and incident management with Keep (Day 20)

A reference for Day 20: **alerts as code** (Keep workflows that query ClickHouse every 60 s and
fire/resolve), **one notifier** (Mailpit + echo sink locally), **runbooks**, **severity**, **on-call
rotation and escalation**, and **incidents**. Companion to Days 17–19. Written for future me.

---

## 0. The pieces

| Piece | Version / where | Job |
|---|---|---|
| Keep | chart `keephq/keep` 0.1.97 → `keep-api`/`keep-ui` 0.54.3, MySQL 8.4, soketi | alert manager, ns `keep`, http://keep.localhost:8080 (API under `/v2`) |
| Secrets | `create-secrets.ps1` (course, PowerShell) | `keep-auth`, `keep-ui`, `keep-providers` (JSON with the ClickHouse password) |
| Workflows | ConfigMap `keep-workflow-files` → `/workflows`, read **at backend start** | 10–17 alerts, 20 notify, 30 escalate, 40 incident |
| Sinks | `mailpit` (mail.localhost:8080), `echo-sink` (logs every request) | stand-ins for PagerDuty/Slack/email |
| On call | `oncall/schedule.json` + `rotate.py` | who is primary/secondary on a date |

---

## 1. Mental model

```
 sources ──INTO──▶ Keep (dedupe by fingerprint, correlate into incidents) ──OUT (only 20/30/40)──▶ people
 (ClickHouse workflows, Gatus, Grafana)
```

- Each alert workflow: interval 60 → query (one row, always) → `fire` if condition, `resolve` if not,
  same fingerprint (`name` + `service`) → one alert whose status flips.
- Notify on **status change** only (`only_on_change: [status]`), only critical/high.
- Alert on **symptoms** (users feel it), with a window and a minimum volume; every alert has a runbook.
- Severity: critical = page now; high = page soon; warning = today; info = context.

---

## 2. Key commands (PowerShell)

```powershell
.\day-20-alerting-with-keep\alerting\keep\create-secrets.ps1          # once!
kubectl apply -k day-20-alerting-with-keep\alerting\keep; kubectl -n keep rollout restart deploy/keep-backend
foreach ($f in '01','02','03') { "== $f"; Get-Content (Get-ChildItem "day-20-alerting-with-keep\alerting\queries\$f-*.sql").FullName | ch }
kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0.3     # fire (0 = resolve)
kubectl -n keep logs deploy/echo-sink --tail=40                       # what the webhook received
kubectl -n keep logs deploy/keep-backend --tail=100                   # workflow errors
python day-20-alerting-with-keep\alerting\oncall\rotate.py --date 2026-11-17
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n keep get secret keep-auth -o jsonpath='{.data.KEEP_DEFAULT_PASSWORD}')))
```

The same in cmd.exe (what TUTORIAL.md uses), with the fixed files from this folder:

```bat
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day17\cmd;C:\Workspace\aiops-training\heyjobs-labs\day20\cmd
new-keep-secrets                                                       & rem once!
kubectl apply -k heyjobs-labs\day20\keep-fixed & kubectl -n keep rollout restart deploy/keep-backend
helm upgrade --install keep keephq/keep --version 0.1.97 -n keep -f heyjobs-labs\day20\values-keep.yaml
ch < day-20-alerting-with-keep\alerting\queries\01-error-rate-5m.sql
keep-api "/alerts?limit=50" | jq -r ".[] | [.status, .severity, .name] | @tsv"
curl.exe -s http://mail.localhost:8080/api/v1/messages | jq -r ".messages[] | [.Created, .To[0].Address, .Subject] | @tsv"
kubectl -n keep get secret keep-auth -o go-template="{{.data.KEEP_DEFAULT_PASSWORD | base64decode}}"
```

---

## 3. Gotchas

- JSON inside a Secret: never `--from-literal='{"..."}'` in PS 5.1. Build the object, `ConvertTo-Json`,
  pipe to `kubectl apply -f -` (that's what `create-secrets.ps1` does).
- Re-running `create-secrets.ps1` makes **new** keys: Gatus (Day 21) then holds a stale one.
- Workflows load at **start**: apply the ConfigMap **and** restart `keep-backend`.
- `NEXTAUTH_URL` / `KEEP_API_URL` must include `:8080` (kind's Traefik port).
- The chart's PV `keep-pv` is hostPath `/var/lib/mysql`, **Retain**: survives `delete ns keep`.
- `helm uninstall keep` runs a pre-delete hook (`bitnami/kubectl:latest`) that deletes all
  `keep-*` Secrets; it can hang if the image doesn't pull → `--no-hooks`.
- The course's example override in `schedule.json` changes nothing (that week is already Chen/Alice)
  and leaves the person on holiday as secondary.
- `rotate.py --apply` writes into the folder next to it (use a copy); on Windows it writes CRLF.
- The k6 synthetic-traffic alert depends on the user-agent attribute name (`http.user_agent` vs
  `user_agent.original`).

---

## 4. Results (run in cmd.exe, 2026-12-18)

| Thing | Mine |
|---|---|
| Workflows loaded | 11 (`keep-api /workflows \| jq length`) |
| Error-rate alert: fault on → firing after | 26 s after the rollout finished (error_pct 20.28%) |
| fault off → resolved after | ~7.5 min (rollout, then the 5-minute window drains) |
| Email subject seen in Mailpit | `[firing] critical: High error rate on shop-frontend`, then `[resolved] ...` |
| Escalation | `[ESCALATED] not acknowledged in 5 minutes: ...` to the secondary 5 min 25 s after firing, once (with my fixed workflow 30) |
| Echo sink payload saved as | `echo-payload.json` ... |
| My rotation (4 dates) | see HOMEWORK-ANSWERS Exercise 5 |
| Keep first start / normal restart | 38 min (93 migrations) / 6 min alone, 19 min during a rolling restart |

## 5. What broke, and how I found it

- **Keep never became Ready** with the course's values: `kubectl describe pod` → `Last State:
  Terminated, Exit Code 137` + event `failed liveness probe`. The first start's 93 migrations
  outlast the 110 s liveness budget on a slow disk (`dd ... oflag=dsync`: 0.5 s per synced write).
  Fix: longer liveness budget (`backend.healthCheck`).
- **Then every start failed** with `Table 'alertaudit' already exists`: read with `kubectl logs
  --previous`. Killed mid-migration; MySQL can't roll back DDL, and the data lives on a hostPath PV
  so it survives. Fix: `DROP DATABASE keep; CREATE DATABASE keep;` once, plus MySQL settings that
  sync less (`database.config`).
- **Then OOMKilled** at 768 Mi: `lastState.terminated.reason`. 4 gunicorn workers. Fix: `backend.args`
  with `--workers 2`. First try failed with exit 127 (`exec: keep.api.api:get_app: not found`): args
  replace the image's whole command, so `gunicorn` must be the first item.
- **The cluster itself fell over** under that load: controller-manager and scheduler in
  CrashLoopBackOff, `kubectl` TLS timeouts, a new pod `1/1` but `ready=false` in its EndpointSlice.
  Lesson: on a 3-CPU laptop, stop everything else before installing something heavy.
- **Alert 17 always fired**: query 08 counted 0. `GROUP BY` the user agent showed `Grafana
  k6/2.4.0`, so `LIKE 'k6%'` never matched → `LIKE '%k6/%'`.
- **Escalation never happened**: workflow 30 compares `lastReceived`, which workflow 10 refreshes
  every minute. The alert's JSON has `firingStartTimeSinceLastResolved` → use that.
- `rollout status --timeout=900s` still stopped at 600 s: `progressDeadlineSeconds` wins.
- cmd: `\"text\"` with a `|` inside a jq filter breaks the pipe; `""text""` works for jq, not for
  kubectl (Go splits the command line differently).
