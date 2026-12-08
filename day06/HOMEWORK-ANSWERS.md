# Day 6 homework: answers, in detail

Assignments: `day-06-networking-and-network-policy/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day06/`. Run every command
from the repo root in Git Bash, with `export MSYS_NO_PATHCONV=1` and **relative** paths for
`kubectl -f`.

Before you start (tutorial Steps 1–4): images `hello-py-app:1.1` / `hello-java-app:1.1` loaded,
namespaces + both APIs deployed, a `netshoot` pod in `frontend` and in `intruder`. Shortcut:

```bash
N=day-06-networking-and-network-policy/net
probe() {
  echo "frontend netshoot -> $(kubectl -n frontend exec netshoot -- curl -s -m 4 -o /dev/null -w '%{http_code}' http://java-api.backend/hello)"
  echo "intruder netshoot -> $(kubectl -n intruder exec netshoot -- curl -s -m 4 -o /dev/null -w '%{http_code}' http://java-api.backend/hello)"
  echo "/relay -> $(curl -s -m 8 localhost:30090/relay | cut -c1-90)"
}
```

All four deliverables exist in this folder from my first pass (on a **Calico** cluster). I re-ran
every exercise on 2026-12-08 on the current **kindnet** cluster (kind v0.33): same results.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Works, blocked, re-allowed | `netpol.md` | ✅ |
| 2 | Lock down egress too | `net/netpol-egress-frontend.yaml` + output | ✅ `egress.md` |
| 3 | Prove it from the packet level | `traffic.md` | ✅ |
| 4 | Names and endpoints | (notes) | ✅ `names.md` |

One correction to my notes: `netpol.md` says "kindnet does *not* enforce NetworkPolicy". That was
the course's premise and true for older kind. On kind v0.33 (kindnetd v20260820) it does; see
Exercise 1's proof below.

---

## Exercise 1: A call that works, is blocked, and is re-allowed

> Record three states with commands and output: (1) intruder → 200; (2) after default-deny → 000;
> (3) after the allow policy, `/relay` works and intruder is still blocked.

### Solution

```bash
probe                                                   # state 1: no policies
kubectl apply -f $N/netpol-default-deny-backend.yaml
probe                                                   # state 2
kubectl apply -f $N/netpol-allow-python-to-java.yaml
probe                                                   # state 3
kubectl get netpol -n backend
```

### Proof (re-run on kindnet, 2026-12-08)

```
## state 1
frontend netshoot -> 200
intruder netshoot -> 200
/relay -> {"java":{"message":"Hello, from-python!","pod":"java-api-748cf8f849-qjhgh","served_by":"java"},...

networkpolicy.networking.k8s.io/default-deny-ingress created
## state 2
command terminated with exit code 28
frontend netshoot -> 000
command terminated with exit code 28
intruder netshoot -> 000
/relay -> {"error":"HTTPConnectionPool(host='java-api.backend', port=80): Max retries exceeded with url: /hello?name=fro...

networkpolicy.networking.k8s.io/allow-python-api-to-java-api created
## state 3
frontend netshoot -> 000
intruder netshoot -> 000
/relay -> {"java":{"message":"Hello, from-python!","pod":"java-api-748cf8f849-qjhgh","served_by":"java"},...
```

My Calico run (`netpol.md`) has the identical scorecard:

| State | Policies in `backend` | `/relay` | frontend netshoot | intruder netshoot |
|---|---|:---:|:---:|:---:|
| 1. baseline | none | 200 | 200 | 200 |
| 2. default-deny | `default-deny-ingress` | timeout | 000 | 000 |
| 3. + allow | `+ allow-python-api-to-java-api` | **200** | **000** | **000** |

### Things to notice

- **Exit code 28** is curl's "operation timed out": the packets were dropped, not refused. A
  `403` would mean an application said no; `000` + 28 means the network said nothing.
- In state 2 the `/relay` error contains `host='java-api.backend'`: name resolution still worked.
  DNS and connectivity are separate.
- In state 3 the **frontend** netshoot stays blocked although it's in the allowed namespace: the
  rule is "namespace frontend **AND** label `app=python-api`" (one `from` item with both
  selectors). With two separate `-` items it would be OR, and the netshoot would get 200.

---

## Exercise 2: Lock down egress too

> Write `netpol-egress-frontend.yaml`: in `frontend`, select `app=python-api`, allow egress only to
> `backend` pods on TCP 8080 **and DNS** (UDP/TCP 53 to `kube-system`); show `/relay` still works but
> `curl https://example.com` from the python pod fails.

### Solution: [`net/netpol-egress-frontend.yaml`](net/netpol-egress-frontend.yaml)

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: egress-python-api
  namespace: frontend
