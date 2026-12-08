# Day 7 · Exercise 1 — Pain, then relief

## Before: one `port-forward` per app

To reach the three apps without an ingress, each needs its **own** `kubectl port-forward` in
its **own** terminal, on its **own** local port:

| Terminal | Command | URL |
|---|---|---|
| 1 | `kubectl -n apps port-forward svc/hello-py 8001:80` | http://localhost:8001/hello |
| 2 | `kubectl -n apps port-forward svc/hello-java 8002:80` | http://localhost:8002/hello |
| 3 | `kubectl -n apps port-forward svc/hello-go 8003:80` | http://localhost:8003/hello |

So: **3 terminals, 3 ports, 3 different URLs** — and each tunnel dies the moment you close its
terminal. Captured output (all three running at once):

```
localhost:8001/hello -> {"served_by":"python","pod":"hello-py-..."}
localhost:8002/hello -> {"served_by":"java","pod":"hello-java-..."}
localhost:8003/hello -> {"served_by":"go","version":"v1","pod":"hello-go-..."}
```

## After: one host-based Ingress through Traefik

Remove the port-forwards. Apply a single `Ingress` ([`traefik/ingress-host.yaml`](traefik/ingress-host.yaml)):

```bash
kubectl apply -f traefik/ingress-host.yaml
kubectl -n apps get ingress
# NAME          CLASS     HOSTS                                                        PORTS
# hello-hosts   traefik   hello-py.localhost,hello-java.localhost,hello-go.localhost   80
```

Now all three are reachable through **one** entry point (`localhost:8080`, which kind maps to
Traefik's port 80), distinguished by hostname — **no terminals left open**:

```
http://hello-py.localhost:8080/hello   -> {"served_by":"python",...}
http://hello-java.localhost:8080/hello -> {"served_by":"java",...}
http://hello-go.localhost:8080/hello   -> {"served_by":"go","version":"v1",...}
```

## What I gained and lost

I gained a single, stable front door: one port (8080) and clean hostnames instead of three
throwaway tunnels, no terminals to keep alive, and a declarative routing rule that lives in the
cluster and survives restarts — plus room to layer on path routing, middlewares, auth, TLS and
traffic-splitting (the rest of Day 7), none of which `port-forward` can do. What I gave up is the
zero-setup immediacy of `port-forward` (no controller to install) and its usefulness for *ad-hoc*
debugging of a single pod; `port-forward` also reaches a Service directly without exposing it to
anyone else, whereas the Ingress publishes these apps to everything that can reach Traefik.
