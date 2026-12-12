# Day 7 tutorial: Traefik, one front door for your apps

## Purpose

Put one front door (Traefik) in front of all your apps: route by hostname and path, add middlewares like rate limiting and basic auth, split traffic, and serve HTTPS. Every company with more than one web app has an ingress layer like this, and most "the site is down" investigations pass through it.

**By the end of this day you can:**

- install Traefik with Helm and route with standard Ingress objects
- use IngressRoute and middlewares (rate limit, basic auth)
- do an 80/20 weighted traffic split
- debug routing, and serve HTTPS with locally trusted certificates (mkcert)

A step-by-step walkthrough you can do from zero on a fresh machine. Every file is explained line by
line, every command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9 + Git Bash with kind v0.33,
kubectl v1.37, Helm v4.3 and Traefik chart 43.0.0 (Traefik v3.8.0): every route, middleware,
split, failure and TLS behaviour below was run against the `ai-ops-training` cluster and the outputs
are real. Pod names, IPs and timings will differ on your machine.

**Time:** about 2 hours the first time. **Cost:** nothing, it all runs on your laptop.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
  - [A1. Tools to install](#a1-tools-to-install)
  - [A2. Which terminal to use (read this, it's why curl "doesn't work")](#a2-which-terminal-to-use)
  - [A3. Get the course repo](#a3-get-the-course-repo)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Create the cluster](#step-1-create-the-cluster)
  - [Step 2. Build and load the three app images](#step-2-build-and-load-the-three-app-images)
  - [Step 3. Deploy the three apps](#step-3-deploy-the-three-apps)
  - [Step 4. Install Traefik with Helm](#step-4-install-traefik-with-helm)
  - [Step 5. Route by hostname (standard Ingress)](#step-5-route-by-hostname-standard-ingress)
  - [Step 6. Route by path, and why it breaks](#step-6-route-by-path-and-why-it-breaks)
  - [Step 7. IngressRoute and middlewares](#step-7-ingressroute-and-middlewares)
  - [Step 8. Rate limiting](#step-8-rate-limiting)
  - [Step 9. Basic auth](#step-9-basic-auth)
  - [Step 10. An 80/20 traffic split](#step-10-an-8020-traffic-split)
  - [Step 11. The debugging toolkit](#step-11-the-debugging-toolkit)
  - [Step 12. HTTPS with mkcert](#step-12-https-with-mkcert)
- [Part D: Stop, resume, clean up](#part-d-stop-resume-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

## A1. Tools to install

| Tool | What it is for today | Windows (PowerShell, once) | macOS | Check |
|---|---|---|---|---|
| Docker Desktop | runs the kind "node" as a container | [docker.com](https://www.docker.com/products/docker-desktop/) installer | same | `docker version` |
| Git + Git Bash | the course repo, and the bash shell all commands use | `winget install Git.Git` | built in | `git --version` |
| kind | Kubernetes cluster inside Docker | `winget install Kubernetes.kind` | `brew install kind` | `kind version` |
| kubectl | talk to the cluster | `winget install Kubernetes.kubectl` | `brew install kubectl` | `kubectl version --client` |
| Helm | install Traefik | `winget install Helm.Helm` | `brew install helm` | `helm version` |
| mkcert | local HTTPS certificates (Step 12 only) | `winget install FiloSottile.mkcert` | `brew install mkcert` | `mkcert -version` |
| openssl | password hashes (Step 9), certificate checks (Step 12) | comes with Git Bash | built in | `openssl version` |

After installing with winget, **close and reopen** the terminal so the new commands are on `PATH`.

Start Docker Desktop and wait until it says *Engine running*. Then:

```bash
docker version --format 'server {{.Server.Version}}'   # → server 29.x   (an error here = Docker not running)
kind version                                           # → kind v0.2x/v0.3x ...
kubectl version --client                               # → Client Version: v1.3x
helm version --short                                   # → v3.x or v4.x
```

## A2. Which terminal to use

**Use Git Bash** (on macOS/Linux: the normal terminal). Every command in this tutorial is bash.
Most "curl doesn't work" problems are one of these four:

| Trap | What you see | Why | Fix |
|---|---|---|---|
| **PowerShell's `curl`** | red error text, or a table of `StatusCode`/`Content` | in Windows PowerShell 5.1, `curl` is an alias for `Invoke-WebRequest`, a different tool with different flags | use Git Bash, or type `curl.exe` in PowerShell |
| **`curl localhost:8080`** or **`localhost:8080/hello`** in the browser | `404 page not found` | that 404 is **Traefik answering**: it works, but no route exists for the host `localhost`. Routes are per hostname | use a routed host: `curl http://hello-go.localhost:8080/hello` |
| **WSL / Ubuntu terminal** | `kubectl`: "current-context is not set"; `kind: command not found` | WSL is a separate Linux with its own tools and its own `~/.kube/config` | use Git Bash for this course, or install kind/kubectl/helm inside WSL too |
| **Cluster still starting** | curl hangs or "connection refused" right after starting Docker | after a Docker restart the node takes 1–3 minutes to bring the API and pods back | wait, then `kubectl get pods -A` until everything is `Running` |

> A quick health check you can run any time:
> ```bash
> curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8080/   # 404 = Traefik is up (no route for "localhost"), 000 = nothing listening
> ```

## A3. Get the course repo

```bash
cd ~                                   # Git Bash: ~ is C:\Users\<you>
git clone <your aiops-training repo URL> aiops-training   # skip if you already have it
cd ~/aiops-training                    # on this machine the repo is at /c/Workspace/aiops-training
ls day-07-traefik-ingress heyjobs-labs/day07
```

**All commands below run from the repo root** (`aiops-training/`). Two folders matter:

| Folder | What's in it |
|---|---|
| `day-07-traefik-ingress/` | the course files: the Go app, and the Traefik manifests in `traefik/` |
| `heyjobs-labs/day07/` | my working copies: this tutorial, the homework answers, `kind-config.yaml`, and the manifests I wrote or adapted in `traefik/` |

The homework rule is "copy the manifests you change into the labs folder; don't edit files you
can't explain", so course files stay untouched and every change lives in `heyjobs-labs/day07/`.

---

# Part B: The ideas

## B1. The problem

Three apps run in the cluster: a Python API, a Java API and a Go API. Each has a **ClusterIP
Service**: an address like `10.96.52.177` that exists **only inside the cluster**. Your laptop
can't reach it.

Without an ingress controller you have two bad options:

| Option | Example | Pain |
|---|---|---|
| `kubectl port-forward` | `kubectl -n apps port-forward svc/hello-py 8001:80` | one terminal per app, each on its own port; dies when you close the terminal or the pod restarts |
| NodePort Service | `type: NodePort`, port 30000–32767 | one ugly high port per app, and on kind every port must be mapped **before** the cluster is created |

With 3 apps that's 3 terminals or 3 port mappings and 3 different URLs. With 30 apps it doesn't
work at all.

## B2. The solution: one front door

An **ingress controller** is a **reverse proxy** that owns ports 80/443 of the cluster. Every
request comes in through it, and it decides where each one goes:

- by **hostname**: `hello-py.localhost` → Python, `hello-go.localhost` → Go
- by **path**: `apps.localhost/py` → Python, `apps.localhost/go` → Go

On the way through it can also change requests: strip a path prefix, add headers, limit rates,
require a password, split traffic between versions, terminate HTTPS. Those are **middlewares**.

> **Reverse proxy**: a server that accepts requests on behalf of *other servers* and forwards
> them. ("Forward" proxies act for clients; reverse proxies act for servers.)

**Traefik** is the ingress controller used here. NGINX Ingress and HAProxy do the same job.

## B3. One request, end to end

This is the most important picture of the day. When everything is set up and you run
`curl http://hello-go.localhost:8080/hello`:

```
 YOUR LAPTOP
   curl http://hello-go.localhost:8080/hello
     │  (1) any name ending in .localhost means 127.0.0.1, so curl connects to 127.0.0.1:8080
     │      and sends the header "Host: hello-go.localhost:8080"
     ▼
   Docker Desktop: laptop port 8080 is published to port 80 of the node container
     │  (2) configured by extraPortMappings in kind-config.yaml
     ▼
 KIND NODE (a Docker container named ai-ops-training-control-plane)
   node port 80
     │  (3) the Traefik pod claimed node port 80 with hostPort (values-kind.yaml)
     ▼
   TRAEFIK POD  ─ entrypoint "web" (listens on 8000 inside the pod)
     │  (4) reads the Host header → finds the ROUTER for hello-go.localhost (from ingress-host.yaml)
     │  (5) the router's SERVICE knows the ready pods behind Service hello-go (from apps.yaml)
     ▼
   HELLO-GO POD  ─ 192.168.x.y:8080
     (6) the Go app answers {"message":"Hello, world!","served_by":"go",...}
```

| Hop | Configured in | Step |
|---|---|---|
| (1) `*.localhost` → 127.0.0.1 | nothing: a reserved name, curl and browsers handle it | 5 |
| (2) laptop 8080 → node 80 | `heyjobs-labs/day07/kind-config.yaml` | 1 |
| (3) node 80 → Traefik | `heyjobs-labs/day07/traefik/values-kind.yaml` | 4 |
| (4) Host → router | `day-07-traefik-ingress/traefik/ingress-host.yaml` | 5 |
| (5) router → pods | the Service in `day-07-traefik-ingress/traefik/apps.yaml` | 3 |
| (6) the answer | `day-07-traefik-ingress/go-api/main.go` | 2 |

When something breaks, walk this chain from the top and find the first hop that fails.

## B4. Vocabulary

| Word | Meaning |
|---|---|
| **Entrypoint** | a port Traefik listens on, with a name: `web` (HTTP), `websecure` (HTTPS) |
| **Router** | a rule ("Host is X and path starts with Y") + which middlewares + which service |
| **Middleware** | something that changes a request/response on the way: strip prefix, rate limit, auth, headers, redirect |
| **Service (Traefik)** | where a router sends traffic: a load balancer over pod IPs. Not the same thing as a Kubernetes Service, though built from one |
| **Provider** | where Traefik reads its config from. Here: the Kubernetes API (Ingress objects and Traefik's own CRDs) |
| **Ingress** | the standard Kubernetes object for HTTP routing. Works with any controller, but plain |
| **IngressRoute** | Traefik's own object (a CRD). Traefik-only, but supports middlewares, weights and TLS directly |
| **CRD** | Custom Resource Definition: teaches the Kubernetes API a new object type (e.g. `IngressRoute`) |
| **Helm chart** | a package of Kubernetes YAML templates + default settings; Helm installs it as one "release" |

---

# Part C: The walkthrough

## Step 1. Create the cluster

### 1.1 The config file

File: `heyjobs-labs/day07/kind-config.yaml` (self-contained, no placeholders):

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: ai-ops-training                 # cluster name → kubectl context "kind-ai-ops-training"
nodes:
  - role: control-plane               # one node that is both control plane and worker
    kubeadmConfigPatches:
      - |
        kind: InitConfiguration
        nodeRegistration:
          kubeletExtraArgs:
            node-labels: "ingress-ready=true"   # put the label ingress-ready=true on this node
    extraPortMappings:
      - containerPort: 80             # port 80 of the node container...
        hostPort: 8080                # ...is reachable on the laptop as 8080
        protocol: TCP
      - containerPort: 443
        hostPort: 8443                # laptop 8443 → node 443 (HTTPS, Step 12)
        protocol: TCP
      # (+ 30090, 30500, 30300, 30081: NodePorts used on other days)
```

- **The kind node is a Docker container.** `extraPortMappings` is the same as
  `docker run -p 8080:80 -p 8443:443` for that container.
- **Why 8080 and not 80?** Port 80 on a laptop is often taken (IIS, Skype, Appwrite on Day 4), and
  ports below 1024 can need admin rights. So every URL today ends in `:8080`.
- **Port mappings are fixed when the cluster is created.** Adding one later means deleting and
  recreating the cluster. That alone is a reason to use one ingress port instead of a NodePort per app.
- **`ingress-ready=true`** is a node label. In Step 4 Traefik is told "only run on a node with this
  label", which makes sure it lands on the node that has the 80/443 mappings.

> The course's own config is `day-03-kind-kubernetes/k8s/kind-config.yaml` (or `-calico.yaml` from
> Day 6). They have the same port mappings plus a shared-folder mount that needs a `sed` step.
> Day 7 needs neither the mount nor Calico, so the labs copy leaves them out. If you already have
> the Day 6 Calico cluster running, you can **skip to Step 2**.

### 1.2 Create it

```bash
kind get clusters                                         # is there one already?
kind delete cluster --name ai-ops-training                # only if you want a truly fresh start
kind create cluster --config heyjobs-labs/day07/kind-config.yaml
```

Expected (about 1 minute):

```
Creating cluster "ai-ops-training" ...
 ✓ Ensuring node image (kindest/node:v1.3x.y) 🖼
 ✓ Preparing nodes 📦
 ✓ Writing configuration 📜
 ✓ Starting control-plane 🕹️
 ✓ Installing CNI 🔌
 ✓ Installing StorageClass 💾
Set kubectl context to "kind-ai-ops-training"
```

```bash
kubectl config current-context                     # → kind-ai-ops-training
kubectl get nodes                                  # → ai-ops-training-control-plane   Ready   control-plane
kubectl get node ai-ops-training-control-plane --show-labels | tr ',' '\n' | grep ingress
                                                   # → ingress-ready=true
docker ps --format '{{.Names}}  {{.Ports}}'        # → ... 0.0.0.0:8080->80/tcp, 0.0.0.0:8443->443/tcp ...
```

If `kind create` says a port is already allocated, something else on the laptop uses 8080 or 8443.
Find it with `netstat -ano | grep -E ":8080 |:8443 "` (Git Bash) and stop it, or change `hostPort`
in the config (and then use that port in every URL).

---

## Step 2. Build and load the three app images

The apps are images you build on the laptop. kind can't see your laptop's Docker images, so after
building them you **copy them into the node** with `kind load`.

```bash
# Python API (Flask + gunicorn) from Day 2
docker build -f day-02-docker-basics/python-hello/Dockerfile.app -t hello-py-app:1.1 day-02-docker-basics/python-hello
# Java API (JDK built-in HTTP server) from Day 4: the Maven build takes a few minutes the first time
docker build -t hello-java-app:1.1 day-04-data-services-and-appwrite/java-app
# Go API, new today
docker build -t hello-go-api:1.0 day-07-traefik-ingress/go-api

docker images | grep -E "hello-(py-app|java-app|go-api)"     # three images, tags 1.1 / 1.1 / 1.0

kind load docker-image hello-py-app:1.1 hello-java-app:1.1 hello-go-api:1.0 --name ai-ops-training
```

`docker build -f <Dockerfile> -t <name:tag> <folder>`: `-f` picks the Dockerfile (the Python
folder has two), `-t` names the image, and the last argument is the **build context**, the folder
whose files `COPY` can see.

### The three apps

Inside its pod, each app listens on **port 8080** and answers `GET /hello` with JSON.

> **Two different 8080s, don't mix them up.** This 8080 is the app's port **inside the pod**,
> which you can't reach from your laptop. `localhost:8080` **on your laptop** is Traefik's front
> door (the kind port mapping), and Traefik forwards a request only if its **hostname** matches a
> route. So:
>
> | URL on your laptop | Result |
> |---|---|
> | `http://localhost:8080/hello` | `404 page not found`: Traefik answered; no route for the host `localhost` |
> | `http://hello-go.localhost:8080/hello` | the Go app's JSON below (after Step 5 creates the routes) |
>
> Before Step 5 there are no routes at all, so every URL gives Traefik's 404 (and before Step 4,
> there's no Traefik, so nothing answers on 8080).

What each app answers once a request reaches it (they differ in ways that matter later):

| App | `/hello` answer | `/healthz` | Unknown path like `/py/hello` |
|---|---|---|---|
| Python | `{"message":"Hello, world!","pod":"...","served_by":"python"}` | yes | **404** (Flask HTML page) |
| Java | `{"message":"Hello, world!","served_by":"java","pod":"..."}` | yes | 200 (the `/` handler catches everything) |
| Go | `{"message":..,"path":"/hello","pod":..,"served_by":"go","version":"v1"}` | yes | 200, and **echoes the path it received** |

### The Go app, line by line (`day-07-traefik-ingress/go-api/main.go`)

| Code | What it does |
|---|---|
| `env("APP_VERSION", "v1")` | reads env var `APP_VERSION` (default `v1`) and puts it in every answer as `"version"`. Step 10 counts it. |
| `os.Hostname()` | inside a pod the hostname **is the pod name**, so the answer tells you which pod served it |
| `env("PORT", "8080")` | listens on 8080. **This is why the Services use `targetPort: 8080`.** |
| `/healthz`, `/readyz` | health endpoints for the readiness probe |
| `/` (catch-all) | every other path returns the greeting plus `"path": r.URL.Path`, the path **as the app received it** |
| `logRequests` | logs `GET /hello host=... xff="..."` for every request. `xff` = `X-Forwarded-For`, the header a proxy adds with the original client IP |

The echoed `path` is the teaching trick: in Step 7 it shows you whether Traefik stripped the prefix.

### The Go Dockerfile: a multi-stage build

```dockerfile
FROM golang:1.23 AS build                     # stage 1: image with the Go compiler (~800 MB)
WORKDIR /src
COPY go.mod .
COPY main.go .
RUN CGO_ENABLED=0 go build -ldflags="-s -w" -o /goapi .
#   CGO_ENABLED=0     → a static binary that needs no C libraries
#   -ldflags="-s -w"  → strip debug info, so the binary is smaller

FROM scratch                                  # stage 2: an EMPTY image: no OS, no shell
COPY --from=build /goapi /goapi               # take only the compiled binary from stage 1
EXPOSE 8080                                   # documentation only
ENTRYPOINT ["/goapi"]
```

The final image is a few MB. There's no shell in it, so `kubectl exec ... -- sh` fails on Go
pods. That's expected.

```bash
docker images hello-go-api:1.0 --format '{{.Size}}'        # a few MB
docker exec ai-ops-training-control-plane crictl images | grep hello   # the images are now inside the node
```

---

## Step 3. Deploy the three apps

File: `day-07-traefik-ingress/traefik/apps.yaml`: 7 objects separated by `---`:
1 Namespace + 3 × (Deployment + Service).

### 3.1 Namespace

```yaml
apiVersion: v1        # API group/version ("v1" = the core group)
kind: Namespace
metadata:
  name: apps
```

A namespace is a folder for objects. Everything for today goes in `apps`, so it can be listed and
deleted together (`kubectl -n apps ...`, `kubectl delete ns apps`).

### 3.2 Deployment (Python; Java and Go follow the same pattern)

```yaml
apiVersion: apps/v1                          # Deployments live in the "apps" API group
kind: Deployment
metadata: {name: hello-py, namespace: apps, labels: {app: hello-py}}
spec:
  replicas: 1                                # keep 1 pod running
  selector: {matchLabels: {app: hello-py}}   # "my pods are the ones labelled app=hello-py"
  template:                                  # blueprint for each pod:
    metadata: {labels: {app: hello-py}}      #   every pod gets label app=hello-py
    spec:
      containers:
        - name: hello-py
          image: hello-py-app:1.1
          imagePullPolicy: IfNotPresent      # use the image already in the node (kind load); don't pull
          ports: [{containerPort: 8080}]     # documents that the container listens on 8080
          readinessProbe: {httpGet: {path: /healthz, port: 8080}, initialDelaySeconds: 3, periodSeconds: 5}
```

- `{a: 1, b: 2}` is YAML's one-line map syntax, the same as writing `a:` and `b:` on separate lines.
- **Labels and selectors are how Kubernetes objects find each other.** The Deployment finds its pods
  by `app=hello-py`; the Service below finds the same pods by the same label.
- **`imagePullPolicy: IfNotPresent`**: the image only exists inside the node (Step 2), not on
  Docker Hub. With `Always`, the pod would fail with `ErrImagePull`.
- **`containerPort`** doesn't open or change anything. The app's code decides its port; this line
  just documents it.
- **`readinessProbe`**: after 3 s, then every 5 s, the kubelet calls `GET <pod-ip>:8080/healthz`.
  Only pods that answer 2xx/3xx count as **Ready**, and **only Ready pods get traffic** from the
  Service and from Traefik.

Java adds `command: ["java", "-cp", "/app/app.jar", "com.example.Api"]`: `command` replaces the
image's ENTRYPOINT, so this starts the REST API class from the jar.

Go adds `env: [{name: APP_VERSION, value: v1}]`: an environment variable the Go app reads.

### 3.3 Service, and the three ports

```yaml
apiVersion: v1
kind: Service
metadata: {name: hello-py, namespace: apps}
spec:
  selector: {app: hello-py}                          # send to Ready pods labelled app=hello-py
  ports: [{name: http, port: 80, targetPort: 8080}]
```

No `type:` means **ClusterIP**: a stable virtual IP and DNS name
(`hello-py.apps.svc.cluster.local`) that work **only inside the cluster**. Pods come and go with new
IPs; the Service is the fixed address in front of them.

The three ports are where most mistakes happen:

```
  caller                       Service hello-py                pod hello-py-xxxx
  ──────                       ────────────────                ─────────────────
  "hello-py, port 80"  ──▶     port: 80           ──▶          targetPort: 8080   (where the app listens)
                               (the Service's door)            containerPort: 8080 (a label on that door)
```

| Field | On | Meaning |
|---|---|---|
| `port: 80` | Service | the port **callers use**. **Ingress and IngressRoute backends always reference this one.** |
| `targetPort: 8080` | Service | the port on the pod that traffic is forwarded to. Must be where the app really listens. |
| `containerPort: 8080` | Deployment | documentation of the container's port |
| `name: http` | Service | a name for the port entry, so others can say "port http" instead of 80 |

All three apps listen on 8080 internally, but each Service presents the standard port 80. Anyone
talking to the Service uses 80 and never needs to know about 8080.

**Endpoints** are the list of Ready pod IPs + `targetPort` behind a Service, which Kubernetes keeps
up to date. They show `:8080`, not `:80`. Traefik reads them and sends traffic **straight to the
pod IPs**; it uses the Service only to look them up.

### 3.4 Apply and check

```bash
kubectl apply -f day-07-traefik-ingress/traefik/apps.yaml
#  namespace/apps created
#  deployment.apps/hello-py created
#  service/hello-py created     ... (7 lines)

kubectl -n apps rollout status deploy/hello-py deploy/hello-java deploy/hello-go
#  deployment "hello-py" successfully rolled out   (x3) — waits until the readiness probes pass

kubectl -n apps get pods,svc -o wide
#  pod/hello-go-...     1/1  Running  ...  192.168.x.y
#  service/hello-go     ClusterIP  10.96.x.y  <none>  80/TCP

kubectl -n apps get endpoints
#  hello-go     192.168.x.y:8080     ← pod IP : targetPort
#  hello-java   192.168.x.y:8080
#  hello-py     192.168.x.y:8080

kubectl -n apps get pods --show-labels             # the app=... labels the selectors use
```

`kubectl apply` is **declarative and idempotent**: "make the cluster look like this file". Run it
again and nothing changes (`unchanged`). Edit the file and apply, and only the difference is changed.

If a pod is stuck: `kubectl -n apps describe pod <name>` and read **Events** at the bottom.
`ErrImagePull` means you forgot `kind load` (Step 2).

---

## Step 4. Install Traefik with Helm

### 4.1 What Helm is

Traefik isn't one object. It's a Deployment, a Service, a ServiceAccount, RBAC (permission to
*read* Ingresses, Services and Endpoints across the cluster), an IngressClass, a dashboard route
and about 10 CRDs (`IngressRoute`, `Middleware`, `TraefikService`, ...). **Helm** packages all of
that:

| Term | Meaning | Today |
|---|---|---|
| **Chart** | the package: templated YAML + default settings | `traefik/traefik` |
| **Repository** | a web server hosting charts | `https://traefik.github.io/charts` |
| **Values** | settings; you override only what you need in a values file | `values-kind.yaml` |
| **Release** | one installed copy of a chart, with a name | `traefik`, in namespace `traefik` |

```bash
helm repo add traefik https://traefik.github.io/charts   # register the repo as "traefik"
helm repo update                                         # fetch the latest list of charts
helm search repo traefik/traefik                         # → traefik/traefik  43.0.0  v3.8.0  (or newer)
```

### 4.2 The values file, line by line

Use **`heyjobs-labs/day07/traefik/values-kind.yaml`**, my adapted copy. The course copy fails on
chart 43 (see 4.3).

```yaml
deployment:
  replicas: 1
```
One Traefik pod. With one node, only one pod can hold node port 80 anyway.

```yaml
ports:
  web:
    hostPort: 80
  websecure:
    hostPort: 443
```
- `web` and `websecure` are the **entrypoints**. Inside the pod the chart makes `web` listen on
  **8000** and `websecure` on **8443** (Traefik doesn't run as root, so it avoids ports below 1024).
- **`hostPort: 80`** binds **port 80 of the node** straight to the container's `web` port.
  The full chain is: **laptop :8080 → (kind) → node :80 → (hostPort) → Traefik :8000**.
- Why: on a cloud cluster you'd use a `LoadBalancer` Service and the cloud would give it a public
  IP. kind has no cloud, so hostPort is the workaround.

```yaml
nodeSelector:
  ingress-ready: "true"
```
Only schedule Traefik on a node with that label, the one with the port mappings (Step 1). hostPort
only works on the node where the pod actually runs.

```yaml
tolerations:
  - key: node-role.kubernetes.io/control-plane
    operator: Equal
    effect: NoSchedule
  - key: node-role.kubernetes.io/master        # the old name of the same taint
    operator: Equal
    effect: NoSchedule
```
Control-plane nodes are often **tainted** "NoSchedule" ("normal pods: stay away"). A
**toleration** lets this pod run there anyway. On a single-node kind cluster the taint is already
removed, so these lines are a safety net for multi-node clusters.

```yaml
providers:
  kubernetesIngress:
    enabled: true        # read standard Ingress objects
  kubernetesCRD:
    enabled: true        # read IngressRoute, Middleware, TraefikService, ...
```
Traefik **watches** the Kubernetes API through these providers. When you `kubectl apply` a route,
Traefik picks it up within a second, with no restart or reload.

```yaml
ingressClass:
  enabled: true
  isDefaultClass: true
```
Creates the **IngressClass** `traefik`. An Ingress says `ingressClassName: traefik` to choose this
controller; as the default class, it also takes Ingresses that name no class.

```yaml
ingressRoute:
  dashboard:
    enabled: true
    matchRule: Host(`dashboard.localhost`)
    entryPoints: ["web"]
```
Serves Traefik's web dashboard at **http://dashboard.localhost:8080/dashboard/** (keep the trailing
`/`). It has **no login**, so it's for learning only.

```yaml
log:
  level: INFO            # Traefik's own messages (startup, config errors)
accessLog:
  enabled: true          # one line per request: status, router, backend, duration
```

```yaml
metrics:
  prometheus:
    entryPoint: metrics  # Prometheus metrics on a separate port; used on Day 22
```

### 4.3 Why there's an adapted copy (chart version drift)

The chart checks your values against a **JSON schema** that rejects unknown keys
(`additionalProperties: false`). The course file was written for an older chart. With 43.0.0:

```
Error: values don't meet the specifications of the schema(s) in the following chart(s):
traefik:
- at '/service': additional properties 'type' not allowed
- at '': additional properties 'logs' not allowed
```

| Course file | Adapted copy | Why |
|---|---|---|
| `service: {type: ClusterIP}` | removed | `service.type` isn't accepted any more |
| `logs: {general: {level}, access: {enabled}}` | `log: {level}` + `accessLog: {enabled}` | the settings were renamed |

Side effect: the chart's default Service type is `LoadBalancer`, so `kubectl get svc -n traefik`
shows `EXTERNAL-IP <pending>` **forever** on kind. That's harmless, because traffic arrives through
hostPort, not through the Service.

**General lesson:** when a values file comes from somewhere else, compare it with the chart you
install (`helm show values traefik/traefik | less`) and try `--dry-run` first.

### 4.4 Install and check

```bash
helm install traefik traefik/traefik -n traefik --create-namespace \
  -f heyjobs-labs/day07/traefik/values-kind.yaml
#  helm install <release-name> <repo/chart> -n <namespace> --create-namespace -f <values>
#  → STATUS: deployed ... "Traefik Proxy v3.8.0 has been deployed successfully on traefik namespace!"

kubectl -n traefik rollout status deploy/traefik      # → deployment "traefik" successfully rolled out
helm list -n traefik                                  # → traefik  traefik  1  deployed  traefik-43.0.0  v3.8.0
kubectl -n traefik get pods,svc
#  pod/traefik-...   1/1   Running
#  service/traefik   LoadBalancer   10.96.x.y   <pending>   80:3xxxx/TCP,443:3xxxx/TCP   ← <pending> is fine
kubectl get ingressclass                              # → traefik   traefik.io/ingress-controller
kubectl get crd | grep traefik.io                     # ingressroutes, middlewares, traefikservices, ...
```

Now the front door is open. Test it:

```bash
curl -i http://localhost:8080/
#  HTTP/1.1 404 Not Found
#  404 page not found          ← Traefik answered; there's just no route yet. This is SUCCESS.
```

Open **http://dashboard.localhost:8080/dashboard/** in a browser. Look at HTTP → Routers: so far
only the dashboard's own routers are there.

Other Helm commands you'll want:

```bash
helm get values traefik -n traefik            # the values this release was installed with
helm upgrade traefik traefik/traefik -n traefik -f <values>   # change values; REVISION goes +1
helm history traefik -n traefik               # list of revisions
helm uninstall traefik -n traefik             # remove the release (CRDs stay, see Part D)
helm template traefik traefik/traefik -f <values> | less      # show the YAML without installing
```

---

## Step 5. Route by hostname (standard Ingress)

File: `day-07-traefik-ingress/traefik/ingress-host.yaml`

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: hello-hosts
  namespace: apps                  # must be the namespace of the Services it points to
spec:
  ingressClassName: traefik        # "this Ingress is for Traefik"
  rules:
    - host: hello-py.localhost     # match requests with Host: hello-py.localhost
      http:
        paths:
          - path: /                # and a path starting with /  (= every path)
            pathType: Prefix
            backend: {service: {name: hello-py, port: {number: 80}}}   # Service hello-py, Service port 80
    - host: hello-java.localhost   # same for Java
      ...
    - host: hello-go.localhost     # and Go
      ...
```

- **One Ingress, three hostnames, one port.** All three names resolve to 127.0.0.1 and reach the
  same Traefik; the **Host header** decides which app answers.
- **`port: {number: 80}`** is the **Service port**, never the 8080 target port (Exercise 6 breaks
  exactly this).
- An Ingress can only point to Services **in its own namespace**.
- **`pathType`**: `Prefix` = starts with, `Exact` = exactly this path, `ImplementationSpecific` =
  up to the controller. (Careful: Traefik turns `Prefix` into a plain string prefix, so `/go`
  also matches `/gopher`. See Step 6.)

```bash
kubectl apply -f day-07-traefik-ingress/traefik/ingress-host.yaml
kubectl -n apps get ingress
#  NAME          CLASS     HOSTS                                                        ADDRESS   PORTS
#  hello-hosts   traefik   hello-py.localhost,hello-java.localhost,hello-go.localhost             80

curl -s http://hello-py.localhost:8080/hello; echo
#  {"message":"Hello, world!","pod":"hello-py-...","served_by":"python"}
curl -s http://hello-java.localhost:8080/hello; echo
#  {"message":"Hello, world!","served_by":"java","pod":"hello-java-..."}
curl -s http://hello-go.localhost:8080/hello; echo
#  {"message":"Hello, world!","path":"/hello","pod":"hello-go-...","served_by":"go","version":"v1"}

curl -s "http://hello-go.localhost:8080/hello?name=Ada"; echo      # query strings pass through: "Hello, Ada!"
curl -s http://nothing.localhost:8080/; echo                        # 404 page not found ← no router for that host
```

**See it from three sides:**

```bash
curl -v http://hello-go.localhost:8080/hello 2>&1 | grep -E "Connected|> Host"
#  * Connected to hello-go.localhost (127.0.0.1) port 8080      ← hop (1)
#  > Host: hello-go.localhost:8080                              ← what Traefik routes on
kubectl -n traefik logs deploy/traefik --tail=3
#  172.18.0.1 - - [...] "GET /hello HTTP/1.1" 200 ... "apps-hello-hosts-hello-go-localhost@kubernetes" "http://192.168.x.y:8080" 1ms
#    status ↑                                      router that matched ↑                     pod it went to ↑
kubectl -n apps logs deploy/hello-go --tail=2
#  GET /hello host=hello-go.localhost:8080 xff="172.18.0.1"     ← the proxy added X-Forwarded-For
```

In the dashboard, HTTP → Routers now shows routers ending in `@kubernetes` (= built from an
Ingress), e.g. `apps-hello-hosts-hello-go-localhost@kubernetes` (namespace-ingress-host). Routers
built from IngressRoutes end in `@kubernetescrd`. You'll see **six**, not three: each Ingress rule
also gets a `websecure-...` copy, because an Ingress with no entrypoint annotation is attached to
**every** entrypoint, HTTPS included (served with Traefik's default self-signed cert).

**Homework Exercise 1** (port-forward vs Ingress) fits here: see `HOMEWORK-ANSWERS.md`.

---

## Step 6. Route by path, and why it breaks

Now one hostname, `apps.localhost`, with the app chosen by the **first part of the path**.

File: `day-07-traefik-ingress/traefik/ingress-paths.yaml`

```yaml
spec:
  ingressClassName: traefik
  rules:
    - host: apps.localhost
      http:
        paths:
          - path: /py                       # apps.localhost/py...  → hello-py
            pathType: Prefix
            backend: {service: {name: hello-py, port: {number: 80}}}
          - path: /go                       # apps.localhost/go...  → hello-go
            pathType: Prefix
            backend: {service: {name: hello-go, port: {number: 80}}}
```

```bash
kubectl apply -f day-07-traefik-ingress/traefik/ingress-paths.yaml
curl -s -w "  [%{http_code}]\n" http://apps.localhost:8080/go/hello
#  {"message":"Hello, world!","path":"/go/hello",...}  [200]      ← the app got "/go/hello", not "/hello"
curl -s -w "  [%{http_code}]\n" http://apps.localhost:8080/py/hello
#  <!doctype html> ... <title>404 Not Found</title> ...  [404]
```

**Why?** The Ingress only *chooses* the backend; it passes the path through unchanged. The Python
app has no `/py/hello` route, so Flask answers 404. The Go app answers anything, and its `path`
field shows it really received `/go/hello`.

**Two different 404s.** Learn to tell them apart:

| Body | Who answered | Meaning |
|---|---|---|
| `404 page not found` (plain text, 19 bytes) | **Traefik** | no router matched this host/path, so look at your routes |
| `<!doctype html>...Not Found...` | **the app** (Flask) | routing worked, but the app doesn't have that path |

The fix is to **strip the prefix** before the request reaches the app. A standard Ingress can't do
that by itself (only through controller-specific annotations), so the course switches to Traefik's
own IngressRoute.

```bash
kubectl -n apps delete ingress hello-paths     # remove it: Step 7 claims the same paths
```

> **Prefix gotcha:** Traefik turns `pathType: Prefix` + `/go` into `PathPrefix(`/go`)`, a plain
> string prefix, so `apps.localhost/gopher` also goes to hello-go (verified). The Kubernetes spec
> says Prefix should match whole path segments only. Don't rely on either behaviour; use distinct
> prefixes.

---

## Step 7. IngressRoute and middlewares

### 7.1 Middlewares

File: `day-07-traefik-ingress/traefik/middlewares.yaml` holds 5 Middleware objects. A Middleware
just **defines** a transformation; nothing happens until a route uses it.

```yaml
apiVersion: traefik.io/v1alpha1      # Traefik's own API group (from the CRDs Helm installed)
kind: Middleware
metadata:
  name: strip-prefixes
  namespace: apps
spec:
  stripPrefix:
    prefixes:                        # if the path starts with one of these, cut it off
      - /py                          #   /py/hello → /hello
      - /go                          #   /go/hello → /hello
```
Traefik also adds the header `X-Forwarded-Prefix: /py`, so an app that needs to build links knows
the prefix it was mounted under.

```yaml
kind: Middleware
metadata: {name: rate-limit, namespace: apps}
spec:
  rateLimit:
    average: 5          # refill 5 tokens per second
    burst: 10           # bucket holds at most 10 tokens
```
See Step 8 for how the token bucket works.

```yaml
kind: Middleware
metadata: {name: response-headers, namespace: apps}
spec:
  headers:
    customResponseHeaders:
      X-Course: heyjob-training     # add this header to every response
```
The `headers` middleware is also where you'd add security headers (HSTS, CSP, ...) or CORS.

```yaml
kind: Middleware
metadata: {name: basic-auth, namespace: apps}
spec:
  basicAuth:
    secret: basic-auth              # users come from the Secret "basic-auth" (key "users"), Step 9
```

```yaml
kind: Middleware
metadata: {name: https-redirect, namespace: apps}
spec:
  redirectScheme:
    scheme: https
    permanent: true                 # 301 (permanent) instead of 302
    port: "8443"                    # the LAPTOP port that reaches the node's 443
```

You can reference a Middleware in two ways:
- from an **IngressRoute**: `middlewares: [{name: strip-prefixes}]` (add `namespace:` if it's elsewhere)
- from a standard **Ingress**: annotation
  `traefik.ingress.kubernetes.io/router.middlewares: apps-strip-prefixes@kubernetescrd`
  (format `<namespace>-<name>@kubernetescrd`)

### 7.2 IngressRoute

File: `day-07-traefik-ingress/traefik/ingressroute-paths.yaml`: the same routing as Step 6, the
Traefik way:

```yaml
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: hello-paths-crd
  namespace: apps
spec:
  entryPoints: [web]                                       # which Traefik port: web = HTTP (8080 on laptop)
  routes:
    - match: Host(`apps.localhost`) && PathPrefix(`/py`)   # Traefik's rule language; note the BACKTICKS
      kind: Rule
      middlewares:                                         # applied in this order
        - name: strip-prefixes
        - name: response-headers
      services:
        - name: hello-py                                   # the Kubernetes Service
          port: 80                                         # its Service port
    - match: Host(`apps.localhost`) && PathPrefix(`/go`)
      kind: Rule
      middlewares:
        - name: strip-prefixes
        - name: rate-limit
      services:
        - name: hello-go
          port: 80
```

**Ingress vs IngressRoute:**

| | Ingress (`networking.k8s.io/v1`) | IngressRoute (`traefik.io/v1alpha1`) |
|---|---|---|
| Works with | any ingress controller | Traefik only |
| Chooses Traefik by | `ingressClassName: traefik` | `entryPoints: [web]` (Traefik is the only one reading it) |
| Matching | host + path (Prefix/Exact) | a rule expression: `Host()`, `PathPrefix()`, `Path()`, `Headers()`, `Method()`, `Query()`, combined with `&&`, `\|\|`, `!` |
| Middlewares | annotation string | a list on the route |
| Weighted split, TLS options | no / limited | yes |

**Rule matchers you'll use:** ``Host(`a.localhost`)``, ``PathPrefix(`/api`)``, ``Path(`/exact`)``,
``Method(`POST`)``, ``Header(`X-Env`, `canary`)``. Backticks are required inside the rule string.

**Priority:** when two routers match the same request, Traefik picks the one with the **longer
rule** (by character count) unless you set `priority:`. Step 12 runs into this.

```bash
kubectl apply -f day-07-traefik-ingress/traefik/middlewares.yaml
kubectl apply -f day-07-traefik-ingress/traefik/ingressroute-paths.yaml
kubectl -n apps get middlewares,ingressroutes

curl -s -i http://apps.localhost:8080/py/hello
#  HTTP/1.1 200 OK
#  X-Course: heyjob-training                      ← response-headers middleware
#  {"message":"Hello, world!","pod":"hello-py-...","served_by":"python"}   ← works now: Flask got /hello

curl -s http://apps.localhost:8080/go/hello; echo
#  {...,"path":"/hello",...}                       ← stripped: the app received /hello, not /go/hello
```

In the dashboard, open the router for `/py`: it lists its middlewares in order.

**Homework Exercise 2** (`/python`, `/java`, `/go` with StripPrefix) is the same thing for three
apps: see `HOMEWORK-ANSWERS.md`.

---

## Step 8. Rate limiting

`rateLimit` is a **token bucket**:

```
   bucket (capacity = burst)        refill: "average" tokens per second
   ┌───────────────────┐  ◀──────── + + +
   │ ● ● ● (3 tokens)  │
   └─────────┬─────────┘
             │  each request takes 1 token
             ▼
   token available → forwarded to the app (200)
   bucket empty    → rejected immediately with 429 Too Many Requests (nothing is queued)
```

- **`burst`** = how many requests can go through **at once** after a quiet moment.
- **`average`** = the steady rate the bucket refills (`period` defaults to 1 second).
- The limit is counted **per client IP** by default. Everything from your laptop comes from the same
  address (the Docker network gateway, `172.18.0.1`), so all your curls share one bucket.

The `/go` route above uses `rate-limit` (average 5, burst 10). Hammer it:

```bash
for i in $(seq 1 30); do
  curl -s -o /dev/null -w "%{http_code}\n" http://apps.localhost:8080/go/hello
done | sort | uniq -c
#  ~ 13-18 200       ← the 10 in the bucket + what refilled while the loop ran
#  ~ 12-17 429
```

The exact numbers depend on how fast your machine fires requests (each curl in Git Bash takes
roughly 50–100 ms). The *shape* is stable: a burst goes through, then mostly 429s, then recovery
after a pause.

```bash
curl -s -i http://apps.localhost:8080/go/hello | head -5     # while limited:
#  HTTP/1.1 429 Too Many Requests
#  Retry-After: 1                ← seconds a client should wait before retrying
#  X-Retry-In: 400.505997ms      ← Traefik's precise version: when the next token arrives
```

`kubectl -n apps delete ingressroute hello-paths-crd` before the homework (Exercise 2 claims
`apps.localhost/go` too).

**Homework Exercise 3** (average 2, burst 3, prove it) is in `HOMEWORK-ANSWERS.md`.

---

## Step 9. Basic auth

Protect the Java API with a username/password, without touching the Java code.

**1. Make the password file and the Secret** (nothing with the password goes into git):

```bash
HASH=$(openssl passwd -apr1 'S3cret-pass')       # hash the password, Apache "apr1" (MD5) format
printf 'admin:%s\n' "$HASH" > users.txt          # htpasswd format: user:hash, one per line
cat users.txt                                    # admin:$apr1$Xy...$Ab...   (hash, not the password)
kubectl -n apps create secret generic basic-auth --from-file=users=users.txt
#  creates Secret "basic-auth" with one key, "users", whose value is the file's content
rm users.txt                                     # don't leave it lying around
kubectl -n apps get secret basic-auth -o jsonpath='{.data.users}' | base64 -d; echo   # check: admin:$apr1$...
```

- `htpasswd` (from Apache) would make the same file, but it isn't in Git Bash; `openssl passwd -apr1`
  does the job.
- Kubernetes Secrets are only **base64-encoded**, not encrypted, so anyone who can read Secrets in
  the namespace can read the hash. Never commit it.
- **Key name matters:** the `basicAuth` middleware reads the key **`users`**.

**2. The route** (`day-07-traefik-ingress/traefik/ingressroute-auth.yaml`):

```yaml
kind: IngressRoute
metadata: {name: hello-java-secure, namespace: apps}
spec:
  entryPoints: [web]
  routes:
    - match: Host(`secure.localhost`)
      kind: Rule
      middlewares:
        - name: basic-auth          # defined in middlewares.yaml, points at Secret basic-auth
      services:
        - name: hello-java
          port: 80
```

```bash
kubectl apply -f day-07-traefik-ingress/traefik/middlewares.yaml      # (already applied in Step 7)
kubectl apply -f day-07-traefik-ingress/traefik/ingressroute-auth.yaml

curl -s -o /dev/null -w "%{http_code}\n" http://secure.localhost:8080/hello                     # 401
curl -s -o /dev/null -w "%{http_code}\n" -u admin:wrong http://secure.localhost:8080/hello      # 401
curl -s -u admin:S3cret-pass http://secure.localhost:8080/hello; echo                           # {"message":...,"served_by":"java",...}
curl -s -i http://secure.localhost:8080/hello | grep -i www-authenticate
#  Www-Authenticate: Basic realm="traefik"      ← this header makes a browser show a login box
```

`curl -u user:pass` sends the header `Authorization: Basic <base64 of user:pass>`. Basic auth over
plain HTTP sends the password **readable by anyone on the network** (base64 isn't encryption).
Always combine it with HTTPS (Step 12) outside a laptop.

Note that `hello-java.localhost` (Step 5) still reaches the same app **without** a password. Auth
is on the *route*, not the app. Protecting an app means protecting every route to it.

**Homework Exercise 4**: see `HOMEWORK-ANSWERS.md`.

---

## Step 10. An 80/20 traffic split

A **canary release**: send most users to the current version (v1) and a small share to the new one
(v2), watch v2's errors, then shift more traffic.

File: `day-07-traefik-ingress/traefik/weighted.yaml` has 6 objects:

1. **Deployment `hello-go-v1`**: the Go image with `APP_VERSION=v1`, labels `app: hello-go, version: v1`
2. **Deployment `hello-go-v2`**: the same image with `APP_VERSION=v2`, labels `app: hello-go, version: v2`
3. **Service `hello-go-v1`**: selector `app: hello-go, version: v1` (both labels must match)
4. **Service `hello-go-v2`**: selector `app: hello-go, version: v2`
5. **TraefikService `hello-go-weighted`**: the split:

```yaml
apiVersion: traefik.io/v1alpha1
kind: TraefikService                 # a Traefik-level "service" that combines other services
metadata:
  name: hello-go-weighted
  namespace: apps
spec:
  weighted:
    services:
      - name: hello-go-v1            # Kubernetes Service
        port: 80
        weight: 80                   # weights are RATIOS: 80:20 = 4:1 = 8:2
      - name: hello-go-v2
        port: 80
        weight: 20
```

6. **IngressRoute `hello-go-weighted`**: `Host(`canary.localhost`)` → the TraefikService:

```yaml
      services:
        - name: hello-go-weighted
          kind: TraefikService       # ← not a Kubernetes Service, Traefik's own object
```

Same image, two versions: the only difference is the env var, which is all you need to *see* which
version answered.

```bash
kubectl apply -f day-07-traefik-ingress/traefik/weighted.yaml
kubectl -n apps rollout status deploy/hello-go-v1 deploy/hello-go-v2

for i in $(seq 1 200); do curl -s http://canary.localhost:8080/hello; echo; done \
  | sed -E 's/.*"version":"([^"]+)".*/\1/' | sort | uniq -c
#   160 v1
#    40 v2
```

The pipeline: 200 requests → `sed` keeps only the version value from each JSON line →
`sort | uniq -c` counts each distinct value.

**Why exactly 160/40?** Traefik's `weighted` uses **smooth weighted round-robin**, which is
*deterministic*, not random. With weights 80/20 it repeats the pattern `v1 v1 v1 v1 v2` (spread
evenly), so one client sending requests one after another gets exactly 4:1. See it:

```bash
for i in $(seq 1 10); do curl -s http://canary.localhost:8080/hello | sed -E 's/.*"version":"([^"]+)".*/\1/'; echo -n " "; done; echo
#  v1 v1 v1 v1 v2 v1 v1 v1 v1 v2     (the starting point may be shifted)
```

The homework asks why it's "never exactly 80/20". In real life it's close but not exact, because the
counter is shared by everyone and runs per Traefik pod. Exercise 5 in `HOMEWORK-ANSWERS.md`
explains and measures that.

> **Label gotcha (real, verified):** the v1/v2 pods carry `app: hello-go`, and the original
> Service `hello-go` from `apps.yaml` selects **every pod with `app: hello-go`**. After applying
> `weighted.yaml`, `hello-go.localhost` balances over **three** pods (the original, v1 and v2):
> ```bash
> for i in $(seq 1 30); do curl -s http://hello-go.localhost:8080/; echo; done \
>   | sed -E 's/.*"pod":"([^"]+)".*/\1/' | sort | uniq -c
> #  10 hello-go-78d6...      10 hello-go-v1-8495...      10 hello-go-v2-75cb...
> ```
> A selector matches **any** pod that has those labels, even pods from a different Deployment.
> The fix would be a more specific selector on `hello-go` (e.g. add `track: stable`). Keep this in
> mind when a Service "randomly" returns the wrong version.

**Homework Exercise 5** (measure, change to 90/10, explain): see `HOMEWORK-ANSWERS.md`.

---

## Step 11. The debugging toolkit

Walk the chain from B3, from the outside in:

| # | Question | Command | Healthy answer |
|---|---|---|---|
| 1 | Is anything listening on 8080? | `curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8080/` | `404` (Traefik). `000` = nothing: Docker/cluster down, or wrong port |
| 2 | Is Traefik running? | `kubectl -n traefik get pods` | `1/1 Running` |
| 3 | Does my route exist? | `kubectl -n apps get ingress,ingressroute` | it's listed |
| 4 | Did Traefik **accept** it? | dashboard → HTTP → Routers, or `curl -s http://dashboard.localhost:8080/api/http/routers` | router listed, status `enabled` |
| 5 | Why not? | `kubectl -n traefik logs deploy/traefik \| grep ERR` | no errors for your route |
| 6 | Does the Service have the port I used? | `kubectl -n apps get svc <name> -o jsonpath='{.spec.ports}'` | `"port":80` |
| 7 | Are there Ready pods behind it? | `kubectl -n apps get endpoints <name>` | at least one `IP:8080` |
| 8 | What does the client see? | `curl -i` / `curl -v` | status line + headers |
| 9 | What did the app see? | `kubectl -n apps logs deploy/<app> --tail=5` | your request, with path and host |

**Reading the symptoms:**

| Symptom | Most likely cause |
|---|---|
| `000` / connection refused / hangs | Docker or cluster not running, or the wrong port; see Part E |
| `404 page not found` (plain text) | no router matched: wrong Host, wrong path, route not applied, or **Traefik rejected the route** (check logs) |
| 404 HTML from the app | routing works; the app doesn't have that path (forgot StripPrefix?) |
| `502 Bad Gateway` | router OK, but the pod refused the connection (wrong `targetPort`, app crashed) |
| `503 Service Unavailable` | router OK, but **no Ready endpoints** (pods not ready, selector matches nothing) |
| `401` | basic auth middleware: no or wrong credentials |
| `429` | rate limit |
| `301`/`308` with `Location: https://...` | a redirect middleware |

**Homework Exercise 6** (break the Service port, diagnose with three tools) is in
`HOMEWORK-ANSWERS.md`, with real output for each tool.

---

## Step 12. HTTPS with mkcert

### 12.1 The idea

For HTTPS the server needs a **certificate** (public, says "I am hello-java.localhost", signed by a
**certificate authority**) and the matching **private key** (secret). Browsers and curl trust a
certificate only if they trust the CA that signed it.

**mkcert** creates your own local CA, installs it into your laptop's trust store, and signs
certificates with it, so `https://hello-java.localhost:8443` is trusted on *your* machine (and only
on yours).

Traefik does **TLS termination**: it decrypts HTTPS at the front door and talks plain HTTP to the
app inside the cluster. The app doesn't change at all.

```
 laptop ──HTTPS (encrypted)──▶ :8443 → node :443 → Traefik "websecure" ──HTTP──▶ hello-java pod :8080
                                                   (has the cert + key)
```

### 12.2 Create the certificate and the Secret

```bash
mkcert -install                              # once per machine: create the local CA, add it to the trust store
                                             # (Windows shows a security prompt, answer Yes)
mkcert -CAROOT                               # where the CA lives (keep rootCA-key.pem private)
mkcert hello-java.localhost                  # → hello-java.localhost.pem (cert) + hello-java.localhost-key.pem (key)

kubectl -n apps create secret tls hello-java-tls \
  --cert=hello-java.localhost.pem --key=hello-java.localhost-key.pem
#  Secret type kubernetes.io/tls, with keys tls.crt and tls.key
rm hello-java.localhost*.pem                 # the cluster has them now; never commit keys
```

### 12.3 The routes

File: `heyjobs-labs/day07/traefik/tls-java.yaml` (my copy of the course's `ingressroute-tls.yaml`,
adapted for Java):

```yaml
kind: IngressRoute
metadata: {name: hello-java-tls, namespace: apps}
spec:
  entryPoints: [websecure]                # the HTTPS entrypoint (node 443 → laptop 8443)
  routes:
    - match: Host(`hello-java.localhost`)
      kind: Rule
      services:
        - name: hello-java
          port: 80                        # plain HTTP inside the cluster
  tls:
    secretName: hello-java-tls            # the cert/key Secret; Traefik picks it by hostname (SNI)
---
kind: IngressRoute
metadata: {name: hello-java-http-redirect, namespace: apps}
spec:
  entryPoints: [web]                      # plain HTTP...
  routes:
    - match: Host(`hello-java.localhost`)
      kind: Rule
      priority: 1000                      # ...must beat the Step 5 Ingress router for the same host
      middlewares:
        - name: https-redirect            # → 301 to https://hello-java.localhost:8443/...
      services:
        - name: hello-java                # required by the schema, never reached (the redirect answers first)
          port: 80
```

**Why `priority: 1000`?** The Step 5 Ingress already has a router for `hello-java.localhost` on
`web`, with the rule ``Host(`hello-java.localhost`) && PathPrefix(`/`)``. Traefik's default
priority is the **rule length**: the dashboard shows that router with priority **47**, and
``Host(`hello-java.localhost`)`` gets only **27**. So without `priority` the old router wins and
the redirect never happens (verified: `200 OK` without the line, `301` with it). The course's
`ingressroute-tls.yaml` has the same issue for `hello-py` if `ingress-host.yaml` is still applied.

**SNI** (Server Name Indication): the client sends the hostname at the start of the TLS handshake,
before anything is encrypted, so Traefik knows which certificate to present.

```bash
kubectl apply -f day-07-traefik-ingress/traefik/middlewares.yaml   # https-redirect (already applied)
kubectl apply -f heyjobs-labs/day07/traefik/tls-java.yaml

curl -s -i http://hello-java.localhost:8080/hello | head -3
#  HTTP/1.1 301 Moved Permanently
#  Location: https://hello-java.localhost:8443/hello

curl -s https://hello-java.localhost:8443/hello; echo
#  {"message":"Hello, world!","served_by":"java",...}     ← trusted: no -k needed, thanks to mkcert -install

curl -sL http://hello-java.localhost:8080/hello; echo      # -L follows the redirect: same answer
```

### 12.4 Prove who signed the certificate

On Windows, Git Bash's curl uses the Windows TLS library (Schannel), which **doesn't print**
certificate details in `curl -v`. Use openssl, which shows them on every platform:

```bash
echo | openssl s_client -connect 127.0.0.1:8443 -servername hello-java.localhost 2>/dev/null \
  | openssl x509 -noout -issuer -subject -dates
#  issuer=O=mkcert development CA, OU=<you>@<machine>, CN=mkcert <you>@<machine>
#  subject=O=mkcert development certificate, OU=<you>@<machine>
#  notBefore=... notAfter=...  (mkcert certs last a bit over 2 years)
```

- `-connect 127.0.0.1:8443`: where to connect; `-servername`: the SNI hostname to send
- `openssl x509 -noout -issuer`: print who signed it

On macOS/Linux, `curl -v https://hello-java.localhost:8443/hello 2>&1 | grep -i issuer` works too.

> Without mkcert you can test the wiring with a self-signed cert from openssl (this is how the
> verification run tested it) and `curl -k` (skip trust checks), but the homework wants a trusted
> mkcert certificate.

**Homework Exercise 7**: see `HOMEWORK-ANSWERS.md`.

---

# Part D: Stop, resume, clean up

| I want to... | Command |
|---|---|
| Pause for the day (keep everything) | quit Docker Desktop, or `docker stop ai-ops-training-control-plane` |
| Resume | start Docker Desktop / `docker start ai-ops-training-control-plane`, **wait 1–3 min**, then `kubectl get pods -A` |
| kubectl hangs or "connection refused" after a restart | `kind export kubeconfig --name ai-ops-training` (rewrites the API address in `~/.kube/config`) |
| Remove only today's routes | `kubectl -n apps delete ingress --all; kubectl -n apps delete ingressroute,middleware,traefikservice --all` |
| Remove the apps | `kubectl delete ns apps` (deletes everything inside it, Secrets included) |
| Remove Traefik | `helm uninstall traefik -n traefik; kubectl delete ns traefik` |
| Remove Traefik's CRDs too | `kubectl get crd -o name \| grep traefik.io \| xargs kubectl delete` (Helm never deletes CRDs on uninstall, to protect your data) |
| Remove the whole cluster | `kind delete cluster --name ai-ops-training` |
| Remove the mkcert CA from the laptop | `mkcert -uninstall` |

---

# Part E: Troubleshooting

| Problem | Check | Fix |
|---|---|---|
| `curl localhost:8080` → `404 page not found` | nothing to fix | Traefik works; use a routed hostname like `hello-go.localhost` |
| curl prints a PowerShell error or object table | you're in PowerShell | use Git Bash, or `curl.exe` |
| `000` / connection refused on 8080 | `docker ps` shows `0.0.0.0:8080->80/tcp`? | start Docker / the node container; if the mapping is missing, recreate the cluster from `kind-config.yaml` |
| `000` but the mapping is there | `kubectl -n traefik get pods` | Traefik not Running: `kubectl -n traefik describe pod ...`; is the `ingress-ready=true` label on the node? |
| Something else already uses 8080 | `netstat -ano \| grep ":8080 "` → PID → `tasklist //FI "PID eq <pid>"` | stop that program. Note: `wslrelay.exe` on `127.0.0.1:8080` is WSL forwarding a port from inside Linux; stop the WSL process that uses 8080 |
| kubectl: `Unable to connect to the server` | `docker ps` | cluster stopped: start it. Still failing after start: `kind export kubeconfig --name ai-ops-training` |
| kubectl talks to the wrong cluster | `kubectl config current-context` | `kubectl config use-context kind-ai-ops-training` |
| `helm install`: `additional properties ... not allowed` | chart version vs values file | use the adapted `heyjobs-labs/day07/traefik/values-kind.yaml`; see Step 4.3 |
| `helm install`: `cannot re-use a name that is still in use` | `helm list -A` | already installed: use `helm upgrade`, or uninstall first |
| Pod `ErrImagePull` / `ImagePullBackOff` | `kubectl -n apps describe pod` | `kind load docker-image <image> --name ai-ops-training` |
| Pod `0/1 Running` (not Ready) | readiness probe failing: `describe pod`, `logs` | app not listening on 8080, or wrong probe path |
| Route returns Traefik's 404 | dashboard routers + `kubectl -n traefik logs deploy/traefik \| grep ERR` | typo in host, missing backticks in `match`, Service port that doesn't exist, Middleware in another namespace |
| 502 | `kubectl -n apps get endpoints` | `targetPort` doesn't match the app's port |
| 503 | `kubectl -n apps get endpoints <svc>` is empty | selector doesn't match the pod labels, or pods aren't Ready |
| `https://...:8443` certificate error | `mkcert -install` done? Secret has the right host? | rerun `mkcert -install`, recreate the cert for the exact hostname |
| HTTP isn't redirected to HTTPS | another router for the same host wins | add `priority:` to the redirect route (Step 12.3) |
| HTTPS shows `CN=TRAEFIK DEFAULT CERT` | `kubectl -n traefik logs deploy/traefik \| grep ERR` → `Error configuring TLS error="secret apps/hello-java-tls does not exist"` | create the TLS Secret in the **same namespace** as the IngressRoute, with the exact name in `tls.secretName` |
| `openssl ... -subj "/O=..."` fails in Git Bash | Git Bash rewrote `/O=...` into a Windows path | prefix the command with `MSYS_NO_PATHCONV=1`, or write `-subj "//O=..."` |
| `kind create cluster` fails at `kubeadm init` with `connection refused` on :6443 | `docker info --format '{{.NCPU}} CPUs {{.MemTotal}}'`, `docker ps` | not enough CPU/RAM for Docker (another kind cluster running?). Stop other clusters (`docker stop <name>-control-plane`) or give Docker Desktop more memory, then retry |

---

# Part F: Cheat sheet

```bash
# Cluster
kind create cluster --config heyjobs-labs/day07/kind-config.yaml
kind load docker-image <img:tag> --name ai-ops-training
kind export kubeconfig --name ai-ops-training

# Traefik
helm repo add traefik https://traefik.github.io/charts && helm repo update
helm install traefik traefik/traefik -n traefik --create-namespace -f heyjobs-labs/day07/traefik/values-kind.yaml
kubectl -n traefik logs deploy/traefik --tail=20 -f        # -f = follow live
open http://dashboard.localhost:8080/dashboard/

# Routes
kubectl -n apps get ingress,ingressroute,middleware,traefikservice
kubectl -n apps describe ingress <name>
curl -s http://dashboard.localhost:8080/api/http/routers   # what Traefik really built (JSON)

# Testing
curl -i  <url>                                   # status line + headers
curl -v  <url>                                   # + connection details and request headers
curl -s -o /dev/null -w "%{http_code}\n" <url>   # just the status code
curl -u user:pass <url>                          # basic auth
curl -sL <url>                                   # follow redirects
for i in $(seq 1 N); do <curl>; done | sort | uniq -c     # count results
```

| Port | Where | What |
|---|---|---|
| 8080 | laptop | → node 80 → Traefik `web` (HTTP) |
| 8443 | laptop | → node 443 → Traefik `websecure` (HTTPS) |
| 80 / 443 | node | hostPorts of the Traefik pod |
| 8000 / 8443 | inside the Traefik pod | the `web` / `websecure` entrypoints |
| 80 | every app Service | `port`: what Ingress/IngressRoute backends use |
| 8080 | every app pod | `targetPort` / `containerPort`: where the apps listen |
