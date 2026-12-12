# Day 16 tutorial: secrets, part 2: where secrets live (OpenBao), how apps get them, and rotation

## Purpose

Day 14 was about keeping secrets *out* of code and images. Today is about where they go instead,
and how a running app gets them. You install **OpenBao** (the open-source fork of HashiCorp Vault)
as the central secret store, let the **External Secrets Operator (ESO)** copy one secret from
OpenBao into a Kubernetes Secret, hand it to an app **as a file**, and then **rotate** the password
while the app is running. The same secret given to a second app **as an environment variable**
shows the classic failure: that app keeps the old password until someone restarts it. In a real
company this is the daily reality of secrets: one audited store, least-privilege access per
service, and rotation that doesn't need a deploy. Afterwards you can set up that chain yourself
and explain each link.

What you'll be able to do:

- install OpenBao (dev mode) with Helm, and use its CLI through `kubectl exec`;
- write a **least-privilege policy** and bind it to a Kubernetes ServiceAccount (**Kubernetes auth**);
- install ESO and connect a namespace to OpenBao with a `SecretStore` and an `ExternalSecret`;
- deliver a secret as a mounted file vs an environment variable, and predict which survives a rotation;
- rotate a database password in PowerShell ([`rotate-db-password.ps1`](rotate-db-password.ps1))
  and measure how long each app is broken ([`watch-apps.ps1`](watch-apps.ps1)).

Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in
[`LEARNING.md`](LEARNING.md).

