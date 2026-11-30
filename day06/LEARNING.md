# LEARNING — Namespaces, Services & NetworkPolicy (Day 6)

A reference for Day 6: how pods find each other (Services + cluster DNS) and how to control who
may talk to whom (NetworkPolicy), on a **Calico**-enabled kind cluster. Companion to
`day05/LEARNING.md` (Jobs/CronJobs). Written for future me.

---

## 0. The cluster this needs — Calico, not kindnet

NetworkPolicy objects are **silently ignored** unless the CNI enforces them. kind's default
(**kindnet**) does **not**; **Calico** does. So Day 6 destroys and recreates the cluster without
the default CNI, then installs Calico:

```bash
./tools/kind destroy
# render the calico kind-config (disableDefaultCNI: true, podSubnet) with the real shared dir:
sed "s|__SHARED_DIR__|C:/Users/zbasm/kind-shared|" \
  day-03-kind-kubernetes/k8s/kind-config-calico.yaml > day-03-kind-kubernetes/k8s/kind-config.local.yaml
kind create cluster --config day-03-kind-kubernetes/k8s/kind-config.local.yaml --wait 180s
kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/v3.29.1/manifests/calico.yaml
kubectl wait --for=condition=Ready node --all --timeout=180s
```

- With `disableDefaultCNI: true` the node stays **NotReady** until Calico is installed — that's
  expected, not a failure. `kind create ... --wait` will "time out waiting for Ready" for the
  same reason; the cluster is fine, it just has no CNI yet.
