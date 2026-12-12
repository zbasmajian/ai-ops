# Day 6 tutorial: Services, DNS and NetworkPolicy

## Purpose

Understand how pods find and talk to each other (Services and DNS), and how to restrict that with NetworkPolicy. By default every pod can reach every other pod; a "default deny" network is a basic security control that auditors and security teams expect.

**By the end of this day you can:**

- use Service names and cluster DNS, and read endpoints
- create a cluster whose network plugin (Calico) enforces NetworkPolicy
- apply default deny, then allow exactly the paths you need, including egress
- prove what is and isn't allowed with traffic tests and tcpdump

A step-by-step walkthrough you can do from zero. Every file is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 + Git Bash, kind v0.33.0 (kindnetd
v20260820), Kubernetes v1.37.0. Every call, policy state, DNS lookup, scale-out and packet capture
below was run on the `ai-ops-training` cluster, and the outputs are real. My first pass (in
`netpol.md` and friends) used Calico and gave the same results. Pod names and IPs will differ.

**Time:** about 2.5 hours. **Cost:** nothing.

> **News since the course was written:** the lesson says kind's default network plugin (kindnet)
> does **not** enforce NetworkPolicy, so it recreates the cluster with Calico. On kind v0.33
> **kindnet does enforce it**: default-deny, allow rules and egress rules all behaved exactly like
> Calico in my test (Steps 6–8). You can do today on your existing cluster. The Calico path is
> still in Step 1 if you want it.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A cluster that enforces NetworkPolicy](#step-1-a-cluster-that-enforces-networkpolicy)
  - [Step 2. Build and load the API images](#step-2-build-and-load-the-api-images)
  - [Step 3. Deploy a backend and a frontend](#step-3-deploy-a-backend-and-a-frontend)
  - [Step 4. Call one pod from another](#step-4-call-one-pod-from-another)
  - [Step 5. DNS names and endpoints](#step-5-dns-names-and-endpoints)
  - [Step 6. Default deny](#step-6-default-deny)
  - [Step 7. Allow exactly one path](#step-7-allow-exactly-one-path)
  - [Step 8. Egress: limit what a pod can call](#step-8-egress)
  - [Step 9. Prove it with tcpdump](#step-9-prove-it-with-tcpdump)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Days 1–4 done (cluster, `kind load`, the Java app from Day 4).
- Git Bash from the repo root, and once per terminal:
  ```bash
  export MSYS_NO_PATHCONV=1     # keep /etc/resolv.conf etc. as Linux paths in kubectl exec
  ```
  With it set, give kubectl **relative** paths for your files (`day-06-.../x.yaml`), not
  `/c/Workspace/...`: kubectl is a Windows program and doesn't understand `/c/...` without the
  conversion.
- The kind cluster must publish NodePort **30090** to your laptop (the course configs all do:
  `docker ps` shows `0.0.0.0:30090->30090/tcp`).

---

# Part B: The ideas

## B1. The network model in four sentences

1. Every pod gets its **own IP** (`10.244.0.62`), and every pod can reach every other pod's IP
   directly, across namespaces and nodes, with no NAT.
2. Pod IPs change whenever a pod is replaced, so you never use them. You use a **Service**: a stable
   virtual IP (ClusterIP, `10.96.163.123`) plus a DNS name, which load-balances to the current pods
   matching its selector.
3. **Cluster DNS** (CoreDNS) gives every Service a name: `java-api.backend.svc.cluster.local`.
4. By default **everything may talk to everything**. A **NetworkPolicy** is a firewall rule,
   written as labels, that turns this into deny-by-default for the pods it selects.

## B2. Today's setup

```
 laptop  curl localhost:30090/relay
   │  (kind maps laptop 30090 → node 30090; NodePort Service)
   ▼
 ns frontend                              ns backend                       ns intruder
 ┌─────────────────────────┐   HTTP      ┌──────────────────────────┐     ┌─────────────┐
 │ python-api (app=python-api)──/hello──▶│ java-api (app=java-api)  │◀ ✗ ─│ netshoot    │
 │   /relay calls JAVA_API_URL           │   Service java-api:80→8080│     │ (attacker)  │
 │ netshoot (toolbox)       │            └──────────────────────────┘     └─────────────┘
 └─────────────────────────┘
```

Goal by the end: only `python-api` may call `java-api`, on port 8080. Everyone else is blocked, and
`python-api` itself may only call `java-api` and DNS.

## B3. Three kinds of Service

| Type | Reachable from | Example today |
|---|---|---|
| `ClusterIP` (default) | inside the cluster only | `java-api` |
| `NodePort` | also from outside, on every node's IP, port 30000–32767 | `python-api` on 30090 |
| `LoadBalancer` | an external load balancer (cloud) | not on kind (Day 7 uses an ingress controller instead) |

---

# Part C: The walkthrough

## Step 1. A cluster that enforces NetworkPolicy

A NetworkPolicy is only an object in the API. Nothing happens unless the cluster's **CNI** (the
network plugin that wires up pod networking) implements it. A CNI that doesn't will accept your
policies and silently ignore them.

**Option 1 (recommended): keep your cluster.** kind v0.33's kindnet enforces NetworkPolicy. Check
your versions:

```bash
kind version                                                         # v0.33.0 here
kubectl -n kube-system get pods -l app=kindnet -o jsonpath='{.items[0].spec.containers[0].image}'
#  docker.io/kindest/kindnetd:v20260820-69b56db7
```

Then verify it in Step 6: if default-deny turns `200` into `000`, enforcement works.

**Option 2 (the lesson's path): recreate with Calico.** File
`day-03-kind-kubernetes/k8s/kind-config-calico.yaml` is the Day 3 config plus:

```yaml
networking:
  disableDefaultCNI: true          # don't install kindnet
  podSubnet: 192.168.0.0/16        # Calico's default pod range
```

```bash
./tools/kind destroy                                    # ⚠️ deletes the current cluster
export SHARED_DIR="$(cygpath -m "$HOME")/kind-shared"
sed "s|__SHARED_DIR__|$SHARED_DIR|" day-03-kind-kubernetes/k8s/kind-config-calico.yaml > ~/heyjob-labs/day06/kind-config.local.yaml
kind create cluster --config ~/heyjob-labs/day06/kind-config.local.yaml
kubectl get nodes                                       # NotReady: no CNI yet, so no pod networking
kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/v3.29.1/manifests/calico.yaml
kubectl -n kube-system rollout status ds/calico-node --timeout=300s
kubectl get nodes                                       # Ready
```

`NotReady` until a CNI exists is expected: the kubelet refuses to call the node ready without pod
networking.

## Step 2. Build and load the API images

Today the hello apps are **REST APIs** (long-running HTTP servers), version `1.1`:

```bash
docker build -f day-02-docker-basics/python-hello/Dockerfile.app -t hello-py-app:1.1 day-02-docker-basics/python-hello
docker build -t hello-java-app:1.1 day-04-data-services-and-appwrite/java-app
kind load docker-image hello-py-app:1.1 hello-java-app:1.1 --name ai-ops-training
```

The Python API (`day-02-docker-basics/python-hello/api.py`, Flask under gunicorn on 8080) has
`/hello?name=`, `/healthz`, and the one that matters today:

```python
@app.get("/relay")
def relay():
    url = os.environ.get("JAVA_API_URL", "http://java-api").rstrip("/")
    # calls  {url}/hello?name=from-python  with a 3 s timeout
    # returns {"java": <Java's answer>, "python": <this pod's name>}, or {"error": ..., "target": url}
```

So `/relay` is a pod-to-pod call: frontend → backend.

## Step 3. Deploy a backend and a frontend

File: `day-06-networking-and-network-policy/net/00-namespaces.yaml`: three namespaces,
`frontend`, `backend`, `intruder`.

File: `day-06-networking-and-network-policy/net/java-api.yaml`

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: java-api
  namespace: backend
  labels: {app: java-api}
spec:
  replicas: 1
  selector: {matchLabels: {app: java-api}}
  template:
    metadata:
      labels: {app: java-api}            # ← the label every NetworkPolicy below matches on
    spec:
      containers:
        - name: java-api
          image: hello-java-app:1.1
          imagePullPolicy: IfNotPresent
          command: ["java", "-cp", "/app/app.jar", "com.example.Api"]
          ports: [{containerPort: 8080}]
          readinessProbe:                # only Ready pods are added to the Service
            httpGet: {path: /healthz, port: 8080}
            initialDelaySeconds: 3
            periodSeconds: 5
---
apiVersion: v1
kind: Service
metadata:
  name: java-api
  namespace: backend
spec:
  selector: {app: java-api}              # which pods receive traffic
  ports:
    - port: 80                           # clients call java-api.backend:80 ...
      targetPort: 8080                   # ... and land on the pod's 8080
```

File: `day-06-networking-and-network-policy/net/python-api.yaml` is the same shape, plus:

```yaml
          env:
            - name: JAVA_API_URL
              value: http://java-api.backend   # Service "java-api" in namespace "backend", port 80
---
kind: Service
spec:
  type: NodePort                         # also open on the node itself
  ports:
    - port: 80
      targetPort: 8080
      nodePort: 30090                    # fixed, so kind's port mapping reaches it from the laptop
```

```bash
N=day-06-networking-and-network-policy/net
kubectl apply -f $N/00-namespaces.yaml -f $N/java-api.yaml -f $N/python-api.yaml
kubectl -n backend rollout status deploy/java-api
kubectl -n frontend rollout status deploy/python-api
kubectl get pods,svc -n backend
#  pod/java-api-748cf8f849-qjhgh   1/1   Running
#  service/java-api   ClusterIP   10.96.163.123   <none>   80/TCP
kubectl get pods,svc -n frontend
#  service/python-api   NodePort   10.96.163.20   <none>   80:30090/TCP      ← port:nodePort

curl -s "localhost:30090/hello?name=Ada"
#  {"message":"Hello, Ada!","pod":"python-api-d4fb4689-t7cw2","served_by":"python"}
curl -s localhost:30090/relay
#  {"java":{"message":"Hello, from-python!","pod":"java-api-748cf8f849-qjhgh","served_by":"java"},
#   "python":"python-api-d4fb4689-t7cw2"}                ← laptop → python pod → java pod
```

Quote URLs with `?` in them: in bash, `?` is a filename wildcard.

## Step 4. Call one pod from another

`netshoot` is a toolbox image (curl, dig, nslookup, tcpdump, ...). File:
`day-06-networking-and-network-policy/net/netshoot.yaml` has no namespace, so you choose one
with `-n`:

```bash
kubectl apply -n frontend -f $N/netshoot.yaml
kubectl apply -n intruder -f $N/netshoot.yaml
kubectl -n intruder wait --for=condition=Ready pod/netshoot --timeout=120s

kubectl -n frontend exec netshoot -- curl -s http://java-api.backend/hello
#  {"message":"Hello, world!","pod":"java-api-...","served_by":"java"}
kubectl -n intruder exec netshoot -- curl -s -m 3 -o /dev/null -w "%{http_code}\n" http://java-api.backend/hello
#  200            ← the "attacker" namespace reaches the backend too. That's the default.
```

| curl flag | Meaning |
|---|---|
| `-s` | silent (no progress bar) |
| `-m 3` | give up after 3 s total |
| `-o /dev/null` | throw away the body |
| `-w "%{http_code}\n"` | print only the status code. `000` = no HTTP response at all (timeout, refused) |

## Step 5. DNS names and endpoints

Every pod's `/etc/resolv.conf` points at CoreDNS and has a **search list** that starts with its own
namespace:

```bash
kubectl -n frontend exec netshoot -- cat /etc/resolv.conf
#  search frontend.svc.cluster.local svc.cluster.local cluster.local
#  nameserver 10.96.0.10            ← the CoreDNS Service
#  options ndots:5
```

A short name gets these suffixes tried in order. So:

| Name | From `backend` | From `frontend`/`intruder` | Why |
|---|---|---|---|
| `java-api` | ✅ 10.96.163.123 | ❌ NXDOMAIN | becomes `java-api.frontend.svc.cluster.local`: no such Service |
| `java-api.backend` | ✅ | ✅ | becomes `java-api.backend.svc.cluster.local` |
| `java-api.backend.svc.cluster.local` | ✅ | ✅ | the full name (FQDN) |

```bash
kubectl -n frontend exec netshoot -- dig +search +short java-api.backend           # 10.96.163.123
kubectl -n frontend exec netshoot -- dig +search +short java-api                   # (empty = NXDOMAIN)
kubectl -n frontend exec netshoot -- nslookup java-api.backend                     # nslookup uses the search list by default
```

> ⚠️ **`dig` ignores the search list unless you add `+search`.** Plain `dig java-api.backend`
> asks for the literal name `java-api.backend.`, which doesn't exist, and you'll wrongly conclude
> the short forms are broken. `nslookup` (and every normal program) applies the search list.

**Endpoints**: the Service's current list of Ready pod IPs. Scale out and watch it grow:

```bash
kubectl -n backend scale deploy/java-api --replicas=3
kubectl -n backend get endpointslices -l kubernetes.io/service-name=java-api \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]} {.targetRef.name}{"\n"}{end}'
#  10.244.0.62 java-api-748cf8f849-qjhgh
#  10.244.0.66 java-api-748cf8f849-xsq85
#  10.244.0.67 java-api-748cf8f849-c7x94
kubectl -n backend get endpoints java-api          # older API, still works:
#  Warning: v1 Endpoints is deprecated in v1.33+; use discovery.k8s.io/v1 EndpointSlice
#  java-api   10.244.0.62:8080,10.244.0.66:8080,10.244.0.67:8080

for i in $(seq 1 12); do curl -s localhost:30090/relay | sed -E 's/.*"pod":"(java-api-[^"]+)".*/\1/'; echo; done | sort | uniq -c
#   5 java-api-748cf8f849-c7x94
#   1 java-api-748cf8f849-qjhgh
#   6 java-api-748cf8f849-xsq85
kubectl -n backend scale deploy/java-api --replicas=1
```

kube-proxy picks a backend **at random per connection**, so the spread is uneven over 12 calls.
It evens out over many. (`sed -E 's/.*"pod":"([^"]+)".*/\1/'` cuts the pod name out of the JSON.)

## Step 6. Default deny

File: `day-06-networking-and-network-policy/net/netpol-default-deny-backend.yaml`

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: backend
spec:
  podSelector: {}           # {} = EVERY pod in this namespace
  policyTypes:
    - Ingress               # this policy is about incoming traffic ...
                            # ... and there's no "ingress:" list, so NOTHING is allowed in
```

The rule that makes NetworkPolicy work: **a pod selected by at least one Ingress policy accepts
only what some policy explicitly allows.** Pods selected by none accept everything.

A probe to run after each change:

```bash
probe() {
  echo "frontend netshoot -> $(kubectl -n frontend exec netshoot -- curl -s -m 4 -o /dev/null -w '%{http_code}' http://java-api.backend/hello)"
  echo "intruder netshoot -> $(kubectl -n intruder exec netshoot -- curl -s -m 4 -o /dev/null -w '%{http_code}' http://java-api.backend/hello)"
  echo "/relay -> $(curl -s -m 8 localhost:30090/relay | cut -c1-90)"
}
probe
#  frontend netshoot -> 200
#  intruder netshoot -> 200
#  /relay -> {"java":{"message":"Hello, from-python!",...
kubectl apply -f $N/netpol-default-deny-backend.yaml
probe
#  command terminated with exit code 28                 ← curl's "timed out"
#  frontend netshoot -> 000
#  intruder netshoot -> 000
#  /relay -> {"error":"HTTPConnectionPool(host='java-api.backend', port=80): Max retries exceeded ...
```

Blocked = **`000` after a timeout**, not a `403`. The policy **drops** packets silently; the client
waits until it gives up. Also note the `/relay` error names `java-api.backend`: DNS still worked
(CoreDNS is in `kube-system`, not affected), only the connection was blocked.

## Step 7. Allow exactly one path

File: `day-06-networking-and-network-policy/net/netpol-allow-python-to-java.yaml`

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-python-api-to-java-api
  namespace: backend
spec:
  podSelector:
    matchLabels: {app: java-api}                 # protects the java-api pods
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:                     # ONE list item with BOTH selectors = AND:
            matchLabels:                         #   a pod in namespace "frontend"
              kubernetes.io/metadata.name: frontend
          podSelector:                           #   AND labelled app=python-api
            matchLabels: {app: python-api}
      ports:
        - protocol: TCP
          port: 8080                             # the POD's port (not the Service's 80)
```

```bash
kubectl apply -f $N/netpol-allow-python-to-java.yaml
probe
#  frontend netshoot -> 000          ← right namespace, wrong label (app=netshoot)
#  intruder netshoot -> 000          ← wrong namespace
#  /relay -> {"java":{"message":"Hello, from-python!",...      ← the one allowed path
```

Policies **add up**: the deny selects all pods and allows nothing; this one selects `java-api` and
allows one source. The union is "only python-api, only 8080".

**The YAML trap that matters most:**

```yaml
# AND (what we want): one item, two selectors
- from:
    - namespaceSelector: {...frontend}
      podSelector: {app: python-api}

# OR (very different!): two items, note the second "-"
- from:
    - namespaceSelector: {...frontend}     # ANY pod in frontend
    - podSelector: {app: python-api}       # OR a python-api pod in THIS namespace (backend)
```

One extra `-` turns "python-api in frontend" into "anything in frontend". With the OR version, the
frontend netshoot would get `200`.

`kubernetes.io/metadata.name` is a label Kubernetes puts on every namespace automatically, with its
name as the value. That's what makes "select namespace by name" possible.

**Port 8080, not 80:** the policy sees packets after the Service's address translation (ClusterIP:80
→ pod:8080 happens at the sender's node), so it filters on the pod's real port.

## Step 8. Egress

Ingress protects the backend. **Egress** limits what a pod can call out to: if `python-api` were
compromised, it shouldn't be able to reach the internet or other services.

My policy: [`net/netpol-egress-frontend.yaml`](net/netpol-egress-frontend.yaml)

```yaml
spec:
  podSelector:
    matchLabels: {app: python-api}
  policyTypes: [Egress]
  egress:
    - to:                                            # 1. DNS, or "java-api.backend" can't be resolved
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: kube-system}
      ports:
        - {protocol: UDP, port: 53}
        - {protocol: TCP, port: 53}                  # large answers fall back to TCP
    - to:                                            # 2. the backend, on the pod port
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: backend}
      ports:
        - {protocol: TCP, port: 8080}
```

The python image has no curl, so test outbound HTTPS with Python itself:

```bash
PY=$(kubectl get pod -n frontend -l app=python-api -o jsonpath='{.items[0].metadata.name}')
EXT='import urllib.request,ssl
try:
    r=urllib.request.urlopen("https://example.com", timeout=6, context=ssl._create_unverified_context()); print("example.com ->", r.status)
except Exception as e: print("example.com -> BLOCKED:", type(e).__name__, str(e)[:60])'

kubectl -n frontend exec $PY -- python3 -c "$EXT"      # example.com -> 200
kubectl apply -f ~/heyjob-labs/day06/net/netpol-egress-frontend.yaml
curl -s localhost:30090/relay                           # still works: DNS + backend:8080 allowed
kubectl -n frontend exec $PY -- python3 -c "$EXT"      # example.com -> BLOCKED: URLError <urlopen error timed out>
```

Forget rule 1 and `/relay` breaks with a **name resolution** error, not a connection error. That's
the most common egress mistake.

## Step 9. Prove it with tcpdump

Where is a blocked packet dropped? Capture on the Java pod itself. An **ephemeral container**
(`kubectl debug`) joins a running pod's network namespace with your toolbox image, without
restarting the pod:

```bash
JAVA=$(kubectl get pod -n backend -l app=java-api -o jsonpath='{.items[0].metadata.name}')
kubectl debug -n backend $JAVA -q --container=cap --image=nicolaka/netshoot \
  -- timeout 25 tcpdump -i any -nn -l tcp port 8080 &          # capture for 25 s, in the background
sleep 10
curl -s localhost:30090/relay > /dev/null                      # allowed
kubectl -n intruder exec netshoot -- curl -s -m 3 -o /dev/null http://java-api.backend/hello   # blocked (x2)
sleep 15
kubectl logs -n backend $JAVA -c cap                           # read what tcpdump printed
```

| tcpdump flag | Meaning |
|---|---|
| `-i any` | all interfaces |
| `-nn` | don't resolve names or port numbers (faster, exact) |
| `-l` | line-buffered, so each packet is written immediately |
| `tcp port 8080` | filter: only the app's traffic |

The allowed call, a complete TCP conversation:

```
10:21:37.049121 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [S], ...            ← SYN from python-api
10:21:37.049152 eth0  Out IP 10.244.0.62.8080 > 10.244.0.63.55048: Flags [S.], ...           ← SYN-ACK
10:21:37.049211 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [.], ack 1, ...     ← ACK: connected
10:21:37.050301 eth0  In  IP ... length 169: HTTP: GET /hello?name=from-python HTTP/1.1
10:21:37.054114 eth0  Out IP ... length 108: HTTP: HTTP/1.1 200 OK
10:21:37.055837 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [F.], ...          ← FIN: clean close
```

Count by source:

```bash
kubectl logs -n backend $JAVA -c cap | grep -c '10.244.0.63\.'     # python-api:  12
kubectl logs -n backend $JAVA -c cap | grep -c '10.244.0.64\.'     # intruder:     0
```

**Zero** packets from the intruder, not even one SYN. The drop happens on the node, before the
packet enters the pod's network namespace. From the pod's point of view the blocked connection
never happened. (`10.244.0.1` packets, which I filtered out, are the kubelet's readiness probes.)

---

# Part D: Clean up

```bash
kubectl delete ns frontend backend intruder      # everything from today, policies included
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| default-deny applied but intruder still gets `200` | the CNI doesn't enforce NetworkPolicy (old kindnet, flannel) | check versions (Step 1); use Calico |
| `curl localhost:30090` → connection refused | NodePort not published by kind | `docker ps` must show `30090->30090`; recreate the cluster with a config that maps it |
| `/relay` → `{"error": ... Name or service not known}` | DNS blocked by an egress policy, or wrong `JAVA_API_URL` | allow UDP/TCP 53 to `kube-system` |
| `/relay` → `... timed out` | a NetworkPolicy drops the connection | `kubectl get netpol -A`; check labels with `kubectl get pods --show-labels` |
| allow rule lets in more than expected | OR instead of AND: two `-` items in `from:` | one item containing both selectors |
| allow rule with `port: 80` doesn't work | policies see the pod port | use `targetPort` (8080) |
| `dig java-api.backend` → NXDOMAIN, although the app works | dig skips the search list | `dig +search ...` or `nslookup` |
| `java-api` (short name) fails from another namespace | the search list starts with the caller's namespace | use `java-api.backend` |
| `kubectl apply -f /c/Workspace/...`: path does not exist | `MSYS_NO_PATHCONV=1` stops Git Bash converting `/c/...` for kubectl.exe | use relative paths, or `C:/Workspace/...` |
| `kubectl exec ... cat /etc/resolv.conf` → `C:/Program Files/Git/etc/resolv.conf` | Git Bash path conversion | `export MSYS_NO_PATHCONV=1` |
| `Warning: v1 Endpoints is deprecated` | Kubernetes ≥ 1.33 | `kubectl get endpointslices -l kubernetes.io/service-name=NAME` |
| `kubectl debug` capture prints nothing with `attach` | non-TTY attach doesn't stream | name the container (`--container=cap`) and `kubectl logs -c cap` |

---

# Part F: Cheat sheet

```bash
# Services & DNS
kubectl get svc -A
kubectl get endpointslices -n NS -l kubernetes.io/service-name=SVC
kubectl -n NS exec netshoot -- nslookup SVC.OTHERNS
kubectl -n NS exec netshoot -- dig +search +short SVC.OTHERNS
kubectl -n NS exec netshoot -- curl -s -m 3 -o /dev/null -w '%{http_code}\n' http://SVC.OTHERNS/path

# NetworkPolicy
kubectl get netpol -A
kubectl describe netpol NAME -n NS               # shows what it allows, in words
kubectl get pods -n NS --show-labels             # policies match labels: check them

# Packet capture on a running pod
kubectl debug -n NS POD -q --container=cap --image=nicolaka/netshoot -- timeout 20 tcpdump -i any -nn -l tcp port 8080
kubectl logs -n NS POD -c cap

# Patterns
#   default deny:   podSelector: {}  policyTypes: [Ingress]   (no ingress list)
#   AND:            - from: [ {namespaceSelector: ..., podSelector: ...} ]
#   OR:             - from: [ {namespaceSelector: ...}, {podSelector: ...} ]
#   egress:         always allow DNS (UDP+TCP 53 to kube-system)
```
