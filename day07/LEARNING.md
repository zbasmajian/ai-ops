# Day 7 learning log: Traefik, one front door for my apps

My personal notes for Day 7. The full walkthrough is in [`TUTORIAL.md`](TUTORIAL.md), the homework
solutions in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). This file is for what *I* learned and
what broke when I did it.

## Files in this folder

| File | What it is |
|---|---|
| `TUTORIAL.md` | step-by-step walkthrough from a fresh machine, every file and command explained |
| `HOMEWORK-ANSWERS.md` | all 7 exercises: solution, commands, real output, explanation |
| `kind-config.yaml` | self-contained cluster config (laptop 8080/8443 → node 80/443) |
| `traefik/values-kind.yaml` | Helm values adapted for Traefik chart 43.0.0 |
| `traefik/routes.yaml` | Ex 2: `/python`, `/java`, `/go` + StripPrefix |
| `traefik/rate-limit.yaml` | Ex 3: average 2, burst 3 on `rate.localhost` |
| `traefik/weighted-90-10.yaml` | Ex 5: the TraefikService with 90/10 weights |
| `traefik/ingress-host-broken.yaml` | Ex 6: hello-py backend on port 8080 (broken on purpose) |
| `traefik/tls-java.yaml` | Ex 7: HTTPS route + HTTP→HTTPS redirect for hello-java |
| `before-after.md`, `ratelimit.md`, `auth.md`, `split.md`, `diagnosis.md` | my first-pass homework write-ups (Nov 30) |

## The one picture to remember

```
curl http://hello-go.localhost:8080/hello
  → 127.0.0.1:8080 → (kind extraPortMappings) node:80 → (hostPort) Traefik "web" :8000
  → router for Host hello-go.localhost (Ingress) → Service hello-go port 80 → pod IP:8080 → Go app
```

## What I learned and what broke

### First pass (2026-11-30)
- The course `values-kind.yaml` failed on Traefik chart 43.0.0 (`service.type` and `logs` not allowed
  by the schema). Fixed in my adapted copy.
- mkcert wasn't installed, so I skipped Ex 7.

### Second pass (2026-12-07/08)
- "curl localhost:8080 doesn't work": `localhost:8080` answering `404 page not found` **is** Traefik
  working; there's just no route for the host `localhost`. Use `hello-go.localhost:8080`. Also: in
  PowerShell `curl` is `Invoke-WebRequest`, and right after starting Docker the cluster needs a
  minute or two.
- WSL Ubuntu shares Docker Desktop's engine but has its own kubectl config (no context) and no kind,
  so I use Git Bash for the course.
- My first-pass `split.md` said the split is random. It isn't: Traefik uses smooth weighted
  round-robin, so one client sees exactly `v1 v1 v1 v1 v2` repeating. Exact counts in the lab, not
  exact in real traffic (shared counter, several replicas, failures).
- The `hello-go` Service also picks up the v1/v2 canary pods, because they carry `app: hello-go`
  too. Selectors match labels, not Deployments.
- A wrong backend port gives a Traefik 404 and the log line `Cannot create service error="service
  port not found"`. The router is simply missing from the dashboard, not shown in red.
- Traefik turns Ingress `pathType: Prefix` into a string prefix: `/go` also matches `/gopher`.
- An HTTP→HTTPS redirect IngressRoute loses to an Ingress router for the same host (the longer rule
  wins) unless I give it `priority:`.
- ...
