# Day 7 · Exercise 3 — Rate limit, proved

A rate-limit middleware of **average 2, burst 3** on one route
([`traefik/rate-limit.yaml`](traefik/rate-limit.yaml)): `rate.localhost` → `hello-go`.

```yaml
spec:
  rateLimit:
    average: 2     # sustained requests per second (period defaults to 1s)
    burst: 3       # token bucket size: up to 3 may pass at once before limiting
```

```bash
kubectl apply -f traefik/rate-limit.yaml
```

## Burst of 20 rapid requests → 200/429 counts

```bash
for i in $(seq 1 20); do
  curl -s -o /dev/null -w "%{http_code}\n" http://rate.localhost:8080/hello
done | sort | uniq -c
```
```
   8 200
  12 429
```

8 requests were served (`200`); the other 12 hit the limit and were rejected with
**`429 Too Many Requests`**. The 8 ≈ the burst (3) plus a few that trickled through as the
bucket refilled at 2/s during the loop's run time — not a fixed number, but always "a handful
through, the rest 429" when you fire far faster than the limit.

## Recovery after 5 seconds

```bash
sleep 5
curl -s -o /dev/null -w "%{http_code}\n" http://rate.localhost:8080/hello
```
```
single request after 5s -> 200
```

Once traffic stops, the token bucket refills (at `average`/s up to `burst`), so a lone request
5 seconds later succeeds immediately.

## Takeaways

- `rateLimit` is a **token bucket**: `burst` is how many can arrive at once; `average` is the
  steady refill rate per second. Exceed it and Traefik returns **`429`** (it does not queue).
- Rate limiting protects a backend from floods/abuse without touching the app code — it's just a
  middleware on the route.
- The exact 200/429 split varies run-to-run because it depends on how the request timing lines up
  with the refill clock; the *shape* (burst through, then 429s, then recovery) is what's stable.
