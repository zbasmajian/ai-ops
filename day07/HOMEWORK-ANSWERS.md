# Day 7 homework: answers, in detail

Assignments: `day-07-traefik-ingress/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day07/`. Run every command
from the repo root (`aiops-training/`), in Git Bash.

Before you start, these must be done (tutorial Steps 1–5): the cluster exists, the three apps are
running in namespace `apps`, Traefik is installed, and `ingress-host.yaml` is applied.

Quick check:

```bash
for a in py java go; do curl -s -o /dev/null -w "hello-$a: %{http_code}\n" http://hello-$a.localhost:8080/hello; done
# hello-py: 200   hello-java: 200   hello-go: 200
```

Outputs below are real, captured on 2026-12-08 on the `ai-ops-training` kind cluster with Traefik chart
43.0.0 (pod names and IPs will differ on your machine).

| # | Exercise | Files | Deliverable |
|---|---|---|---|
| 1 | Pain, then relief | `traefik/ingress-host.yaml` (course copy) | `before-after.md` |
| 2 | Host and path rules | `traefik/routes.yaml` | `routes.yaml` |
| 3 | Rate limit, proved | `traefik/rate-limit.yaml` | `ratelimit.md` |
| 4 | Basic auth | course `middlewares.yaml` + `ingressroute-auth.yaml` | `auth.md` |
| 5 | Measured 80/20 split | course `weighted.yaml`, `traefik/weighted-90-10.yaml` | `split.md` |
| 6 | Break it and diagnose it | `traefik/ingress-host-broken.yaml` | `diagnosis.md` |
| 7 | TLS for the Java API (optional) | `traefik/tls-java.yaml` | (commands + output) |

---

## Exercise 1: Pain, then relief

> Open three terminals with `port-forward` to the three apps and record how many terminals, ports
> and URLs you needed. Then remove them and reach all three via Traefik with one host-based Ingress.
> Add one paragraph on what you gained and lost.

### Before: port-forward

`kubectl port-forward` opens a tunnel from a port on your laptop, through the Kubernetes API
server, to a pod. It **blocks** the terminal while it runs, so each one needs its own terminal:

```bash
# Terminal 1
kubectl -n apps port-forward svc/hello-py 8001:80
#  Forwarding from 127.0.0.1:8001 -> 8080
# Terminal 2
kubectl -n apps port-forward svc/hello-java 8002:80
# Terminal 3
kubectl -n apps port-forward svc/hello-go 8003:80
```

`svc/hello-py 8001:80` = "laptop port 8001 → **Service** port 80". The output says `-> 8080`
because port-forward resolves the Service to one pod and connects to its `targetPort`. It doesn't
load-balance: it sticks to that one pod until it's stopped.

Terminal 4, test:

```bash
curl -s http://localhost:8001/hello; echo   # {"message":"Hello, world!","pod":"hello-py-...","served_by":"python"}
curl -s http://localhost:8002/hello; echo   # {"message":"Hello, world!","served_by":"java","pod":"hello-java-..."}
curl -s http://localhost:8003/hello; echo   # {"message":"Hello, world!","path":"/hello",...,"served_by":"go","version":"v1"}
```

**Count: 3 terminals (+1 to test), 3 local ports (8001, 8002, 8003), 3 URLs.** Each port has to be
free and remembered, and each tunnel dies when its terminal closes or its pod restarts.

Stop all three with `Ctrl+C`.

### After: one host-based Ingress

```bash
kubectl apply -f day-07-traefik-ingress/traefik/ingress-host.yaml
curl -s http://hello-py.localhost:8080/hello; echo
curl -s http://hello-java.localhost:8080/hello; echo
curl -s http://hello-go.localhost:8080/hello; echo
```

**Count: 0 extra terminals, 1 port (8080), 3 readable URLs that differ only by hostname.** Adding a
fourth app is one more `host:` rule; no new port, no new terminal.

### `before-after.md`: model answer

