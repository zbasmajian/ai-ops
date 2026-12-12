# Runbook: Node not Ready (or not reporting)

**Owner:** platform team   **Severity:** critical   **Last reviewed:** ...   **Alert:** `alert-node-not-ready` (query `heyjobs-labs/day20/queries/10-node-not-ready.sql`)

## What this alert means
A node's `Ready` condition was not true for 3+ minutes, or the cluster collector stopped sending its
condition. Pods on it can't start or be reached; on this one-node kind cluster that means **everything**.

## Symptoms and first look (5 minutes)
- `kubectl get nodes` (STATUS) and `kubectl describe node <node>` (Conditions, Events: kubelet stopped posting status? Memory/Disk/PID pressure?).
- Grafana **Kubernetes / Infra**: node pressure panel, node memory.
- "Silent" vs "NotReady": if `kubectl get nodes` says Ready, the alert came from the **telemetry**
  (cluster collector or gateway down): `kubectl -n observability get pods`.

## Likely causes, most common first
1. Resource exhaustion on the node (memory/disk pressure): `docker stats --no-stream` for the kind node container.
2. kubelet / container runtime problem: `docker exec ai-ops-training-control-plane systemctl status kubelet`.
3. The telemetry path: `otel-cluster` or `otel-gateway` down (then it's the pipeline, not the node).

## Mitigation (stop the bleeding)
- Free resources: scale down non-essential workloads (`kubectl -n platform scale deploy/forgejo-runner --replicas=0`).
- Restart the node container (kind): `docker restart ai-ops-training-control-plane` (everything restarts).
- In a real cluster: cordon and drain the node, let the autoscaler replace it.

## Verify recovery
- `kubectl get nodes` Ready; the alert resolves at the next run (60 s).

## Who to call
- Platform on-call first; tell the app teams (all services on that node are affected).

## After the incident
Blameless review: why did the node fill up, and why didn't a lower-severity alert (memory pressure) warn earlier?
