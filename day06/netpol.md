# Day 6 · Exercise 1 — A call that works, is blocked, and is re-allowed

Three states of ingress to the `java-api` pod in namespace `backend`, each with the exact
commands and output. The cluster runs **Calico** (kindnet does *not* enforce NetworkPolicy).

**Testers** (toolbox pods created from [`net/netshoot.yaml`](net/netshoot.yaml)):

| Vantage point | Pod | Pod IP |
|---|---|---|
| trusted neighbour of the app | `netshoot` in `frontend` | 192.168.62.135 |
| attacker | `netshoot` in `intruder` | 192.168.62.136 |
| the real app path | `python-api` → `/relay` → `java-api` | 192.168.62.134 → 192.168.62.133 |

The reachability probe (re-run unchanged after every state):
```bash
kubectl -n frontend exec netshoot -- curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://java-api.backend/hello
kubectl -n intruder exec netshoot -- curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://java-api.backend/hello
curl -s -m 8 localhost:30090/relay          # the python-api pod calling java-api
```

`%{http_code}` prints **200** when the call reaches Java, **000** when the connection is
dropped (NetworkPolicy drops packets silently — the client just times out, curl exit 28 —
so there is no HTTP status at all).

---

## State 1 — baseline: everything works (the insecure default)

No NetworkPolicies exist yet. Kubernetes' default is **allow-all**, so *every* pod can reach
`java-api`, including the attacker.

```
$ kubectl get networkpolicy -n backend
No resources found in backend namespace.

frontend -> 200
intruder -> 200     # <-- the problem: the attacker namespace can reach backend too
/relay   -> {"java":{"message":"Hello, from-python!","pod":"java-api-...","served_by":"java"},"python":"python-api-..."}
```

---

## State 2 — default-deny: everything is blocked

Apply [`net/netpol-default-deny-backend.yaml`](net/netpol-default-deny-backend.yaml):
`podSelector: {}` selects **every** pod in `backend`, `policyTypes: [Ingress]` with **no**
`ingress:` block = allow nothing inbound.

```bash
kubectl apply -f net/netpol-default-deny-backend.yaml
```
```
$ kubectl get networkpolicy -n backend
NAME                   POD-SELECTOR   AGE
default-deny-ingress   <none>         6s

frontend -> 000
intruder -> 000
/relay   -> {"error":"HTTPConnectionPool(host='java-api.backend', port=80): Max retries exceeded ...
            Connection to java-api.backend timed out. (connect timeout=3)","target":"http://java-api.backend"}
```

Note in the `/relay` error: `host='java-api.backend'` — the name still **resolved** (DNS is a
separate service, not blocked); only the **connection** was denied. Right now even the
legitimate python→java path is locked out — default-deny blocks *all* inbound.

---

## State 3 — allow python: re-open exactly one path

Apply [`net/netpol-allow-python-to-java.yaml`](net/netpol-allow-python-to-java.yaml) on top of
the deny. It selects `app=java-api` and permits ingress **only** from a source that is *both*
in namespace `frontend` **and** a pod labelled `app=python-api`, on TCP 8080.

```bash
kubectl apply -f net/netpol-allow-python-to-java.yaml
```
```
$ kubectl get networkpolicy -n backend
NAME                           POD-SELECTOR   AGE
allow-python-api-to-java-api   app=java-api   7s
default-deny-ingress           <none>         5m19s

/relay            -> {"java":{"message":"Hello, from-python!","pod":"java-api-...","served_by":"java"},"python":"..."}   # 200
frontend netshoot -> 000     # right namespace, WRONG pod (app=netshoot, not python-api)
intruder netshoot -> 000     # wrong namespace
```

The allow rule is scoped to a **pod identity + port**, not a whole namespace — so even the
netshoot sitting *in frontend* stays blocked; only `python-api` gets through.

---

## Scorecard

| State | Policies in `backend` | `/relay` (python→java) | frontend netshoot | intruder netshoot |
|---|---|:---:|:---:|:---:|
| 1. baseline | none | 200 | 200 | 200 |
| 2. default-deny | `default-deny-ingress` | ✗ timeout | 000 | 000 |
| 3. allow python | `+ allow-python-api-to-java-api` | **200** | **000** | **000** |

## Takeaways

- Kubernetes default networking is **allow-all**; nothing in the app YAML grants pod-to-pod
  access — it works until a NetworkPolicy takes it away.
- A NetworkPolicy is **deny-by-exception**: the moment *one* Ingress policy selects a pod, that
  pod flips to "deny all inbound except what an `ingress:` rule allows."
- The pattern is **default-deny first, then narrow allow-rules**. Scope the allow to a pod
  label + port, not a namespace, for least privilege.
- A blocked call returns **`000`** (dropped packets → timeout), not a `403` — the firewall is
  silent by design.