Checked on 2026-12-11 on Windows 10 + Docker Desktop, Helm v4.3.2, kind cluster
`kind-ai-ops-training`. **What I verified:** the chart versions the course pins exist and render
with the course values (`helm show chart` / `helm template`, nothing installed): **openbao chart
0.30.6 → image `quay.io/openbao/openbao:2.7.2`**, Services `openbao`, `openbao-internal`,
`openbao-ui`; **external-secrets chart 2.14.0 → app v2.14.0**. My PowerShell scripts are
syntax-checked. **Not run:** everything that changes the cluster (Steps 1–8), because other work was
using the same cluster that day. So every output below is ***expected (not run)***: either what the
course page shows, or what these tools normally print. Check your own output against it rather
than expecting an exact match. Two things I *did* check on the cluster (read-only): there is **no
`data` namespace yet** (Postgres from Day 4 isn't deployed on this cluster), and the image
**`hello-py-app:1.2` doesn't exist yet** (only 1.0/1.1). Steps 5 and 6 create both.

**All commands are for Windows PowerShell 5.1**, from the repo root (`C:\Workspace\aiops-training`).
**Use only generated, throwaway values.**

**Time:** about 3 hours. **Memory:** OpenBao (dev) ~128 MB, ESO ~150 MB, Postgres ~100 MB: fine
next to the Day 10 platform, if Nexus stays scaled to 0.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Install OpenBao](#step-1-install-openbao)
  - [Step 2. Policy, Kubernetes auth, and the first secret](#step-2-policy-auth-secret)
  - [Step 3. Install the External Secrets Operator](#step-3-install-eso)
  - [Step 4. SecretStores and ExternalSecrets](#step-4-stores)
  - [Step 5. Postgres, with its password from OpenBao](#step-5-postgres)
  - [Step 6. The app reads the password from a file](#step-6-file-app)
  - [Step 7. The same secret as an environment variable](#step-7-env-app)
  - [Step 8. Rotate](#step-8-rotate)
  - [Step 9. What a Kubernetes Secret really is](#step-9-k8s-secret)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- The Day 7 cluster with Traefik on 8080 (`kubectl config current-context` → `kind-ai-ops-training`).
- `helm` (`helm version` → v4.x here; v3.x works the same for these commands).
- `kind`, `docker`, `curl.exe`.
- Day 4's Postgres manifest (`day-04-data-services-and-appwrite/data/postgres.yaml`) and Day 2's
  Python app (`day-02-docker-basics/python-hello`). Its `api.py` already supports
  `PGPASSWORD_FILE`: it **re-reads the file on every new database connection**. That one detail is
  what makes Step 8 work.

## A1. The `bao` helper

All OpenBao commands run *inside* the OpenBao pod, with the dev root token. Define this once per
window (after Step 1):

```powershell
function bao { kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao @args }
```

| Piece | Meaning |
|---|---|
| `kubectl -n openbao exec -i openbao-0 --` | run a command in the pod `openbao-0`; `-i` passes stdin through, so you can pipe a file in |
| `env BAO_TOKEN=root BAO_ADDR=...` | set two variables for the `bao` CLI in the pod: the **dev root token** (`values-openbao.yaml`) and the local address (no TLS in dev mode) |
| `bao @args` | the OpenBao CLI with whatever you typed after `bao` |

The lesson writes the full `kubectl ... exec openbao-0 -- env ... bao ...` each time; the helper is
the same command, shorter.

## A2. PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `$NAME = ...`; `$env:NAME = '...'` for programs | Bash's `NAME=...` |
| 2 | No `&&` | Windows PowerShell 5.1 |
| 3 | **Never pass JSON or a string with `"` inside to `kubectl`/`bao` as an argument** (`kubectl patch -p '{"spec":...}'`) | PowerShell 5.1 strips the inner double quotes. Use a **file** (`--patch-file`, `@file`) or **pipe** the text in |
| 4 | Generate secrets with `[Security.Cryptography.RandomNumberGenerator]` and keep them in variables; don't type them | no secret in history or on screen |
| 5 | `curl.exe` for `*.localhost` URLs | `curl.exe` resolves `hello-py-secrets.localhost` itself; PowerShell's cmdlets don't |
| 6 | Bash scripts → `.ps1` ([`rotate-db-password.ps1`](rotate-db-password.ps1)) | the lesson itself says "run the script in WSL or Git Bash"; you don't need to |

---

# Part B: The ideas

## B1. Where secrets live

```
            ┌─────────── OpenBao (the source of truth) ───────────┐
            │  secret/hello-app/db  {username, password}          │  audited, versioned,
            │  policy hello-app: read secret/data/hello-app/*     │  access by policy
            └───────────────▲─────────────────────────────────────┘
                            │ ① ESO logs in as ServiceAccount apps/hello-app (Kubernetes auth)
                            │ ② reads hello-app/db every refreshInterval (30 s)
            ┌───────────────┴──────────────┐
            │ External Secrets Operator    │ ③ writes/updates the Kubernetes Secret
            └───────────────┬──────────────┘
                            ▼
     Secret apps/db-credentials {username, password}
         │                                   │
         ▼ mounted as files                  ▼ copied into env at container start
   hello-py-secrets: /etc/db/password   hello-py-env: $PGPASSWORD
   (file is updated in place: ~1 min)   (fixed until the pod restarts)
```

| Piece | Job | In a company |
|---|---|---|
| **OpenBao** | stores secrets, decides who may read what (policies), logs every access | HashiCorp Vault, AWS Secrets Manager, GCP Secret Manager, Azure Key Vault |
| **Kubernetes auth** | a pod proves who it is with its ServiceAccount token; OpenBao checks it with the API server and maps it to a **role** → policies | the same, or cloud IAM (IRSA, Workload Identity) |
| **ESO** | syncs store → Kubernetes Secret, on a schedule | the same; or the Vault Agent injector / CSI driver |
| **Kubernetes Secret** | how a pod receives the value (file or env) | the same |

## B2. Dev mode is not production

`values-openbao.yaml` runs OpenBao with `server.dev.enabled: true`: **in-memory storage** (a pod
restart loses every secret), **already unsealed**, a **well-known root token** (`root`), and **no
TLS**. Perfect for learning, unacceptable anywhere else. In production: persistent storage (Raft),
unseal keys / auto-unseal with a KMS, no root token in use, TLS everywhere.

## B3. KV version 2 paths

The `secret/` engine is **KV v2** (versioned). The CLI hides it, policies don't:

| You type | API path in the policy |
|---|---|
| `bao kv put secret/hello-app/db ...` / `bao kv get secret/hello-app/db` | `secret/data/hello-app/db` |
| `bao kv metadata get ...`, list, versions | `secret/metadata/hello-app/...` |

A policy for `secret/hello-app/*` (without `data/`) silently grants nothing.

## B4. File vs environment variable

An environment variable is copied into the process **once, when the container starts**. A mounted
Secret **volume** is a directory the kubelet keeps up to date (eventually: within its sync period,
about a minute), *if* the app re-reads the file. That's the whole of Step 8.

---

# Part C: The walkthrough

## Step 1. Install OpenBao

```powershell
cd C:\Workspace\aiops-training
helm repo add openbao https://openbao.github.io/openbao-helm
helm repo update
helm upgrade --install openbao openbao/openbao --version 0.30.6 -n openbao --create-namespace `
  -f day-16-secrets-management-openbao\openbao\values-openbao.yaml
kubectl -n openbao rollout status statefulset/openbao --timeout=180s
kubectl -n openbao get pods
```

Expected (not run; from the course page):

```
NAME        READY   STATUS    RESTARTS   AGE
openbao-0   1/1     Running   0          40s
```

| Piece | Meaning |
|---|---|
| `helm repo add NAME URL` | remember the chart repository under a short name |
| `helm upgrade --install openbao openbao/openbao` | install the chart `openbao` from repo `openbao` as release `openbao`, or upgrade it if it exists (safe to re-run) |
| `--version 0.30.6` | pin the chart (→ OpenBao v2.7.2, `quay.io/openbao/openbao:2.7.2`: I checked with `helm show chart`) |
| `-n openbao --create-namespace` | into namespace `openbao`, created if needed |
| `-f values-openbao.yaml` | our settings (below) |
| `rollout status statefulset/openbao` | wait until the pod is ready. It's a **StatefulSet** (stable name `openbao-0`) |

File: `day-16-secrets-management-openbao/openbao/values-openbao.yaml`

```yaml
server:
  dev:
    enabled: true            # dev mode: in-memory, unsealed, no TLS. LEARNING ONLY
    devRootToken: "root"     # the root token is literally "root" (used by every bao command today)
  resources:
    requests: {cpu: 50m, memory: 128Mi}
    limits: {memory: 256Mi}
injector:
  enabled: false             # no sidecar injector: ESO does the delivery instead
ui:
  enabled: true              # a web UI on the openbao-ui Service (port 8200)
```

Rendered, the chart creates (checked with `helm template`): a ServiceAccount `openbao`, a
**ClusterRoleBinding** giving it `system:auth-delegator` (that's what lets OpenBao ask the API
server "is this ServiceAccount token valid?" in Step 2), Services `openbao` (8200, the one ESO
uses: `http://openbao.openbao:8200`), `openbao-internal` (headless) and `openbao-ui`, and the
StatefulSet running `bao server -dev`.

Optional, the UI: `kubectl -n openbao port-forward svc/openbao-ui 8200:8200` in a second window, then
<http://localhost:8200>, token `root`.

## Step 2. Policy, auth, secret

Define the `bao` helper from Part A, then:

**The policy.** File: `day-16-secrets-management-openbao/openbao/policy-hello-app.hcl`

```hcl
# Least privilege: read-only access to the hello-app secrets and nothing else.
path "secret/data/hello-app/*" {          # the VALUES under secret/hello-app/ (KV v2: data/)
  capabilities = ["read"]                 # read only: no create, update, delete
}

path "secret/metadata/hello-app/*" {      # versions/metadata, and listing keys
  capabilities = ["read", "list"]
}
```

Everything not granted is denied: no path, no access.

```powershell
Get-Content -Raw day-16-secrets-management-openbao\openbao\policy-hello-app.hcl | bao policy write hello-app -
bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443
bao write auth/kubernetes/role/hello-app bound_service_account_names=hello-app bound_service_account_namespaces=apps policies=hello-app ttl=1h
bao write auth/kubernetes/role/postgres bound_service_account_names=postgres-eso bound_service_account_namespaces=data policies=hello-app ttl=1h
```

Expected (not run; from the course page):

```
Success! Uploaded policy: hello-app
Success! Enabled kubernetes auth method at: kubernetes/
Success! Data written to: auth/kubernetes/config
Success! Data written to: auth/kubernetes/role/hello-app
Success! Data written to: auth/kubernetes/role/postgres
```

| Command | What it does |
|---|---|
| `Get-Content -Raw FILE \| bao policy write hello-app -` | upload the policy; `-` = "read it from stdin". The course copies the file into the pod with `kubectl cp` first; piping skips that (and `kubectl cp` with Windows paths is fiddly: a `C:` looks like a pod name) |
| `bao auth enable kubernetes` | turn on the Kubernetes login method at `auth/kubernetes/` |
| `auth/kubernetes/config kubernetes_host=...` | where the API server is (from inside the cluster). OpenBao uses its own ServiceAccount token to verify other tokens (the auth-delegator binding from Step 1) |
| `auth/kubernetes/role/hello-app ...` | a **role**: "a token of ServiceAccount `hello-app` in namespace `apps` gets policy `hello-app`, for 1 hour" |
| `role/postgres` | the same policy for ServiceAccount `postgres-eso` in `data`: Postgres needs the same password |

(The lesson wraps the `config` line in `sh -c '...'`; that's not needed, there are no special
characters in it.)

**The first secret: a step the lesson's file guide doesn't show.** ESO can only sync what exists.
Generate a password, store it, print nothing:

```powershell
$alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
$bytes = New-Object byte[] 24; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$pw = -join ($bytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] })
bao kv put secret/hello-app/db username=app "password=$pw" | Out-Null
Remove-Variable pw, bytes
bao kv get -field=username secret/hello-app/db          # app   (only the username, never the password)
bao kv metadata get secret/hello-app/db                  # versions: 1
```

| Piece | Meaning |
|---|---|
| `RandomNumberGenerator` | the OS's cryptographic random source (Bash: `/dev/urandom`) |
| `$alphabet[$_ % 62]` | map each random byte to a letter/digit: safe inside SQL quotes and on command lines |
| `"password=$pw"` | one argument `password=...` with the value filled in |
| `\| Out-Null` | hide the output (it shows version info, not the value, but keep the habit) |
| `Remove-Variable pw` | forget it in this window |

## Step 3. Install ESO

Also missing from the file guide (`tools/versions.env` pins chart **2.14.0**):

```powershell
helm repo add external-secrets https://charts.external-secrets.io
helm repo update
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.14.0 `
  -n external-secrets --create-namespace --wait
kubectl -n external-secrets get pods
kubectl get crd externalsecrets.external-secrets.io -o jsonpath='{.spec.versions[*].name}'
```

Expected (not run): three pods `Running` (`external-secrets-...`, `...-cert-controller-...`,
`...-webhook-...`), and the API versions list includes **`v1`**, which `eso-stores.yaml` uses. If
`v1` is missing, the chart is older than the files expect.

`--wait`: Helm returns only when the pods are ready, so the webhook is up before Step 4 (otherwise
`kubectl apply` can fail with *"failed calling webhook"*).

## Step 4. Stores

```powershell
kubectl create namespace apps --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f day-04-data-services-and-appwrite\data\00-namespace.yaml          # namespace "data" (missing on my cluster)
kubectl apply -f day-16-secrets-management-openbao\openbao\eso-stores.yaml
kubectl -n apps get secretstore,externalsecret
kubectl -n apps get secret db-credentials
```

- `create namespace ... --dry-run=client -o yaml | kubectl apply -f -`: "create it if it doesn't
  exist", without an error if it does. The pipe works the same in PowerShell.
- The lesson only creates `apps`, but `eso-stores.yaml` also has objects in **`data`**, so without
  that namespace the apply fails (`namespaces "data" not found`).

File: `day-16-secrets-management-openbao/openbao/eso-stores.yaml` (no secret value in it):

```yaml
apiVersion: v1
kind: ServiceAccount
metadata: {name: hello-app, namespace: apps}         # the identity ESO logs in AS (role hello-app)
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: postgres-eso, namespace: data}      # same, for the data namespace (role postgres)
---
apiVersion: external-secrets.io/v1
kind: SecretStore                                    # HOW this namespace reaches OpenBao
metadata: {name: openbao, namespace: apps}
spec:
  provider:
    vault:                                           # OpenBao speaks Vault's API
      server: "http://openbao.openbao:8200"          # Service openbao in namespace openbao
      path: "secret"                                 # the KV engine's mount
      version: "v2"                                  # KV v2: ESO adds the data/ part itself
      auth:
        kubernetes:
          mountPath: "kubernetes"                    # auth/kubernetes/ from Step 2
          role: "hello-app"
          serviceAccountRef: {name: hello-app}       # ESO requests a token for THIS ServiceAccount
---
# (the same SecretStore in namespace data, role postgres, SA postgres-eso)
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret                                 # WHAT to copy, and how often
metadata: {name: db-credentials, namespace: apps}
spec:
  refreshInterval: 30s                               # re-read OpenBao every 30 s
  secretStoreRef: {name: openbao, kind: SecretStore}
  target: {name: db-credentials, creationPolicy: Owner}    # create Secret db-credentials, owned by ESO
  data:
    - {secretKey: username, remoteRef: {key: hello-app/db, property: username}}   # Secret key ← OpenBao field
    - {secretKey: password, remoteRef: {key: hello-app/db, property: password}}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: postgres-credentials, namespace: data}
spec:
  refreshInterval: 30s
  secretStoreRef: {name: openbao, kind: SecretStore}
  target: {name: postgres-credentials, creationPolicy: Owner}
  data:
    - {secretKey: POSTGRES_PASSWORD, remoteRef: {key: hello-app/db, property: password}}   # the key Day 4's postgres.yaml expects
```

Expected (not run):

```
NAME                                     AGE   STATUS   CAPABILITIES   READY
secretstore.external-secrets.io/openbao  10s   Valid    ReadWrite      True

NAME                                                REFRESH INTERVAL   STATUS         READY
externalsecret.external-secrets.io/db-credentials   30s                SecretSynced   True

NAME             TYPE     DATA   AGE
db-credentials   Opaque   2      8s
```

`STATUS SecretSynced` + `DATA 2` = it worked. Anything else: `kubectl -n apps describe externalsecret
db-credentials`, and read the **Events** at the bottom (Part E lists the usual ones).

## Step 5. Postgres

Postgres takes its password from the Secret `postgres-credentials` (Day 4's `postgres.yaml`), which
ESO now creates from OpenBao:

```powershell
kubectl -n data get externalsecret,secret                      # postgres-credentials: SecretSynced
kubectl apply -f day-04-data-services-and-appwrite\data\postgres.yaml
kubectl -n data rollout status statefulset/postgres --timeout=180s
kubectl -n data exec postgres-0 -- psql -U app -d app -c 'select 1'
```

Two traps if Postgres existed before (it doesn't on my cluster):

- **An old PVC keeps the old password.** `POSTGRES_PASSWORD` is only read when the data directory
  is **empty** (first start). With Day 4's PVC still there, the database keeps its old password
  and the app's logins fail. Either delete the PVC (`kubectl -n data delete pvc data-postgres-0`,
  losing the data) or set the password once to the one in OpenBao (the rotation script, Step 8, does
  exactly that).
- **A hand-made `postgres-credentials` Secret from Day 4.** With `creationPolicy: Owner`, ESO
  expects to own the Secret; delete the old one first and let ESO create it.

## Step 6. File app

The app image with `PGPASSWORD_FILE` support, as version 1.2, loaded into kind:

```powershell
cd C:\Workspace\aiops-training
docker build -f day-02-docker-basics\python-hello\Dockerfile.app -t hello-py-app:1.2 day-02-docker-basics\python-hello
kind load docker-image hello-py-app:1.2 --name ai-ops-training
kubectl apply -f day-16-secrets-management-openbao\openbao\hello-py-secrets.yaml
kubectl -n apps rollout status deploy/hello-py-secrets --timeout=120s
curl.exe -s http://hello-py-secrets.localhost:8080/greetings          # {"greetings":[]}
curl.exe -s -X POST "http://hello-py-secrets.localhost:8080/greetings?name=Ada"
#  {"message":"Hello, Ada!","stored":"postgres"}
```

| Piece | Meaning |
|---|---|
| `docker build -f FILE -t TAG CONTEXT` | build the REST API image (gunicorn + `api.py`) |
| `kind load docker-image ...` | copy the image into the kind node, so `imagePullPolicy: IfNotPresent` finds it without a registry |
| `curl.exe -X POST "...?name=Ada"` | store a greeting: proves the app logged in to Postgres. The URL is in double quotes because of `?`; no JSON, so no quoting trap |

File: `day-16-secrets-management-openbao/openbao/hello-py-secrets.yaml`, the part that matters:

```yaml
    spec:
      serviceAccountName: hello-app              # not needed for the file itself; matches the identity story
      containers:
        - name: hello-py
          image: hello-py-app:1.2
          env:
            - {name: PGHOST, value: postgres.data}             # Service postgres in namespace data
            - {name: PGDATABASE, value: app}
            - {name: PGUSER, value: app}
            - {name: PGPASSWORD_FILE, value: /etc/db/password} # WHERE the password is, not the password
          readinessProbe: {httpGet: {path: /healthz, port: 8080}, periodSeconds: 5}
          volumeMounts:
            - {name: db, mountPath: /etc/db, readOnly: true}   # each Secret key becomes a file: /etc/db/password, /etc/db/username
      volumes:
        - name: db
          secret: {secretName: db-credentials}                 # the Secret ESO keeps in sync
# + a Service (80 → 8080) and an Ingress for hello-py-secrets.localhost (Traefik)
```

And in `api.py`:

```python
def _connect():
    password_file = os.environ.get("PGPASSWORD_FILE")
    if password_file:
        with open(password_file, encoding="utf-8") as handle:       # read on EVERY new connection
            return psycopg2.connect(password=handle.read().strip())
    return psycopg2.connect()                                      # else libpq reads PGPASSWORD (env)
```

## Step 7. Env app

```powershell
kubectl apply -f day-16-secrets-management-openbao\openbao\hello-py-env-secret.yaml
kubectl -n apps rollout status deploy/hello-py-env --timeout=120s
curl.exe -s -o NUL -w "%{http_code}`n" http://hello-py-env.localhost:8080/greetings         # 200
```

The only difference from Step 6:

```yaml
          env:
            - name: PGPASSWORD                                   # the VALUE, copied in at container start
              valueFrom: {secretKeyRef: {name: db-credentials, key: password}}
```

## Step 8. Rotate

Start the watcher in a **second** PowerShell window (it loops until Ctrl+C):

```powershell
cd C:\Workspace\aiops-training
.\heyjobs-labs\day16\watch-apps.ps1 | Tee-Object -FilePath $HOME\day16-timeline.txt
#  14:02:10  secrets(file)=200   env=200
#  14:02:12  secrets(file)=200   env=200
```

In the first window, rotate:

```powershell
.\heyjobs-labs\day16\rotate-db-password.ps1
#  rotated at 13:02:15Z: Postgres and OpenBao now hold the new password.
```

What [`rotate-db-password.ps1`](rotate-db-password.ps1) does (the PowerShell version of the
course's `rotate-db-password.sh`):

| Step | Command | Effect |
|---|---|---|
| 1 | 24 random letters/digits into `$newPassword` | never printed |
| 2 | `kubectl -n data exec postgres-0 -- psql ... -c "ALTER USER app WITH PASSWORD '...';"` | **Postgres** changes now: new logins with the old password fail |
| 3 | `kubectl -n openbao exec openbao-0 -- env ... bao kv put secret/hello-app/db username=app "password=..."` | **OpenBao** gets version 2 |
| 4 | print the UTC time | the start of your timeline |

The SQL has only single quotes inside a double-quoted PowerShell string, so nothing is stripped.

**Expected timeline (not run):**

```
14:02:14  secrets(file)=200   env=200
14:02:16  secrets(file)=500 <- changed   env=500 <- changed     ← Postgres rejects the old password
...                                                               ← ESO refreshes within 30 s → Secret updated
...                                                               ← kubelet updates the mounted file (up to ~1 min more)
14:03:10  secrets(file)=200 <- changed   env=500                ← the file app recovers BY ITSELF
14:05:00  secrets(file)=200   env=500                           ← the env app never does
```

The file app is broken for **(time to ESO's next refresh, ≤ 30 s) + (kubelet sync, often 30–90 s)**.
The env app stays broken: its `PGPASSWORD` was copied at start. Fix it by hand:

```powershell
kubectl -n apps rollout restart deploy/hello-py-env
kubectl -n apps rollout status deploy/hello-py-env
```

(Homework 4 removes the need for that.)

Why both apps return 500 and not a friendly error: `/greetings` opens a database connection and the
login exception isn't caught, so gunicorn answers *Internal Server Error*. `/readyz` would say
`{"database":"unavailable"}` with 503.

## Step 9. What a Kubernetes Secret really is

```powershell
kubectl -n apps get secret db-credentials -o jsonpath='{.data.username}'
#  YXBw
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('YXBw'))
#  app
```

`data` values are **base64**, which is an encoding, not encryption: anyone allowed to `get secrets`
in the namespace can read them. Protect them with RBAC (who may read Secrets) and encryption at rest
in etcd. OpenBao adds what Kubernetes doesn't have: per-secret policies, an audit log, versions, and
rotation in one place. (I decoded the *username* on purpose; do the same with the password only if
you must, and don't paste it anywhere.)

---

# Part D: Clean up

```powershell
kubectl -n apps delete -f day-16-secrets-management-openbao\openbao\hello-py-env-secret.yaml
kubectl -n apps delete -f day-16-secrets-management-openbao\openbao\hello-py-secrets.yaml
kubectl delete -f day-16-secrets-management-openbao\openbao\eso-stores.yaml
kubectl delete -f day-04-data-services-and-appwrite\data\postgres.yaml      # the PVC stays; delete it too to drop the data
helm uninstall external-secrets -n external-secrets
helm uninstall openbao -n openbao                                           # dev mode: every secret is gone with it
kubectl delete namespace openbao external-secrets
Remove-Item $HOME\day16-timeline.txt -ErrorAction SilentlyContinue           # after you've copied what you need
```

**Don't** delete the `apps` namespace: `hello-py`, `hello-java` and `hello-go` from earlier days live
there. Days 19, 20 and 29 use files from today; if you continue soon, keep OpenBao and ESO running.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `The term 'bao' is not recognized` | the helper isn't defined in this window | paste the `function bao {...}` line from Part A |
| `error: unable to upgrade connection: container not found` | `openbao-0` not ready yet | `kubectl -n openbao rollout status statefulset/openbao` |
| All secrets gone after an OpenBao restart | dev mode stores in memory | re-run Step 2 (policy, auth, roles, `kv put`); ESO keeps the *old* Kubernetes Secret until then |
| `namespaces "data" not found` when applying `eso-stores.yaml` | the lesson only creates `apps` | `kubectl apply -f day-04-data-services-and-appwrite\data\00-namespace.yaml` |
| `failed calling webhook "validate.secretstore.external-secrets.io"` | ESO's webhook not ready yet | wait (`--wait` on the helm install), apply again |
| `no matches for kind "SecretStore" in version "external-secrets.io/v1"` | ESO not installed, or an old chart | Step 3, chart 2.14.0 |
| SecretStore `InvalidProviderConfig` / `permission denied` on login | role name, SA name or namespace don't match the role's `bound_*`; or auth config missing | `bao read auth/kubernetes/role/hello-app`; compare with the SecretStore |
| ExternalSecret `SecretSyncedError` ... `403 permission denied` | the policy doesn't cover the path (forgot `data/`?) | `bao policy read hello-app`; KV v2 needs `secret/data/...` |
| ExternalSecret error `... secret does not exist` / `could not get secret data` | `secret/hello-app/db` was never written | the `kv put` in Step 2 |
| App 500, Postgres log `password authentication failed for user "app"` | Postgres and OpenBao disagree (old PVC, or a half-done rotation) | run `rotate-db-password.ps1` once: it sets both |
| The file app never recovers after rotation | `subPath` mount (never updated), or the app caches the password | mount the whole Secret (no `subPath`); re-read per connection |
| `ImagePullBackOff` for `hello-py-app:1.2` | not loaded into kind | `kind load docker-image hello-py-app:1.2 --name ai-ops-training` |
| `kubectl patch ... -p '{"spec":...}'`: `invalid character 's' looking for beginning of object key string` | PowerShell 5.1 stripped the inner `"` | `--patch-file FILE` (e.g. [`refresh-10s.yaml`](refresh-10s.yaml)) |
| `kubectl cp C:\...\file openbao-0:/tmp/x` fails or copies into a weird place | the `C:` looks like a pod name to `kubectl cp` | use a relative path, or pipe the file: `Get-Content -Raw FILE \| bao policy write NAME -` |
| `rotate-db-password.ps1 cannot be loaded` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `bash rotate-db-password.sh` starts something odd or fails | `bash` in PowerShell = WSL | use the `.ps1` |

---

# Part F: Cheat sheet

```powershell
# OpenBao
helm upgrade --install openbao openbao/openbao --version 0.30.6 -n openbao --create-namespace -f day-16-secrets-management-openbao\openbao\values-openbao.yaml
function bao { kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao @args }
Get-Content -Raw POLICY.hcl | bao policy write NAME -
bao policy read NAME
bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443
bao write auth/kubernetes/role/ROLE bound_service_account_names=SA bound_service_account_namespaces=NS policies=NAME ttl=1h
bao kv put secret/PATH key=value "password=$pw"
bao kv get -field=username secret/PATH
bao kv metadata get secret/PATH

# ESO
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.14.0 -n external-secrets --create-namespace --wait
kubectl -n apps get secretstore,externalsecret
kubectl -n apps describe externalsecret db-credentials          # Events at the bottom
kubectl -n apps patch externalsecret db-credentials --type merge --patch-file heyjobs-labs\day16\refresh-10s.yaml

# rotation
.\heyjobs-labs\day16\watch-apps.ps1 | Tee-Object -FilePath $HOME\day16-timeline.txt     # window 2
.\heyjobs-labs\day16\rotate-db-password.ps1                                              # window 1
kubectl -n apps rollout restart deploy/hello-py-env

# a random secret without seeing it
$a='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'; $b=New-Object byte[] 24
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b); $pw = -join ($b | ForEach-Object { $a[$_ % 62] })
```
