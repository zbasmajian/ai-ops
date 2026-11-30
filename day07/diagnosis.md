# Day 7 · Exercise 6 — Break it and diagnose it

**Change:** in the host Ingress, set `hello-py`'s backend port from `80` to `8080` — a port the
`hello-py` Service does **not** expose — and re-apply
([`traefik/ingress-host-broken.yaml`](traefik/ingress-host-broken.yaml)).

```bash
kubectl apply -f traefik/ingress-host-broken.yaml   # hello-py backend port: 8080 (wrong)
```

## Symptom

```bash
curl -i http://hello-py.localhost:8080/hello | head -1
# HTTP/1.1 404 Not Found
curl -o /dev/null -w "%{http_code}\n" http://hello-java.localhost:8080/hello
# 200        <-- the other hosts are unaffected
```

**`404 Not Found`** for `hello-py.localhost` only. Not a `502`/`503`: because the backend port
is invalid, Traefik never builds a working router/service for that host, so there is simply **no
route** to match — which surfaces as 404, not a bad-gateway.

## What each tool showed

### 1. `curl -i`
Status line `HTTP/1.1 404 Not Found`. Tells us the request reached Traefik but matched no valid
router for this host — points at the ingress/route config, not the app (the pod is healthy).

### 2. `kubectl -n apps get endpoints hello-py` + the Service's ports
```
NAME       ENDPOINTS
hello-py   192.168.62.141:8080            # <-- endpoint is the pod's targetPort (container 8080)

$ kubectl -n apps get svc hello-py -o jsonpath='{.spec.ports}'
[{"name":"http","port":80,"protocol":"TCP","targetPort":8080}]
```
The **Service port is 80** (its `targetPort` happens to be 8080). The endpoint showing `:8080` is
the *container* port — the classic red herring that tempts you to "fix" the Ingress to 8080. An
Ingress backend must reference the **Service `port` (80)**, not the container/targetPort.

### 3. Traefik dashboard / API + logs
`http://dashboard.localhost:8080/api/http/services` flags the `hello-py` service with an error
anchored at `"path":"/spec/ports/0"` — i.e. the referenced port doesn't exist on the Service. In
the dashboard (HTTP → Routers/Services) the `hello-py` service shows **red/errored** while
`hello-java` and `hello-go` are green. The Traefik access log shows no successful line for
`hello-py` (only the healthy hosts appear).

## Root cause

The Ingress backend pointed at port **8080**, but the `hello-py` Service only publishes port
**80**. With no matching Service port, Traefik can't construct the backend, drops the route, and
requests to that host fall through to a 404.

## Fix

```bash
kubectl apply -f traefik/ingress-host.yaml     # hello-py backend port back to 80
curl -o /dev/null -w "%{http_code}\n" http://hello-py.localhost:8080/hello
# 200
```

## Takeaways

- An Ingress/IngressRoute backend references the **Service port**, not the pod's container
  (target) port — even when they differ. Check `kubectl get svc <name> -o jsonpath='{.spec.ports}'`.
- A misconfigured backend port shows up as **404** (no router built), not 502 — so "404 on one
  host while others work" points at that host's route/backend config.
- Three complementary tools: `curl -i` (what the client sees), `get endpoints`/`get svc` (does the
  port exist?), and the Traefik dashboard/API + logs (did Traefik build the router, and why not).