spec:
  podSelector:
    matchLabels:
      app: python-api
  policyTypes:
    - Egress
  egress:
    - to:                                   # 1. DNS (CoreDNS lives in kube-system)
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    - to:                                   # 2. backend pods on the POD port
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: backend
      ports:
        - protocol: TCP
          port: 8080
```

The python image has no `curl`, so the "curl example.com" test is done with Python's `urllib`:

```bash
PY=$(kubectl get pod -n frontend -l app=python-api -o jsonpath='{.items[0].metadata.name}')
EXT='import urllib.request,ssl
try:
    r=urllib.request.urlopen("https://example.com", timeout=6, context=ssl._create_unverified_context()); print("example.com ->", r.status)
except Exception as e: print("example.com -> BLOCKED:", type(e).__name__, str(e)[:60])'
kubectl -n frontend exec $PY -- python3 -c "$EXT"
kubectl apply -f heyjobs-labs/day06/net/netpol-egress-frontend.yaml
curl -s localhost:30090/relay
kubectl -n frontend exec $PY -- python3 -c "$EXT"
```

(Or use the netshoot: give it the label `app=python-api` temporarily,
`kubectl -n frontend label pod netshoot app=python-api --overwrite`, and `curl` from there. Then the
same policy applies to it.)

### Proof (re-run on kindnet)

```
## before
example.com -> 200
networkpolicy.networking.k8s.io/egress-python-api created
## after
{"java":{"message":"Hello, from-python!","pod":"java-api-748cf8f849-qjhgh","served_by":"ja...     ← /relay OK
example.com -> BLOCKED: URLError <urlopen error timed out>
```

### Things to notice

- **Why 8080, not 80:** python calls the Service on port 80, but the destination is rewritten to the
  pod's 8080 (kube-proxy's DNAT) before the policy is evaluated. Egress and ingress rules always
  name the **pod** port.
- **Why DNS must be listed:** once an egress policy selects a pod, *everything* outbound is denied
  except the listed rules, and a DNS query is outbound traffic too. Without rule 1, `/relay` fails
  with a resolution error, not a timeout.
- A tighter version adds `podSelector: {matchLabels: {app: java-api}}` next to the backend
  `namespaceSelector` (AND), and `podSelector: {matchLabels: {k8s-app: kube-dns}}` next to the
  kube-system one, so the pod can reach exactly CoreDNS and exactly java-api.

---

## Exercise 3: Prove it from the packet level

> With `tcpdump` in an ephemeral container on the Java pod, capture a successful and a blocked call
> (the blocked packets never arrive). Save 10–15 lines of each in `traffic.md` and explain.

### Solution

```bash
JAVA=$(kubectl get pod -n backend -l app=java-api -o jsonpath='{.items[0].metadata.name}')
kubectl debug -n backend $JAVA -q --container=cap --image=nicolaka/netshoot \
  -- timeout 25 tcpdump -i any -nn -l tcp port 8080 &
sleep 10
curl -s localhost:30090/relay > /dev/null                                                     # allowed
for i in 1 2; do kubectl -n intruder exec netshoot -- curl -s -m 3 -o /dev/null http://java-api.backend/hello; done   # blocked
sleep 15
PYIP=$(kubectl -n frontend get pod -l app=python-api -o jsonpath='{.items[0].status.podIP}')
INIP=$(kubectl -n intruder get pod netshoot -o jsonpath='{.status.podIP}')
kubectl logs -n backend $JAVA -c cap | grep "$PYIP\." | head -15
echo "from python: $(kubectl logs -n backend $JAVA -c cap | grep -c "$PYIP\.")  from intruder: $(kubectl logs -n backend $JAVA -c cap | grep -c "$INIP\.")"
```

Each `kubectl debug` adds a **new** ephemeral container (they can't be removed until the pod is
replaced), so use a new `--container` name each time (`cap2`, `cap3` ...).

### Proof (re-run on kindnet; python 10.244.0.63, intruder 10.244.0.64, java 10.244.0.62)

```
10:21:37.049121 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [S], seq 3566477016, ...
10:21:37.049152 eth0  Out IP 10.244.0.62.8080 > 10.244.0.63.55048: Flags [S.], seq 4156429732, ack 3566477017, ...
10:21:37.049211 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [.], ack 1, ...
10:21:37.050301 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [P.], seq 1:170, ... length 169: HTTP: GET /hello?name=from-python HTTP/1.1
10:21:37.050346 eth0  Out IP 10.244.0.62.8080 > 10.244.0.63.55048: Flags [.], ack 170, ...
10:21:37.054114 eth0  Out IP 10.244.0.62.8080 > 10.244.0.63.55048: Flags [P.], seq 1:109, ... length 108: HTTP: HTTP/1.1 200 OK
10:21:37.054219 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [.], ack 109, ...
10:21:37.055283 eth0  Out IP 10.244.0.62.8080 > 10.244.0.63.55048: Flags [P.], seq 109:195, ... length 86: HTTP
10:21:37.055399 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [.], ack 195, ...
10:21:37.055837 eth0  In  IP 10.244.0.63.55048 > 10.244.0.62.8080: Flags [F.], seq 170, ack 195, ...

from python: 12  from intruder: 0
```

For the **blocked** call there are no lines to save: that's the result. Show it the way my
`traffic.md` does, with the counts (`grep -c` → 0) and the intruder's `000` / exit 28 at the same
time.

### Explanation: model answer

The allowed call shows a complete TCP conversation on the Java pod's `eth0`: SYN, SYN-ACK, ACK, the
HTTP request, `200 OK`, FIN. The intruder's call produced **no packets at all** on the pod's
interface, not even a SYN: the CNI (Calico in my first pass, kindnet now) evaluates the policy on
the node, on the host side of the pod's virtual ethernet pair, and drops the packet there. It never
enters the pod's network namespace, so a capture inside the pod can't see it, and because it's a
silent drop (no RST, no ICMP) the intruder's curl just waits until its 3-second timeout.

---

## Exercise 4: Names and endpoints

> List the three DNS name forms for `java-api` and show with `nslookup` and `curl` which work from
> which namespaces. Scale `java-api` to 3 and show three endpoint IPs and that repeated `/relay`
> calls hit different pods.

### Solution

```bash
kubectl apply -n backend -f $N/netshoot.yaml             # a toolbox in backend too
for ns in backend frontend intruder; do
  for n in java-api java-api.backend java-api.backend.svc.cluster.local; do
    r=$(kubectl -n $ns exec netshoot -- dig +search +short +timeout=3 $n | tail -1)
    echo "$ns: $n -> ${r:-NXDOMAIN}"
  done
done
kubectl -n frontend exec netshoot -- cat /etc/resolv.conf

kubectl -n backend scale deploy/java-api --replicas=3
kubectl -n backend rollout status deploy/java-api
kubectl -n backend get endpointslices -l kubernetes.io/service-name=java-api \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]} {.targetRef.name}{"\n"}{end}'
for i in $(seq 1 12); do curl -s localhost:30090/relay | sed -E 's/.*"pod":"(java-api-[^"]+)".*/\1/'; echo; done | sort | uniq -c
```

### Proof (re-run on kindnet)

```
backend:  java-api                             -> 10.96.163.123
backend:  java-api.backend                     -> 10.96.163.123
backend:  java-api.backend.svc.cluster.local   -> 10.96.163.123
frontend: java-api                             -> NXDOMAIN
frontend: java-api.backend                     -> 10.96.163.123
frontend: java-api.backend.svc.cluster.local   -> 10.96.163.123
intruder: java-api                             -> NXDOMAIN
intruder: java-api.backend                     -> 10.96.163.123
intruder: java-api.backend.svc.cluster.local   -> 10.96.163.123

