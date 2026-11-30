# Day 6 · Exercise 4 — Names and endpoints

Two parts: (1) the three DNS name forms for the `java-api` Service and where each resolves;
(2) scale `java-api` to 3 replicas and show the Service load-balances across them.

A `netshoot` toolbox pod was deployed into `backend`, `frontend`, and `intruder` so DNS can be
tested from each namespace.

---

## Part 1 — the three DNS name forms

Every Service gets a cluster-DNS name `<service>.<namespace>.svc.cluster.local`. A pod's
`/etc/resolv.conf` search path lets shorter forms work **from the right namespace**:

| Form | Example | Resolves from |
|---|---|---|
| short (service only) | `java-api` | **only the same namespace** (`backend`) |
| service.namespace | `java-api.backend` | **any** namespace |
| FQDN | `java-api.backend.svc.cluster.local` | **any** namespace |

```bash
for ns in backend frontend intruder; do
  for name in java-api java-api.backend java-api.backend.svc.cluster.local; do
    kubectl -n $ns exec netshoot -- nslookup $name
  done
done
```

Result (Service ClusterIP = `10.96.35.190`):

```
===== from backend =====
  java-api                             -> 10.96.35.190 (resolves)   # short form works in-namespace
  java-api.backend                     -> 10.96.35.190 (resolves)
  java-api.backend.svc.cluster.local   -> 10.96.35.190 (resolves)
===== from frontend =====
  java-api                             -> NXDOMAIN (fails)          # short form fails cross-namespace
  java-api.backend                     -> 10.96.35.190 (resolves)
  java-api.backend.svc.cluster.local   -> 10.96.35.190 (resolves)
===== from intruder =====
  java-api                             -> NXDOMAIN (fails)
  java-api.backend                     -> 10.96.35.190 (resolves)
  java-api.backend.svc.cluster.local   -> 10.96.35.190 (resolves)
```

**Why `java-api` alone fails from frontend/intruder:** the search path appends the pod's *own*
namespace first, so `java-api` is tried as `java-api.frontend.svc.cluster.local` — which doesn't
exist. From `backend`, the same trick expands to `java-api.backend...` and succeeds. That's why
app config uses the explicit `java-api.backend` form (see `python-api.yaml`'s `JAVA_API_URL`).

### Resolution ≠ reachability

DNS is independent of NetworkPolicy. From `intruder`, `java-api.backend` **resolves** fine
(`10.96.35.190`) but the connection is still **blocked** by the backend's policy:

```
intruder: nslookup java-api.backend -> 10.96.35.190   (name resolves)
intruder: curl    java-api.backend  -> 000            (connection denied)
```

Finding the address and being allowed to connect are two separate things.

---

## Part 2 — scale to 3 replicas and watch load-balancing

```bash
kubectl scale deploy/java-api -n backend --replicas=3
kubectl -n backend rollout status deploy/java-api
kubectl get endpoints java-api -n backend
```

The Service now has **three** endpoints (one per Ready pod), all on port 8080:

```
NAME       ENDPOINTS
java-api   192.168.62.133:8080,192.168.62.138:8080,192.168.62.139:8080

  pod java-api-748cf8f849-dxhlg   192.168.62.133
  pod java-api-748cf8f849-rw59t   192.168.62.138
  pod java-api-748cf8f849-v5tlz   192.168.62.139
```

`/relay` returns the Java pod that answered, so repeated calls reveal the Service spreading
traffic across all three pods:

```bash
for i in $(seq 1 8); do
  curl -s localhost:30090/relay | sed -E 's/.*"pod":"(java-api-[^"]+)".*/\1/'
done | sort | uniq -c
```
```
   2 java-api-748cf8f849-dxhlg
   2 java-api-748cf8f849-rw59t
   4 java-api-748cf8f849-v5tlz
```

All three replicas served requests — proof the Service (ClusterIP + kube-proxy) is
round-robining across the Endpoints list, and the `allow-python-api-to-java-api` policy permits
all three (they all carry `app=java-api`).

## Takeaways

- A **Service** is a stable name + ClusterIP; its **Endpoints** are the live pod IPs behind it,
  updated automatically as replicas come and go.
- Use `<service>.<namespace>` from other namespaces; the bare service name only works in-namespace.
- DNS resolution and NetworkPolicy reachability are **independent** — a name can resolve while
  the connection is denied.
- Scaling a Deployment adds Endpoints; the Service load-balances across them with no client change.
