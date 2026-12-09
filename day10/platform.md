# Day 10 · Exercise 1 — Diagram the platform

The local "enterprise-like" platform built on the kind cluster: a Git server with CI
(**Forgejo** + **Forgejo Runner**) and a single artifact registry for images, jars and
wheels (**Nexus**), all behind Traefik, all in the `platform` namespace.

## The platform

```mermaid
flowchart TB
    dev["Developer laptop<br/>(git push, open issues/PRs in the browser)"]

    subgraph cluster["kind cluster: ai-ops-training"]
        traefik["Traefik Ingress<br/>(forgejo.localhost)"]

        subgraph platform["namespace: platform"]
            forgejo["Forgejo<br/>Git + issues + Actions<br/>SQLite · PVC forgejo-data (2Gi)"]
            runner["Forgejo Runner<br/>+ Docker-in-Docker sidecar (privileged)<br/>capacity: 1 job"]
            nexus["Nexus Repository<br/>docker-hosted · maven-releases · pypi-hosted<br/>PVC nexus-data (5Gi)"]
        end
    end

    dev -->|"http://forgejo.localhost"| traefik
    traefik -->|":3000"| forgejo
    forgejo -->|"queues Actions job<br/>(polled over svc DNS)"| runner
    runner -->|"clone repo<br/>forgejo.platform.svc.cluster.local:3000"| forgejo
    runner -->|"docker push / twine / mvn deploy<br/>nexus.platform.svc.cluster.local:5000 & :8081"| nexus
    dev -->|"browse / curl REST API<br/>localhost:30081 (UI) · :30500 (docker)"| nexus
```

## The two names for Nexus

Nexus is reached by **two different addresses depending on who is calling** — same
registry, same data, two doors:

| Caller | Address | Why this one |
|---|---|---|
| **Pods / the CI runner** (inside the cluster) | `nexus.platform.svc.cluster.local` — `:5000` (docker), `:8081` (UI/REST) | Kubernetes Service DNS. Only resolvable in-cluster; this is how the runner pushes images and the REST API is called from a job. |
| **Me, on the host** | `localhost:30081` (UI/REST), `localhost:30500` (docker) | The Service is a **NodePort**, so the two ports are exposed on the node and reachable from my laptop. This is how I open the UI and run `nexus-repos.sh`. |

That split is the whole lesson in one picture: *inside* traffic uses cluster DNS, *outside*
traffic uses a published node port. A real platform does the same thing with an internal
service mesh / DNS name versus an external load-balancer hostname.

## Each box and its corporate equivalent

| Box | What it does here | Corporate equivalent |
|---|---|---|
| **Developer laptop** | Pushes code, opens issues and PRs. | Same — the engineer's workstation. |
| **Traefik Ingress** | Routes `forgejo.localhost` to the Forgejo Service. | The company's ingress controller / API gateway / external load balancer (F5, ALB, nginx-ingress). |
| **Forgejo** | Self-hosted Git with issues + Actions, SQLite-backed (learning only). | **GitHub Enterprise** or **GitLab self-managed** — the source-of-truth Git + issue tracker + CI control plane, backed by real Postgres and HA. |
| **Forgejo Runner (+ DinD)** | Privileged pod that executes CI jobs and builds images via an in-pod Docker daemon. | **GitHub Actions runner fleet / GitLab runners / Jenkins agents** — an autoscaled pool, usually with rootless/BuildKit builders instead of privileged DinD. |
| **Nexus** | One registry serving three formats: container images, Maven jars, Python wheels. | **JFrog Artifactory** or **Sonatype Nexus** (the real, clustered product) — the single internal artifact store every build publishes to and every deploy pulls from. |
| **PVC forgejo-data / nexus-data** | Where the Git repos/DB and the artifacts actually live on disk. | Enterprise block/object storage (SAN/NAS/EBS) with snapshots and off-site backup — see Exercise 5. |

## Takeaway

This is a company's inner-loop platform in miniature: **where code lives (Forgejo), what
runs the pipelines (the runner), and where the outputs go (Nexus)** — wired together by
in-cluster DNS for machines and an ingress/NodePort for humans. Everything above is one
namespace and ~70 lines of YAML; the real versions differ in scale, HA and auth, not in
shape.
