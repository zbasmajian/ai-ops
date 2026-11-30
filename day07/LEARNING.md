# LEARNING — Traefik, one front door for your apps (Day 7)

A reference for Day 7: replace per-app `port-forward`/NodePort with a single **ingress
controller** (Traefik), installed by **Helm**, and route by host/path with middlewares, weighted
splits, auth and TLS. Built on the Calico kind cluster from Day 6. Companion to
`day06/LEARNING.md`. Written for future me.

---

## 0. Helm — the Kubernetes package manager

Real software (like Traefik) is a dozen+ objects (Deployment, Service, RBAC, CRDs, dashboard).
Helm installs them as one unit from a **chart**.

| Term | Meaning |
|---|---|
| **Chart** | the package: templated YAML for all objects + default values |
| **Repo** | server hosting charts (`traefik/traefik`) |
| **Values** | your overrides for the chart defaults (a `-f values.yaml` file) |
| **Release** | one installed instance of a chart, with a name |

```bash
helm repo add traefik https://traefik.github.io/charts && helm repo update
helm show values traefik/traefik | less            # every setting you could override
helm install traefik traefik/traefik -n traefik --create-namespace -f values-kind.yaml
helm list -n traefik                                # what's installed
helm upgrade traefik traefik/traefik -n traefik -f values-kind.yaml
helm uninstall traefik -n traefik
helm install ... --dry-run                          # render + schema-validate WITHOUT installing
```

