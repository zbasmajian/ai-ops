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

## 4. Results (fill in)

| Thing | Mine |
|---|---|
| Workflows listed in the UI | ... |
| Error-rate alert: fault on → firing after | ... min |
| fault off → resolved after | ... min |
| Email subject seen in Mailpit | ... |
| Echo sink payload saved as | `echo-payload.json` ... |
| My rotation (4 dates) | see HOMEWORK-ANSWERS Exercise 5 |

## 5. What broke, and how I found it

- ...