| | port-forward | Traefik + Ingress |
|---|---|---|
| Terminals kept open | 3 | 0 |
| Laptop ports | 3 (8001, 8002, 8003) | 1 (8080) |
| URLs | `localhost:8001/hello`, `localhost:8002/hello`, `localhost:8003/hello` | `hello-py.localhost:8080/hello`, `hello-java...`, `hello-go...` |
| Survives a pod restart | no, the tunnel breaks | yes, Traefik follows the endpoints |
| Load-balances over replicas | no, one pod | yes |
| Config lives in | my terminal history | a YAML file in git, applied to the cluster |

**Gained and lost:** I gained one stable front door: one port and readable hostnames instead of
three tunnels tied to open terminals. The routing is a declarative object in the cluster that
survives restarts, load-balances over all Ready pods, and gives me a place to add path routing,
rate limits, auth, TLS and traffic splits without touching the apps. What I lost is simplicity:
port-forward needs nothing installed and works for any Service instantly, while the Ingress needs a
controller (Traefik, its Helm chart, CRDs, port mappings) that is one more thing to run, upgrade and
debug. port-forward is also private (only my laptop, through my kubectl credentials), whereas a route
on Traefik is reachable by anyone who can reach port 8080. For a quick one-off look at a single pod,
port-forward is still the right tool; for "how users reach my apps", the ingress controller is.

---

## Exercise 2: Host and path rules

> Write `routes.yaml` so that `apps.localhost/python` goes to the Python API, `/java` to the Java API,
> and `/go` to the Go API, with a StripPrefix middleware for each.

### Solution: `heyjobs-labs/day07/traefik/routes.yaml`

```yaml
# Day 7 · Exercise 2 — host + path routing on apps.localhost.
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: strip-app-prefixes
  namespace: apps
spec:
  stripPrefix:
    prefixes:            # whichever of these the path starts with is removed
      - /python
      - /java
      - /go
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: hello-routes
  namespace: apps
spec:
  entryPoints: [web]
  routes:
    - match: Host(`apps.localhost`) && PathPrefix(`/python`)
      kind: Rule
      middlewares:
        - name: strip-app-prefixes
      services:
        - name: hello-py
          port: 80
    - match: Host(`apps.localhost`) && PathPrefix(`/java`)
      kind: Rule
      middlewares:
        - name: strip-app-prefixes
      services:
        - name: hello-java
          port: 80
    - match: Host(`apps.localhost`) && PathPrefix(`/go`)
      kind: Rule
      middlewares:
        - name: strip-app-prefixes
      services:
        - name: hello-go
          port: 80
```

### Why it's built this way

- **One host, three routers.** Each `routes:` entry becomes a Traefik router. All three share
  ``Host(`apps.localhost`)``; the `PathPrefix` picks the app.
- **Why StripPrefix is needed:** without it the Python app receives `/python/hello` and answers 404
  (Flask only knows `/hello`). The middleware rewrites the path to `/hello` before forwarding.
- **One middleware with three prefixes vs three middlewares:** the homework says "a StripPrefix
  middleware for each". One shared middleware listing all three prefixes does the job, because each
  router only ever sees paths starting with its own prefix. If you prefer to read the homework
  literally, make three Middlewares (`strip-python` with `[/python]`, etc.) and give each route its
  own. Both are correct; the shared one is less YAML, separate ones are more explicit.
- **Order matters for prefix lists?** No. Traefik removes the first prefix in the list that matches.
  `/python` and `/go` can't both match the same path.
- **Port 80** is the Service port (Exercise 6 shows what happens otherwise).

### Proof

```bash
kubectl apply -f heyjobs-labs/day07/traefik/routes.yaml
#  middleware.traefik.io/strip-app-prefixes created
#  ingressroute.traefik.io/hello-routes created

for a in python java go; do curl -s -w "  [%{http_code}]\n" http://apps.localhost:8080/$a/hello; done
#  {"message":"Hello, world!","pod":"hello-py-...","served_by":"python"}  [200]
#  {"message":"Hello, world!","served_by":"java","pod":"hello-java-..."}  [200]
#  {"message":"Hello, world!","path":"/hello","pod":"hello-go-...","served_by":"go","version":"v1"}  [200]
#                                ↑ the Go app received /hello: the prefix was stripped
curl -s -w "  [%{http_code}]\n" http://apps.localhost:8080/nothing
#  404 page not found  [404]      ← Traefik: no router for /nothing
```

