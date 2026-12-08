# Day 7 · Exercise 5 — A measured 80/20 split

Two versions of the Go app (`hello-go-v1`, `hello-go-v2`, same image with `APP_VERSION=v1|v2`)
behind a Traefik **`TraefikService`** that weights traffic between them, routed on
`canary.localhost` ([`traefik/weighted.yaml`](traefik/weighted.yaml)). The app echoes its
version, so counting responses measures the real split.

```bash
kubectl apply -f traefik/weighted.yaml
kubectl -n apps rollout status deploy/hello-go-v1 deploy/hello-go-v2
```

## 80/20 — 200 requests

```bash
for i in $(seq 1 200); do curl -s http://canary.localhost:8080/hello; done \
  | sed -E 's/.*"version":"([^"]+)".*/\1/' | sort | uniq -c
```
```
   160 v1
    40 v2
```
160/40 = exactly 80% / 20% this run.

## 90/10 — re-apply and re-measure

Change only the weights ([`traefik/weighted-90-10.yaml`](traefik/weighted-90-10.yaml),
same `TraefikService` name so `apply` updates it in place):

```yaml
weighted:
  services:
    - { name: hello-go-v1, port: 80, weight: 90 }
    - { name: hello-go-v2, port: 80, weight: 10 }
```
```bash
kubectl apply -f traefik/weighted-90-10.yaml
for i in $(seq 1 200); do curl -s http://canary.localhost:8080/hello; done \
  | sed -E 's/.*"version":"([^"]+)".*/\1/' | sort | uniq -c
```
```
   180 v1
    20 v2
```
180/20 = exactly 90% / 10%.

## Why the counts are never *exactly* 80/20

Both runs landed on the nose, but that's luck, not a guarantee. Weighted routing is
**probabilistic**, not a strict quota:

- Traefik uses a **weighted round-robin / random** selection per request. Each request is routed
  independently with probability proportional to the weights — it does not keep a ledger forcing
  "exactly 4 of every 5 to v1."
- So over N requests the split is a **sample** from that distribution. By the law of large
  numbers it *converges* to 80/20 as N grows, but any finite sample carries sampling noise
  (think coin flips: 200 flips rarely give exactly 100/100). With N=200 you'll typically see a
  few percent either way; with N=20 it can be well off.
- Weights also need not sum to 100 — they're **ratios** (80:20 == 8:2 == 4:1). Traefik normalizes
  them; the percentage is derived, not a hard cap.

So the right expectation is "**close to** 80/20, closer as the request count rises," which is
exactly what canary/progressive-delivery tooling relies on when it shifts weight over time.
