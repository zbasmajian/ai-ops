# Runbook: Error logs from shop-backend

**Owner:** shop team   **Severity:** warning   **Last reviewed:** ...   **Alert:** `alert-backend-error-logs` (query `heyjobs-labs/day20/queries/09-error-logs-5m.sql`)

## What this alert means
`shop-backend` wrote more than 10 ERROR log lines in 5 minutes. Users may not notice yet (the frontend
can retry or the errors may be on a rarely used path), but something in the backend is failing repeatedly.

## Symptoms and first look (5 minutes)
- Dashboard: Grafana **Application Logs & Traces**, service = shop-backend, panel "Top error messages".
- Query: `Get-Content day-19-observability-dashboards\dashboards\queries\02-top-error-messages.sql | ch`
- Is the **error rate** alert (`alert-error-rate`) also firing? If yes, users are affected: follow that runbook first.
- One message or many different ones? One pod or all (`kubectl -n apps get pods -l app=shop-backend`)?

## Likely causes, most common first
1. Fault injection left on: `kubectl -n apps get deploy shop-backend -o jsonpath='{.spec.template.spec.containers[0].env}'`
2. A recent deploy: `kubectl -n apps rollout history deploy/shop-backend`
3. A dependency or resource problem: restarts, memory near limit (pod-restarts, oomkilled runbooks)

## Mitigation (stop the bleeding)
- Faults off: `kubectl -n apps set env deploy/shop-backend INJECT_ERROR_RATE=0`
- Roll back: `kubectl -n apps rollout undo deploy/shop-backend`

## Verify recovery
- The alert resolves within ~6 minutes (5-minute window + 60 s interval).
- "Top error messages" stops growing.

## Who to call
- Primary on-call (`oncall/schedule.json`); secondary after 5 minutes unacknowledged.

## After the incident
Blameless review; tune the threshold if this fired without user impact more than twice a week.