- Recreating the cluster **wipes all state** (previous days' data, loaded images, etc.).

### kind create gotchas hit on Day 6
- **`$SHARED_DIR` was empty** in the plain shell, so the course's `sed "s|__SHARED_DIR__|$SHARED_DIR|"`
  substituted an empty path → broken config (and a stray literal `$SHARED_DIR` folder). Fix:
  substitute the real path (`C:/Users/zbasm/kind-shared`).
- **`wait-control-plane ... client rate limiter Wait would exceed context deadline`** on
  `kind create` = the API server didn't bootstrap in time. With adequate CPU/RAM/disk it's a
  **transient slow start** — a clean retry (after `kind delete cluster`) usually fixes it. Freed
  Docker build cache (`docker builder prune`) as housekeeping, but disk wasn't the cause.

---

## 1. Services + cluster DNS — how pods find each other

A **Service** gives a set of pods a stable name and ClusterIP; kube-proxy load-balances to the
pods' live IPs (its **Endpoints**). Cluster DNS publishes the name:

| DNS form | Works from |
|---|---|
| `java-api` | same namespace only |
| `java-api.backend` (`<svc>.<ns>`) | any namespace |
| `java-api.backend.svc.cluster.local` (FQDN) | any namespace |

The bare name only works in-namespace because `resolv.conf`'s search path appends the pod's own
namespace first. Cross-namespace config should use `<svc>.<ns>` (e.g. `JAVA_API_URL=http://java-api.backend`).

```bash
kubectl get endpoints <svc> -n <ns>        # the live pod IPs behind the Service
kubectl -n <ns> exec <pod> -- nslookup java-api.backend
kubectl scale deploy/<name> -n <ns> --replicas=3   # Endpoints grows to 3; Service round-robins
```

**Resolution ≠ reachability:** DNS is independent of NetworkPolicy. A name can resolve while the
connection is denied.

**Service port vs targetPort:** `java-api` Service is `port: 80 -> targetPort: 8080`. A client
hits the Service on 80; kube-proxy DNATs to the pod on **8080**. NetworkPolicy sees the
**post-DNAT** destination, so policy rules use **8080**, not 80.

---

## 2. NetworkPolicy — the in-cluster firewall

**Default is allow-all.** Nothing in app YAML grants pod-to-pod access; it works until a policy
removes it. NetworkPolicy is **deny-by-exception**: once *one* policy of a given `policyType`
selects a pod, that direction flips to "deny all except listed rules" for that pod.

A denied connection is **dropped silently** (no RST/ICMP) → the client times out. With
`curl -o /dev/null -w "%{http_code}"` you see **`000`** (and curl exit code 28), never a 403.

### Default-deny (ingress)
```yaml
kind: NetworkPolicy
spec:
  podSelector: {}          # {} = every pod in this namespace
  policyTypes: [Ingress]   # no `ingress:` block below = allow nothing inbound
```

### Narrow allow (ingress) — the #1 footgun is AND vs OR
```yaml
spec:
  podSelector: { matchLabels: { app: java-api } }   # which pods this protects
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: frontend } }
          podSelector:       { matchLabels: { app: python-api } }   # SAME list item = AND
      ports: [ { protocol: TCP, port: 8080 } ]
```
- `namespaceSelector` + `podSelector` under **one** `- from:` entry = **AND** (frontend ns *and*
  python-api pod). As **separate** list items they'd be **OR**. This is the classic mistake.
- Every namespace has the auto-label `kubernetes.io/metadata.name: <ns>` — handy for
  `namespaceSelector`.
- Scope allows to a **pod label + port**, not a whole namespace, for least privilege.

### Egress (lock down outbound) — always allow DNS
```yaml
spec:
  podSelector: { matchLabels: { app: python-api } }
  policyTypes: [Egress]
  egress:
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: kube-system } } } ]
      ports: [ { protocol: UDP, port: 53 }, { protocol: TCP, port: 53 } ]   # DNS or nothing resolves
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: backend } } } ]
      ports: [ { protocol: TCP, port: 8080 } ]                              # the only app path
```
Forget the DNS rule and name resolution breaks before any connection is attempted.

`Ingress` and `Egress` are independent; a full lockdown pairs a backend **ingress** allow with a
frontend **egress** allow.

```bash
kubectl get networkpolicy -n <ns>
kubectl apply -f <policy>.yaml
```

---

## 3. netshoot — the measuring instrument

A toolbox pod (`nicolaka/netshoot`, `sleep infinity`) with curl, dig/nslookup, tcpdump. Deploy
it into whichever namespace you want to test **from** — the vantage point is what matters,
because policy keys on source namespace/pod.

```bash
kubectl apply -n frontend -f net/netshoot.yaml
kubectl apply -n intruder -f net/netshoot.yaml
kubectl -n intruder exec netshoot -- curl -s -m 3 -o /dev/null -w "%{http_code}\n" http://java-api.backend/hello
```
The app pods (`python-api`, `java-api`) only run their own code — netshoot is how you run
arbitrary `curl`/`nslookup` from a given namespace. Note a policy scoped to `app=python-api`
will **not** let a netshoot (`app=netshoot`) through, even in the same namespace — good proof the
rule is pod-specific.

---

## 4. tcpdump via an ephemeral container (proving a drop)

An **ephemeral container** (`kubectl debug`) shares the target pod's network namespace, so
`tcpdump` inside it sees that pod's traffic. A NetworkPolicy drops denied packets at the
**veth/host boundary**, upstream of the pod — so denied traffic **never appears** in a capture
taken on the pod.

```bash
JAVA=$(kubectl get pod -n backend -l app=java-api -o jsonpath='{.items[0].metadata.name}')
kubectl debug -n backend $JAVA -q --container=cap --image=nicolaka/netshoot \
  -- timeout 15 tcpdump -i any -nn -l tcp port 8080
# ...generate allowed + blocked traffic during the window...
kubectl logs -n backend $JAVA -c cap          # READ VIA LOGS, after it exits
kubectl logs -n backend $JAVA -c cap | grep -c '<allowed-src-ip>'   # >0
kubectl logs -n backend $JAVA -c cap | grep -c '<blocked-src-ip>'   # 0
```

- **Read the debug container with `kubectl logs -c <name>` after it exits.** A live `attach` to a
  non-interactive shell does **not** stream stdout reliably (came back empty); container logs do.
- `kubectl debug` (no `-it`) returns before the container even starts — poll
  `.status.ephemeralContainerStatuses[?(@.name=='cap')].state` for `terminated` before reading logs.
- `tcpdump -i any` warns "promiscuous mode not supported on any" — harmless.
- Readiness probes show up as traffic from the node IP (e.g. `172.18.0.2` → `/healthz`) — expected.

---

## 5. Commands that recurred on Day 6

```bash
kubectl get pods -A -o wide                      # pod IPs + nodes (map sources in a capture)
kubectl get ns <ns> --show-labels                # confirm kubernetes.io/metadata.name=<ns>
kubectl get networkpolicy -n <ns>
kubectl get endpoints <svc> -n <ns>
kubectl debug -n <ns> <pod> -q --image=nicolaka/netshoot -- <cmd>
kubectl -n <ns> exec <pod> -- nslookup <name>
curl -s localhost:30090/relay                    # python-api NodePort; /relay proxies to java-api
```

Reachability one-liner (clean 200/000 signal): `curl -s -m 5 -o /dev/null -w "%{http_code}\n" <url>`.
