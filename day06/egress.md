# Day 6 · Exercise 2 — Lock down egress too

Exercise 1 controlled **ingress** to the backend. This controls **egress** from the frontend:
`python-api` should be able to reach *only* the backend (for `/relay`) and DNS — nothing else
on the internet.

Policy: [`net/netpol-egress-frontend.yaml`](net/netpol-egress-frontend.yaml) — selects
`app=python-api` in `frontend`, `policyTypes: [Egress]`, and allows exactly two destinations:

1. **DNS** — UDP/TCP 53 to `kube-system` (where CoreDNS runs), or `java-api.backend` can't be resolved.
2. **backend on TCP 8080** — the only app path python needs.

Everything else outbound (e.g. `https://example.com` on 443) is denied.

> The `python-api` image (`hello-py-app:1.1`, Debian trixie) has **no `curl`**, so the external
> test uses `python3 urllib` instead of `curl https://example.com`. Same thing: an outbound
> HTTPS request from the python pod.

```bash
PY=$(kubectl get pod -n frontend -l app=python-api -o jsonpath='{.items[0].metadata.name}')
EXT='import urllib.request,ssl
try:
    r=urllib.request.urlopen("https://example.com", timeout=6, context=ssl._create_unverified_context())
    print("example.com ->", r.status)
except Exception as e:
    print("example.com -> BLOCKED:", type(e).__name__, str(e)[:80])'
```

---

## Before — no egress policy (default allow-all egress)

```
--- /relay (internal to backend) ---
{"java":{"message":"Hello, from-python!","pod":"java-api-...","served_by":"java"},"python":"python-api-..."}

--- external from python pod ---
$ kubectl -n frontend exec $PY -- python3 -c "$EXT"
example.com -> 200
```

Both work: python can reach the backend **and** the open internet.

## After — apply the egress policy

```bash
kubectl apply -f net/netpol-egress-frontend.yaml
```
```
$ kubectl get networkpolicy -n frontend
NAME                POD-SELECTOR     AGE
egress-python-api   app=python-api   6s

--- /relay (internal to backend) ---
{"java":{"message":"Hello, from-python!","pod":"java-api-...","served_by":"java"},"python":"python-api-..."}   # still 200

--- external from python pod ---
$ kubectl -n frontend exec $PY -- python3 -c "$EXT"
example.com -> BLOCKED: URLError <urlopen error timed out>
```

`/relay` still works (DNS + backend:8080 are allowed); the HTTPS call to `example.com` now
**times out** because egress to `:443` is not in the allow-list.

---

## Why the rule targets port **8080**, not 80

`python-api` calls `http://java-api.backend` (Service port **80**). kube-proxy DNATs that to the
backend pod on **8080** inside the pod's network namespace, and Calico evaluates egress on the
**post-DNAT destination** (the real pod IP:8080). So the egress allow rule is `TCP 8080`.

## Why DNS must be explicitly allowed

An egress policy is also deny-by-exception: once it selects the pod, *all* outbound is denied
except listed rules. DNS (53 → kube-system) is a separate outbound connection; if you forget it,
`java-api.backend` fails to **resolve** and `/relay` breaks before it ever tries to connect.

## Takeaways

- Egress policies lock down what a pod can *call out to* — defense against a compromised pod
  exfiltrating data or reaching the internet.
- Always allow **DNS** in an egress policy, or name resolution breaks.
- Ingress and egress are independent `policyTypes`; a complete lockdown usually pairs a backend
  **ingress** allow (Ex 1) with a frontend **egress** allow (this one).