### Chart-version gotcha (hit on Day 7)
Charts validate your values against a JSON schema (`additionalProperties: false`), and the schema
changes between chart versions. The course `values-kind.yaml` was written for an older chart;
installing chart **43.0.0 (app v3.8.0)** failed with:
```
at '/service': additional properties 'type' not allowed
at '': additional properties 'logs' not allowed
```
Fixes, in an **adapted copy** (never edit a file you can't explain):
- `service.type: ClusterIP` → **removed** (no longer accepted; also the chart default Service is
  now `LoadBalancer`, which on kind sits at `EXTERNAL-IP <pending>` — harmless, see below).
- `logs: {general.level, access.enabled}` → split into top-level **`log: {level}`** +
  **`accessLog: {enabled}`**.
Always `helm show values <chart> | less` and `--dry-run` first when a values file is from a
different chart version.

---

## 1. Ingress controller — one front door

A **reverse proxy** that owns the cluster's HTTP ports and routes each request to the right app
by **hostname** or **path**, replacing a pile of `port-forward`s/NodePorts. Traefik is one
implementation (others: NGINX Ingress, HAProxy).

- Traefik **watches** the cluster for routing objects and reconfigures live (no restart). That's
  the `providers:` block: `kubernetesIngress` (standard `Ingress`) + `kubernetesCRD` (Traefik's
  `IngressRoute`/`Middleware`).
- On kind there's no cloud load balancer, so Traefik binds the node's ports via **`hostPort: 80/443`**;
  `kind-config` maps **laptop 8080 → node 80**, **8443 → node 443**. So you curl
  `http://<host>.localhost:8080`. The Service being `LoadBalancer/<pending>` doesn't matter —
  traffic goes through hostPort, not the Service's external IP.
- `*.localhost` resolves to 127.0.0.1 automatically (no /etc/hosts edits needed).
- Dashboard (learning only, no auth): `http://dashboard.localhost:8080/dashboard/`; API at
  `/api/http/routers`, `/api/http/services` (great for diagnosis).

---

## 2. Ingress vs IngressRoute

| | standard `Ingress` (networking.k8s.io) | `IngressRoute` (traefik.io CRD) |
|---|---|---|
| Portable across controllers | yes | no (Traefik-only) |
| Host / path routing | yes | yes (richer matchers: `Host(...) && PathPrefix(...)`) |
| Middlewares, weighting, TLS options | only via annotations | first-class |
| Picks Traefik via | `ingressClassName: traefik` (or default class) | `entryPoints: [web|websecure]` |

```yaml
# Ingress (host-based)
spec: { ingressClassName: traefik, rules: [ { host: hello-py.localhost, http: { paths: [...] } } ] }
```
```yaml
# IngressRoute (path + middleware)
spec:
  entryPoints: [web]
  routes:
    - match: Host(`apps.localhost`) && PathPrefix(`/python`)
      kind: Rule
      middlewares: [ { name: strip-app-prefixes } ]
      services: [ { name: hello-py, port: 80 } ]
```

A backend references the **Service `port`** (e.g. 80), never the pod's container/`targetPort`.

---

## 3. Middlewares (Traefik CRDs) — transform requests on the way through

Reusable, chainable per-route. Reference from an `IngressRoute` as `{name, namespace}`, or from a
standard `Ingress` as `<namespace>-<name>@kubernetescrd` in an annotation.

| Middleware | Does | Key fields |
|---|---|---|
| `stripPrefix` | remove a path prefix so the app sees `/`, not `/python` | `prefixes: [/python, ...]` |
| `rateLimit` | token-bucket throttle → `429` when exceeded | `average` (refill/s), `burst` (bucket size) |
| `basicAuth` | require username/password | `secret:` (htpasswd under key `users`) |
| `headers` | add/replace headers | `customResponseHeaders` |
| `redirectScheme` | HTTP→HTTPS | `scheme: https, port: "8443", permanent: true` |

- **StripPrefix**: without it, `/python/hello` hits the app as `/python/hello` → 404; with it the
  app sees `/hello`. (The Go app echoes `"path"`, so you can see the strip worked.)
- **RateLimit**: `average: 2, burst: 3` → ~a burst of 3 passes, the rest get `429`; after traffic
  stops the bucket refills (`sleep 5` → a request succeeds). Exact counts vary run-to-run.
- **BasicAuth**: `openssl passwd -apr1 '<pw>'` → `admin:$apr1$...`; `kubectl -n apps create secret
  generic basic-auth --from-file=users=users.txt` — **never commit the password**. `401` without
  or with wrong creds, `200` with correct.

---

## 4. Weighted routing (canary) — `TraefikService`

Split traffic across two backends by weight:
```yaml
kind: TraefikService
spec:
  weighted:
    services:
      - { name: hello-go-v1, port: 80, weight: 80 }
      - { name: hello-go-v2, port: 80, weight: 20 }
```
An `IngressRoute` points at it with `kind: TraefikService`. Weights are **ratios** (80:20 = 4:1),
not quotas. Routing is probabilistic, so over N requests the split *converges* to the ratio but a
finite sample has noise — expect "close to 80/20, closer as N grows," never a guaranteed exact
count. Changing weights = re-`apply` the same `TraefikService` (update in place).

```bash
# measure: the app echoes "version", so count responses
for i in $(seq 1 200); do curl -s http://canary.localhost:8080/hello; done \
  | sed -E 's/.*"version":"([^"]+)".*/\1/' | sort | uniq -c
```

---

## 5. Diagnosing a broken route (Day 7 Ex6)

Wrong backend **port** (Service port 80 referenced as 8080) → Traefik builds **no router** for
that host → **`404`** (not 502), other hosts unaffected. Three tools:

```bash
curl -i http://hello-py.localhost:8080/hello | head -1       # 1. 404 — client's view
kubectl -n apps get svc hello-py -o jsonpath='{.spec.ports}' # 2. Service port is 80 (targetPort 8080 is a red herring)
kubectl -n apps get endpoints hello-py                       #    endpoint :8080 = container port, NOT what Ingress uses
curl -s http://dashboard.localhost:8080/api/http/services    # 3. hello-py service errored at /spec/ports/0
kubectl -n traefik logs deploy/traefik --tail=40             #    no successful line for the broken host
```
Fix: reference the Service `port` (80), re-apply, `200`.

---

## 6. Day 7 setup recap (reusing the Day 6 Calico cluster — no recreate)

```bash
# images: :1.1 py/java survived from Day 6; build the new Go API
docker build --platform linux/amd64 --provenance=false --sbom=false -t hello-go-api:1.0 day-07-traefik-ingress/go-api
kind load docker-image hello-go-api:1.0 --name ai-ops-training
kubectl apply -f traefik/apps.yaml                            # 3 ClusterIP apps in ns apps
helm install traefik traefik/traefik -n traefik --create-namespace -f values-kind.yaml
kubectl -n traefik rollout status deploy/traefik
```
Day 6's NetworkPolicies live in `frontend`/`backend`; Day 7's apps are in `apps` + `traefik`, so
they don't interfere — the Calico cluster is reused as-is.

> Not done: **Ex7 (TLS, optional)** needs `mkcert` (verify issuer with `curl -v`), which isn't
> installed on this machine. The pieces are in `traefik/ingressroute-tls.yaml` (course) + the
> `https-redirect` middleware (`redirectScheme` to port 8443); do it after `mkcert` is installed.
