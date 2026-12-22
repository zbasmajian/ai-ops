# Runbook: <endpoint> failed an outside-in check

**Owner:** shop   **Severity:** critical   **Last reviewed:** 2026-12-21

## What this alert means
Gatus called the endpoint like a user would (from inside the cluster, through its Service or
through Traefik) and the answer was wrong **3 times in a row** (≈ 1.5 minutes at a 30 s interval):
no connection, a wrong status code, a wrong body, or too slow. Users of that service are probably
seeing errors right now. The alert's `service` label is the Gatus endpoint name; its description
names the group and the URL that failed.

## Symptoms and first look (5 minutes)
- Status page: <http://status.localhost:8080>, open the endpoint: which condition failed, since when.
- From cmd, the last result and its error:
  `curl.exe -s http://status.localhost:8080/api/v1/endpoints/statuses | jq -r ".[] | select(.name==""<endpoint>"") | .results[-1] | [.success, .status, (.errors // [] | join(""; ""))] | @tsv"`
- Is it one endpoint, one group, or everything? Everything red at once = Gatus itself, DNS, or the node.

## Likely causes, most common first
1. **No pods ready**: `kubectl -n apps get deploy,pods -l app=<name>`. Scaled to 0, crash-looping,
   or every pod failing its readiness probe (`kubectl -n apps get events --field-selector reason=Unhealthy`).
2. **A recent deploy**: `kubectl -n apps rollout history deploy/<name>`.
3. **Slow, not down** (`[RESPONSE_TIME]` failed): node under load (`docker stats --no-stream`),
   CPU limit hit, a slow dependency.
4. **The path to it**: Traefik (for the `edge` group), the Service, cluster DNS (look at `cluster-dns`).

## Mitigation (stop the bleeding)
- Roll back: `kubectl -n apps rollout undo deploy/<name>`
- Scaled to 0 by mistake: `kubectl -n apps scale deploy/<name> --replicas=1`
- Flapping on response time only: Exercise 6 (raise the threshold or `failure-threshold`), then fix the cause.

## Verify recovery
- Gatus shows 2 good checks in a row (`success-threshold: 2`, ≈ 1 minute), sends `resolved`,
  and the alert resolves in Keep; workflow 20 sends a `[resolved]` email.

## Who to call
- Primary on-call: see `heyjobs-labs/day20/oncall/schedule.json`
- Escalation after 5 minutes without acknowledgement: secondary on-call (Day 20 workflow 30)

## After the incident
Write the blameless review (template in the Day 20 page). Update this runbook with what you learned.
