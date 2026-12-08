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
- `https://hello-java.localhost:8443/hello` works although no Service or Ingress says 8443 or 443.
  8443 is only the laptop side of the kind mapping (host 8443 → node 443, `kind-config.yaml`);
  Traefik's `websecure` entrypoint listens on node 443 (`hostPort: 443` in `values-kind.yaml`).
  An Ingress with no `entryPoints` annotation is served on every entrypoint (web and websecure),
  and the Helm chart turns TLS on for the whole `websecure` entrypoint
  (`ports.websecure.tls.enabled: true` by default), so with no `tls:` block in the Ingress Traefik
  uses its self-signed default cert (hence `curl -k` or a browser warning). Traefik ends
  TLS, then talks plain HTTP to Service port 80 → container 8080. The Ingress only says which host
  and path go to which Service port; the ports people connect to belong to the controller.
- Why `ingress-host.yaml` and `apps.yaml` only say port 80: one request is two connections, and
  each has its own ports.
  - Front door, me → Traefik: laptop 8443 → node 443 (`kind-config.yaml`) → `websecure`
    entrypoint (`values-kind.yaml`). Traefik ends TLS here and reads the `Host` header. Neither
    `apps.yaml` nor the Ingress is involved yet.
  - Back door, Traefik → app: the Ingress rule for `hello-java.localhost` points at Service
    `hello-java` port 80 (`ingress-host.yaml`), and the Service sends 80 → container 8080
    (`apps.yaml`).
  - So the Ingress `port: 80` means "send it to this Service port", not "listen on 80". The same
    rule serves both `http://hello-java.localhost:8080` and `https://hello-java.localhost:8443`
    (`curl -k` for the second). Like a hotel: guests come in by the street door or the garage
    door, and reception sends everyone to room 80 by the name they ask for.
  - To limit a rule to one door, add the annotation
    `traefik.ingress.kubernetes.io/router.entrypoints: web` (or `websecure`) to the Ingress.
- ...