### Things to notice

- `apps.localhost/go` (no trailing path) → the app receives `/`, which the Go app answers.
- `apps.localhost/gopher` → also matches ``PathPrefix(`/go`)`` (it's a string prefix), is stripped
  to `pher`, and reaches the Go app. To make it strict, match ``PathPrefix(`/go/`) || Path(`/go`)``.
- The same thing as a standard Ingress would need the middleware attached by annotation:
  `traefik.ingress.kubernetes.io/router.middlewares: apps-strip-app-prefixes@kubernetescrd`.

---

## Exercise 3: Rate limit, proved

> Apply a rate limit of average 2, burst 3 to one route. Run the loop and save the `200`/`429`
> counts. Then wait 5 seconds and show a single request succeeds.

### Solution: `heyjobs-labs/day07/traefik/rate-limit.yaml`

```yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: ratelimit-2-3
  namespace: apps
spec:
  rateLimit:
    average: 2     # refill 2 tokens per second (period defaults to 1s)
    burst: 3       # the bucket holds at most 3 tokens
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: hello-ratelimited
  namespace: apps
spec:
  entryPoints: [web]
  routes:
    - match: Host(`rate.localhost`)     # its own host, so other routes stay unlimited
      kind: Rule
      middlewares:
        - name: ratelimit-2-3
      services:
        - name: hello-go
          port: 80
```

### Proof

```bash
kubectl apply -f heyjobs-labs/day07/traefik/rate-limit.yaml

for i in $(seq 1 20); do
  curl -s -o /dev/null -w "%{http_code}\n" http://rate.localhost:8080/hello
done | sort | uniq -c
#     12 200
#      8 429

sleep 5
curl -s -o /dev/null -w "%{http_code}\n" http://rate.localhost:8080/hello
#  200
```

Look at a rejected response:

```bash
for i in $(seq 1 6); do curl -s -o /dev/null http://rate.localhost:8080/hello; done
curl -s -i http://rate.localhost:8080/hello | head -4
#  HTTP/1.1 429 Too Many Requests
#  Retry-After: 1                  ← seconds until the client may retry
#  X-Retry-In: 400.505997ms        ← Traefik's more precise version
#  ...
```

### `ratelimit.md`: explanation

**How the numbers come about.** The middleware is a token bucket that holds at most 3 tokens
(`burst`) and gets 2 new tokens per second (`average`). Each request takes a token; no token → 429
straight away (no queueing).

- The loop starts with a full bucket → the first **3** requests pass.
- The loop takes time to run. In Git Bash each curl process takes roughly 100–200 ms, so 20 requests
  take ~3–4 seconds, and during that time the bucket refills at 2/s, giving **~6–8 more** passes.
- So expect roughly `3 + 2 × (loop duration in seconds)` 200s. My run: 12 × 200, 8 × 429. On a
  faster machine (Linux/macOS, where curl starts faster) you'll see fewer 200s, e.g. 5–7.

**Why the count changes from run to run:** it depends on how long the loop takes, not on the
request count. Run it with `time` to see the link:
`time (for i in $(seq 1 20); do curl -s -o /dev/null http://rate.localhost:8080/hello; done)`.

**Why the request after 5 s succeeds:** after 5 quiet seconds the bucket has refilled (2/s × 5 s =
10, capped at 3). Even 1 second would be enough for one request.

**Per client:** the bucket is per **source IP** by default (`sourceCriterion`). All my requests come
from `172.18.0.1` (the Docker gateway in front of the node), so they share one bucket. Behind
another proxy you'd configure `sourceCriterion.ipStrategy.depth` to use the `X-Forwarded-For` IP
instead, otherwise every user shares one bucket.

**What it's for:** protecting an app from floods, bugs in clients and brute force, with no app code
changed. A 429 with `Retry-After` tells well-behaved clients when to try again.

---

## Exercise 4: Basic auth

> Protect one app with basic auth using a Secret you create with `kubectl` (no secret in any file
> you commit). Show `401` without credentials, `401` with wrong ones, and `200` with the right ones.

### Solution

1. **Create the credentials only in the cluster:**

```bash
HASH=$(openssl passwd -apr1 'S3cret-pass')        # hashed with a random salt, Apache apr1 format
printf 'admin:%s\n' "$HASH" > users.txt           # htpasswd line: admin:$apr1$<salt>$<hash>
kubectl -n apps create secret generic basic-auth --from-file=users=users.txt
rm -f users.txt                                   # nothing left on disk
```

`--from-file=users=users.txt` means: create a key called **`users`** whose value is the file's
content. The `basicAuth` middleware looks for exactly that key. To add a second user, put two
lines in the file.

Even better, no file at all:
```bash
kubectl -n apps create secret generic basic-auth \
  --from-literal=users="admin:$(openssl passwd -apr1 'S3cret-pass')"
```
(Careful: the password is still visible in your shell history. Prefix the line with a space or use
`read -s PW` to type it.)

2. **Middleware + route**: the course files as they are:
   - `middlewares.yaml` → Middleware `basic-auth` with `basicAuth.secret: basic-auth`
   - `ingressroute-auth.yaml` → `secure.localhost` → `basic-auth` → `hello-java:80`

```bash
kubectl apply -f day-07-traefik-ingress/traefik/middlewares.yaml
kubectl apply -f day-07-traefik-ingress/traefik/ingressroute-auth.yaml
```

### Proof

```bash
curl -s -o /dev/null -w "no creds:    %{http_code}\n" http://secure.localhost:8080/hello
curl -s -o /dev/null -w "wrong creds: %{http_code}\n" -u admin:nope http://secure.localhost:8080/hello
curl -s -w "  right creds: %{http_code}\n" -u admin:S3cret-pass http://secure.localhost:8080/hello
```
```
no creds:    401
wrong creds: 401
{"message":"Hello, world!","served_by":"java","pod":"hello-java-..."}  right creds: 200
```

```bash
curl -s -i http://secure.localhost:8080/hello | grep -i www-auth
#  Www-Authenticate: Basic realm="traefik"
```

### `auth.md`: explanation

- **401 Unauthorized** + `WWW-Authenticate: Basic realm="traefik"` is the standard challenge: "send
  me credentials". With no or wrong credentials you get the same 401, so an attacker learns nothing
  about which part was wrong.
- **How curl sends them:** `-u admin:S3cret-pass` adds `Authorization: Basic YWRtaW46UzNjcmV0LXBhc3M=`,
  which is just base64 of `admin:S3cret-pass`. Anyone who sees the request can decode it. **Use it
  only over HTTPS** in real life.
- **How Traefik checks them:** it hashes the given password with the salt stored in the `$apr1$...`
  line and compares. The cluster never stores the plain password.
- **What's committed:** only `middlewares.yaml` and `ingressroute-auth.yaml`, which contain the
  Secret's **name**, never its content. `git grep -i apr1` in the repo finds nothing.
- **Limits:** the auth is on the `secure.localhost` route only; `hello-java.localhost` still reaches
  the same app with no password. Basic auth has no logout, no lockout and no MFA, so for real users
  use `forwardAuth` with an identity provider (OAuth2 Proxy, Authelia, ...).
- **Change the password** without touching YAML: recreate the Secret
  (`kubectl -n apps delete secret basic-auth` + create again). Traefik notices within seconds.

---

## Exercise 5: A measured 80/20 split

> Use `weighted.yaml` and a 200-request loop to count responses per version. Then change to 90/10,
> re-apply, and measure again. In `split.md` explain why the counts are never exactly 80/20.

### 80/20

```bash
kubectl apply -f day-07-traefik-ingress/traefik/weighted.yaml
kubectl -n apps rollout status deploy/hello-go-v1 deploy/hello-go-v2

for i in $(seq 1 200); do curl -s http://canary.localhost:8080/hello; echo; done \
  | sed -E 's/.*"version":"([^"]+)".*/\1/' | sort | uniq -c
```
```
    160 v1
     40 v2
```

### 90/10

`heyjobs-labs/day07/traefik/weighted-90-10.yaml` contains **only** the TraefikService, with new
weights. The same `name` + `namespace` means `kubectl apply` updates the existing object in place,
and the Deployments, Services and IngressRoute stay as they are:

```yaml
apiVersion: traefik.io/v1alpha1
kind: TraefikService
metadata:
  name: hello-go-weighted
  namespace: apps
spec:
  weighted:
    services:
      - name: hello-go-v1
        port: 80
        weight: 90
      - name: hello-go-v2
        port: 80
        weight: 10
```

```bash
kubectl apply -f heyjobs-labs/day07/traefik/weighted-90-10.yaml
#  traefikservice.traefik.io/hello-go-weighted configured        ← "configured" = changed in place
for i in $(seq 1 200); do curl -s http://canary.localhost:8080/hello; echo; done \
  | sed -E 's/.*"version":"([^"]+)".*/\1/' | sort | uniq -c
```
```
    180 v1
     20 v2
```

No pod restarted and no request failed. Traefik switched to the new weights within a second. That's
how canary tools (Flagger, Day 22) move traffic: 10% → 20% → 50% → 100%, by rewriting weights.

### Wait, they ARE exact?

Yes, in this lab they are, and that's the interesting part. Look at the order:

```bash
kubectl apply -f day-07-traefik-ingress/traefik/weighted.yaml      # back to 80/20
for i in $(seq 1 10); do curl -s http://canary.localhost:8080/hello | sed -E 's/.*"version":"([^"]+)".*/\1/'; echo -n " "; done; echo
#  v1 v1 v1 v1 v2 v1 v1 v1 v1 v2
```

It's a fixed pattern, not a coin flip. Traefik's `weighted` service uses **smooth weighted
round-robin** (internally an "earliest deadline first" schedule): each backend gets a turn in
proportion to its weight, spread out as evenly as possible. With 80:20 that's "4 × v1, 1 × v2",
repeating. One client sending requests **one at a time** and counting a multiple of 5 requests will
always see exactly 80/20.

### `split.md`: why it's never exactly 80/20 in practice

The weights set a **schedule**, not a guarantee for any one observer. The count you measure is
exactly 80/20 only under lab conditions: one Traefik pod, one client, requests one after another, a
multiple of 5, nothing else going on. In reality:

1. **You share the schedule with everyone else.** The round-robin counter is global per router.
   When other users' requests land between yours, you only see *some* positions of the pattern.
   Measured with 3 clients in parallel (60 requests each, 80/20): the total was still 144/36, but
   the individual clients saw different splits (see the table below). Each user's own experience
   isn't 80/20.
2. **Several Traefik replicas each keep their own counter.** With `replicas: 3` and a load balancer
   in front spreading requests, each replica runs its own 4:1 pattern from its own starting point. The
   total over all of them drifts from exact 80/20.
3. **The sample size isn't a multiple of the cycle.** 80:20 repeats every 5 requests; 90:10 every 10.
   203 requests can't be exactly 80%. 80% of 203 is 162.4.
4. **Failures and health changes.** If a v2 pod is restarting or not Ready, it's dropped from the
   pool and v1 gets everything for a while. A retry middleware can resend a failed request to the
   other version. Either way, the count moves.
5. **Restarts and config changes reset the schedule.** Every time the config is reloaded (a weight
   change, any route change), the balancer is rebuilt and the pattern starts again.
6. **Sticky sessions**, if turned on (`sticky.cookie`), pin a user to one version, so the split
   follows the number of *users*, not requests.
7. **Other load balancers aren't deterministic.** Many controllers and service meshes pick a
   backend **at random** with probability 80%. Then 200 requests give "about 160", typically
   between ~150 and ~170 (standard deviation √(200 × 0.8 × 0.2) ≈ 5.7), and only converge to 80/20
   as the count grows.

**Weights are ratios, not percentages:** `80/20`, `8/2` and `4/1` behave the same. The weights
don't need to add up to 100.

**So the right expectation is:** "the ratio over all traffic is 80:20; any single measurement is
close to that, and exactly that only in the ideal lab case". Canary analysis therefore looks at
**error rates per version**, not at precise counts.

Measured with 3 parallel clients (this is the data for point 1):

```bash
for c in 1 2 3; do
  (for i in $(seq 1 60); do curl -s http://canary.localhost:8080/hello; echo; done > client$c.txt) &
done; wait
cat client*.txt | sed -E 's/.*"version":"([^"]+)".*/\1/' | sort | uniq -c
for c in 1 2 3; do echo -n "client$c: "; sed -E 's/.*"version":"([^"]+)".*/\1/' client$c.txt | sort | uniq -c | tr '\n' ' '; echo; done
rm client*.txt
```
```
    144 v1
     36 v2
client1:  47 v1  13 v2
client2:  49 v1  11 v2
client3:  48 v1  12 v2
```

The **total** is still exactly 80/20 (144/36 of 180): the shared counter kept the schedule. But
**no single client** saw 80/20 (48/12 would be exact): 78%, 82%, 80%.

### The label trap I hit

`weighted.yaml`'s pods have the labels `app: hello-go` **and** `version: v1/v2`. The original
Service `hello-go` (from `apps.yaml`) selects `app: hello-go` only, so it **also** picks up the v1
and v2 pods. After this exercise `hello-go.localhost` round-robins over 3 pods:

```
     10 hello-go-78d6d48446-h584c       ← the original Deployment
     10 hello-go-v1-8495fdcdcd-bzr4j    ← canary v1
     10 hello-go-v2-75cb7d5b7d-wpgbz    ← canary v2 (!)
```

A Service selects **pods by label**, not "the pods of one Deployment". To keep them apart, give the
original pods an extra label (e.g. `track: stable`) and put it in the `hello-go` selector, or give
the canary pods a different `app` label.

---

## Exercise 6: Break it and diagnose it

> Change the Service port in an Ingress backend from `80` to `8080` (the Service has no such port)
> and re-apply. Find the problem using three tools: `curl -i`, the Traefik dashboard, and
> `kubectl get endpoints` + `kubectl -n traefik logs deploy/traefik`. Then fix it.
> **Deliverable:** `diagnosis.md`: the symptom, what each tool showed, the root cause, the fix.

### Break it

`heyjobs-labs/day07/traefik/ingress-host-broken.yaml` is a copy of `ingress-host.yaml` with one
change:

```yaml
            backend: {service: {name: hello-py, port: {number: 8080}}}   # BROKEN: Service has no 8080
```

It has the same name (`hello-hosts`), so applying it **replaces** the working Ingress:

```bash
kubectl apply -f heyjobs-labs/day07/traefik/ingress-host-broken.yaml
#  ingress.networking.k8s.io/hello-hosts configured
```

Note that **Kubernetes accepts it without complaint**: the API server doesn't check whether the
Service or the port exists. The error only shows up in the controller.

### Tool 1: `curl -i` (the client's view)

```bash
curl -s -i http://hello-py.localhost:8080/hello
#  HTTP/1.1 404 Not Found
#  Content-Type: text/plain; charset=utf-8
#  ...
#  404 page not found
curl -s -o /dev/null -w "%{http_code}\n" http://hello-java.localhost:8080/hello
#  200            ← the other hosts in the same Ingress still work
```

What it tells me: plain-text `404 page not found` = **Traefik itself** answered, because no router
matched. It's not the app's 404 (that would be Flask's HTML page) and not a 502/503 (those mean a
router exists but the backend fails). So the problem is in the routing config for `hello-py`, not
the pod.

### Tool 2: the Traefik dashboard (and its API)

Open `http://dashboard.localhost:8080/dashboard/` → **HTTP → Routers**: the routers for
`hello-java.localhost` and `hello-go.localhost` are there; **the `hello-py.localhost` router is
missing**. Under HTTP → Services there's no service for `hello-py` from this Ingress either.

The same from the command line (the dashboard is a front end for this JSON API):

```bash
curl -s http://dashboard.localhost:8080/api/http/routers | grep -o '"name":"[^"]*hello-hosts[^"]*"'
#  "name":"apps-hello-hosts-hello-go-localhost@kubernetes"
#  "name":"apps-hello-hosts-hello-java-localhost@kubernetes"
#  "name":"websecure-apps-hello-hosts-hello-go-localhost@kubernetes"
#  "name":"websecure-apps-hello-hosts-hello-java-localhost@kubernetes"
#                         ← no ...hello-py-localhost... router at all
#  (with the working Ingress there are 6: py, java, go, each on web and websecure)
```

What it tells me: Traefik **refused to build** the hello-py router, so it was skipped, not marked
red. The other two rules of the same Ingress were built normally. It doesn't show *why*; for that,
the logs.

### Tool 3: `kubectl get endpoints` / `get svc` + the Traefik logs

```bash
kubectl -n apps get endpoints hello-py
#  NAME       ENDPOINTS              AGE
#  hello-py   192.168.x.y:8080       ...       ← a Ready pod exists, so the app is fine

kubectl -n apps get svc hello-py -o jsonpath='{.spec.ports}'; echo
#  [{"name":"http","port":80,"protocol":"TCP","targetPort":8080}]     ← the Service offers port 80 only

kubectl -n traefik logs deploy/traefik --since=5m | grep ERR
#  ERR Cannot create service error="service port not found" ingress=hello-hosts namespace=apps
#      providerName=kubernetes serviceName=hello-py servicePort=&ServiceBackendPort{Name:,Number:8080,}
```

What it tells me:
- **Endpoints** show the pod is Ready and listening on `:8080`. That's the trap: the `8080` here
  is the **targetPort** (the pod's port), which makes it tempting to think "8080 is right". But an
  Ingress backend points at the **Service**, and the Service only has `port: 80`.
- **The log** says it directly: `service port not found`, for Ingress `hello-hosts`, Service
  `hello-py`, port `8080`.
- **The access log** for my curl shows `404` with router `"-"` and backend `"-"`: no router handled
  it.

### Root cause

The Ingress backend referenced **Service port 8080**, but the `hello-py` Service exposes only port
**80** (which forwards to targetPort 8080 on the pod). Traefik couldn't resolve the backend, skipped
that rule ("Cannot create service"), and since no router existed for `hello-py.localhost`, requests
fell through to Traefik's default 404. Port 8080 exists only **on the pod**; the Ingress talks to
the **Service**.

### Fix

```bash
kubectl apply -f day-07-traefik-ingress/traefik/ingress-host.yaml      # back to port 80
curl -s -o /dev/null -w "%{http_code}\n" http://hello-py.localhost:8080/hello
#  200
```

Alternatives that also work: reference the port by **name** (`port: {name: http}`), which survives
a port number change, or (if you really wanted 8080) add a second port to the Service.

### `diagnosis.md`: model answer (short form)

| | |
|---|---|
| **Symptom** | `curl -i http://hello-py.localhost:8080/hello` → `404 Not Found`, body `404 page not found` (Traefik's own). Java and Go hosts still 200. |
| **curl -i** | Traefik answered, no router matched → a routing/config problem, not the app |
| **Dashboard** | routers for hello-java and hello-go exist; **hello-py router missing** |
| **endpoints / svc** | hello-py has a Ready endpoint `IP:8080` (app is fine); the Service only has `port: 80` |
| **Traefik logs** | `ERR Cannot create service error="service port not found" ... serviceName=hello-py servicePort=8080` |
| **Root cause** | the Ingress backend used the pod's port (8080) instead of the Service port (80) |
| **Fix** | backend `port: {number: 80}` (or `{name: http}`), re-apply → 200 |
| **Lesson** | backends always reference the **Service** port. A bad backend is dropped silently by Kubernetes and shows up only as a 404 + an ERR line in Traefik's log. |

---

## Exercise 7 (optional): TLS for the Java API

> Generate a certificate for `hello-java.localhost` with mkcert, create a TLS Secret, and write an
> IngressRoute on `websecure` plus an HTTP-to-HTTPS redirect. Verify with `curl -v` that the issuer
> is mkcert.

### Solution

```bash
# 1. once per machine (Windows: winget install FiloSottile.mkcert, reopen the terminal)
mkcert -install                                  # create the local CA and trust it (answer Yes to the prompt)

# 2. certificate for exactly this hostname
mkcert hello-java.localhost
#  Created a new certificate valid for the following names 📜
#   - "hello-java.localhost"
#  The certificate is at "./hello-java.localhost.pem" and the key at "./hello-java.localhost-key.pem" ✅

# 3. TLS Secret, then delete the files
kubectl -n apps create secret tls hello-java-tls \
  --cert=hello-java.localhost.pem --key=hello-java.localhost-key.pem
rm hello-java.localhost.pem hello-java.localhost-key.pem

# 4. redirect middleware (in middlewares.yaml) + the two routes
kubectl apply -f day-07-traefik-ingress/traefik/middlewares.yaml
kubectl apply -f heyjobs-labs/day07/traefik/tls-java.yaml
```

`heyjobs-labs/day07/traefik/tls-java.yaml` (explained line by line in TUTORIAL.md Step 12):
- IngressRoute `hello-java-tls`: `entryPoints: [websecure]`, ``Host(`hello-java.localhost`)`` →
  `hello-java:80`, `tls.secretName: hello-java-tls`
- IngressRoute `hello-java-http-redirect`: `entryPoints: [web]`, same host, **`priority: 1000`**,
  middleware `https-redirect` (`redirectScheme`, `https`, port `"8443"`, permanent)

### Proof

```bash
curl -s -i http://hello-java.localhost:8080/hello | grep -iE "^HTTP|^location"
#  HTTP/1.1 301 Moved Permanently
#  Location: https://hello-java.localhost:8443/hello

curl -s https://hello-java.localhost:8443/hello; echo
#  {"message":"Hello, world!","served_by":"java","pod":"hello-java-..."}

echo | openssl s_client -connect 127.0.0.1:8443 -servername hello-java.localhost 2>/dev/null \
  | openssl x509 -noout -issuer -subject
#  issuer=O=mkcert development CA, OU=<user>@<machine>, CN=mkcert <user>@<machine>
#  subject=O=mkcert development certificate, OU=<user>@<machine>
```

On macOS/Linux the homework's `curl -v` shows it directly:
```bash
curl -v https://hello-java.localhost:8443/hello 2>&1 | grep -iE "issuer|subject|SSL connection"
#  * SSL connection using TLSv1.3 / ...
#  *  subject: O=mkcert development certificate; OU=...
#  *  issuer: O=mkcert development CA; OU=...; CN=mkcert ...
```
On Windows, Git Bash's curl uses Schannel and `-v` prints no certificate fields, so use the
openssl command above (it proves the same thing).

### Explanation

- **What mkcert did:** `mkcert -install` created a private CA ("mkcert development CA") and added
  it to the trust store of **this** machine. Every cert it signs is trusted here, and nowhere else.
  That's why `curl https://...` works without `-k`. On another laptop the same cert would be
  untrusted.
- **The TLS Secret** (`type: kubernetes.io/tls`) holds `tls.crt` + `tls.key`. Traefik loads it and
  presents the cert when a client asks for `hello-java.localhost` via **SNI**.
- **TLS termination:** HTTPS ends at Traefik; Traefik talks HTTP to the pod on port 80/8080. The
  Java app needed no change.
- **The redirect:** the `web` route answers every plain-HTTP request with `301` +
  `Location: https://...:8443/...`. The port is `8443` because that's the **laptop** port mapped to
  the node's 443. In a real cluster it would be 443 and could be left out.
- **The priority trap:** without `priority: 1000`, `hello-java.localhost` on `web` would still be
  served by the Ingress from Step 5 (its rule ``Host(...) && PathPrefix(`/`)`` is longer and wins
  by default), so you'd get `200` over plain HTTP and no redirect. Verified: without the priority
  line the response was `HTTP/1.1 200 OK` with no `Location`. Alternatives: remove `hello-java`
  from `ingress-host.yaml`, or put the redirect on the whole `web` entrypoint in the Helm values
  (`ports.web.redirections.entryPoint.to: websecure`).
- **Never commit** the `-key.pem` file or `rootCA-key.pem` (in `mkcert -CAROOT`). Anyone with the
  CA key can make certificates your machine trusts for **any** site.