search frontend.svc.cluster.local svc.cluster.local cluster.local
nameserver 10.96.0.10

10.244.0.62 java-api-748cf8f849-qjhgh
10.244.0.66 java-api-748cf8f849-xsq85
10.244.0.67 java-api-748cf8f849-c7x94

   5 java-api-748cf8f849-c7x94
   1 java-api-748cf8f849-qjhgh
   6 java-api-748cf8f849-xsq85
```

My `names.md` (Calico run) has the same table and an 8-call spread of 2/2/4.

### Things to notice

- **The trap I hit on the re-run:** plain `dig java-api.backend` returns NXDOMAIN even from
  `frontend`. `dig` doesn't apply the search list unless you add `+search`; `nslookup`, curl and
  your apps do. Always test names with the tool your app's behaviour matches.
- **Resolution ≠ reachability:** from `intruder`, `java-api.backend` resolves (10.96.163.123) while
  the connection is blocked (000). DNS isn't affected by the backend's ingress policy.
- **`kubectl get endpoints` is deprecated** (Kubernetes ≥ 1.33 prints a warning). EndpointSlices
  are the replacement; `get endpoints` still works for now.
- The spread is uneven over 12 calls because kube-proxy picks a backend **at random** per new
  connection, not strictly round-robin.
- All three replicas were allowed by `allow-python-api-to-java-api` without changes: the policy
  matches the label `app=java-api`, and every replica has it. Policies follow labels, not IPs.
