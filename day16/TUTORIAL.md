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
- rotate a database password from the Command Prompt
  ([`cmd\rotate-db-password.cmd`](cmd/rotate-db-password.cmd)) and measure how long each app is
  broken ([`cmd\watch-apps.cmd`](cmd/watch-apps.cmd)).

Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md) (still written for
PowerShell; the cmd scripts here do the same jobs as the `.ps1` files it names). My reference notes
are in [`LEARNING.md`](LEARNING.md).

**All commands are for the Windows Command Prompt (`cmd.exe`).** No PowerShell, no Git Bash. Open
it with **Start → type `cmd` → Command Prompt**. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says otherwise. **Use only generated, throwaway
values.**

Checked on 2026-12-17 on Windows 10 + Docker Desktop, in `cmd.exe`, Helm v4, kind cluster
`kind-ai-ops-training`, jq 1.8. **Run for real, outputs below are real:** every step, 1 to 9:
OpenBao chart 0.30.6 (OpenBao 2.7.2), the policy, Kubernetes auth and roles, ESO chart 2.14.0,
both SecretStores and ExternalSecrets syncing, Postgres from Day 4 with its password from OpenBao,
`hello-py-app:1.2` built and loaded into kind, both apps answering, a **real rotation** with the
timeline measured by `watch-apps.cmd`, and the env app's restart.

**Two problems found in the lesson and worked around:**

- `kubectl rollout status statefulset/openbao` fails with *"rollout status is only available for
  RollingUpdate strategy type"*: the chart uses `updateStrategy: OnDelete`. Wait for the pod with
  `kubectl wait` instead (Step 1).
- Postgres's readiness probe can pass while the image is still doing its first-start setup, so the
  first `psql` right after `rollout status` may fail with *"the database system is shutting
  down"*. Wait 10 seconds and run it again (Step 5).

**Time:** about 3 hours. **Memory:** OpenBao (dev) ~128 MB, ESO ~150 MB, Postgres ~100 MB: fine
next to the Day 10 platform.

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
- `kind`, `docker`, `curl.exe` (built into Windows 10), `jq` (`winget install jqlang.jq`, from Day 15).
- Day 4's Postgres manifest (`day-04-data-services-and-appwrite\data\postgres.yaml`) and Day 2's
  Python app (`day-02-docker-basics\python-hello`). Its `api.py` already supports
  `PGPASSWORD_FILE`: it **re-reads the file on every new database connection**. That one detail is
  what makes Step 8 work.

## A1. The helpers in `heyjobs-labs\day16\cmd`

cmd has no functions, so each helper is a small batch file. Put the folder on `PATH` **once per
Command Prompt window**:

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day16\cmd
```

| File | What it does |
|---|---|
| [`bao.cmd`](cmd/bao.cmd) | `kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao %*`: the OpenBao CLI, run inside the pod |
| [`new-db-secret.cmd`](cmd/new-db-secret.cmd) | stores a new random password at `secret/hello-app/db` (Step 2). The password is made **inside the pod** and never reaches your window |
| [`rotate-db-password.cmd`](cmd/rotate-db-password.cmd) | the course's `rotate-db-password.sh`: new password into Postgres, then OpenBao (Step 8) |
| [`watch-apps.cmd`](cmd/watch-apps.cmd) | every ~2 s, the HTTP status of both apps, with `<- changed` marks (Step 8) |

The `bao.cmd` line, piece by piece:

| Piece | Meaning |
|---|---|
| `kubectl -n openbao exec -i openbao-0 --` | run a command in the pod `openbao-0`; `-i` passes stdin through, so `bao policy write NAME - < FILE` works |
| `env BAO_TOKEN=root BAO_ADDR=...` | set two variables for the `bao` CLI **in the pod**: the **dev root token** (`values-openbao.yaml`) and the local address (no TLS in dev mode) |
| `bao %*` | the OpenBao CLI with everything you typed after `bao` (`%*` = all arguments of the batch file) |

The lesson writes the full `kubectl ... exec openbao-0 -- env ... bao ...` each time; the helper is
the same command, shorter.

## A2. Command Prompt rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `set NAME=value` (no spaces around `=`), read with `%NAME%`; `set NAME=` removes it | Bash's `NAME=...` |
| 2 | Check the exit code on the **next line**: `echo exit code: %ERRORLEVEL%` | on the same line, cmd fills `%ERRORLEVEL%` in before the command runs |
| 3 | **Double quotes only**: `-o jsonpath="{.data.username}"`, `-c "select 1"` | cmd passes `'...'` through *with* the quotes |
| 4 | Feed a file to a command with `<`: `bao policy write hello-app - < FILE.hcl` | Bash's `cat FILE \| cmd` works too (`type FILE \| cmd`), but `<` is shorter |
| 5 | **Never type a secret**, and don't make it in cmd: `%RANDOM%` is not random enough for a password. Let `/dev/urandom` in a pod make it (`new-db-secret.cmd`, `rotate-db-password.cmd`) | no secret in history or on screen |
| 6 | `curl.exe` for `*.localhost` URLs | it resolves `hello-py-secrets.localhost` to 127.0.0.1 by itself |
| 7 | Background a command with `start "TITLE" /min COMMAND`, or just use a **second** Command Prompt window | the lesson's `... &` means "background" in Bash; in cmd `&` means "then run the next command" |
| 8 | Continue a long command on the next line with `^` at the end | Bash uses `\` |
| 9 | Bash scripts → `.cmd` files in `day16\cmd` | the lesson says "run the script in WSL or Git Bash"; you don't need to |

| Lesson (Bash) | Command Prompt |
|---|---|
| `kubectl cp policy.hcl openbao/openbao-0:/tmp/` then `bao policy write hello-app /tmp/policy.hcl` | `bao policy write hello-app - < ...\policy-hello-app.hcl` |
| `NEW=$(tr -dc 'A-Za-z0-9' < /dev/urandom \| head -c 24)` | done in the pod by `new-db-secret.cmd` / `rotate-db-password.cmd` |
| `bash rotate-db-password.sh` | `rotate-db-password.cmd` |
| `-o jsonpath='{.data.username}' \| base64 -d` | `-o json \| jq -r ".data.username \| @base64d"` |
| `watch -n 2 curl ...` | `watch-apps.cmd` |
| `rm -f file` | `del file 2>nul` |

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

```bat
cd /d C:\Workspace\aiops-training
helm repo add openbao https://openbao.github.io/openbao-helm
helm repo update openbao
helm upgrade --install openbao openbao/openbao --version 0.30.6 -n openbao --create-namespace ^
  -f day-16-secrets-management-openbao\openbao\values-openbao.yaml
kubectl -n openbao wait --for=condition=Ready pod/openbao-0 --timeout=180s
kubectl -n openbao get pods
```

Output (real; the Helm NOTES shortened):

```
"openbao" has been added to your repositories
...Successfully got an update from the "openbao" chart repository
Release "openbao" does not exist. Installing it now.
NAME: openbao
NAMESPACE: openbao
STATUS: deployed
REVISION: 1
...
pod/openbao-0 condition met
NAME        READY   STATUS    RESTARTS   AGE
openbao-0   1/1     Running   0          83s
```

| Piece | Meaning |
|---|---|
| `helm repo add NAME URL` | remember the chart repository under a short name |
| `helm repo update openbao` | download its current chart list (only this repo: faster) |
| `helm upgrade --install openbao openbao/openbao` | install the chart `openbao` from repo `openbao` as release `openbao`, or upgrade it if it exists (safe to re-run) |
| `--version 0.30.6` | pin the chart (→ OpenBao v2.7.2, `quay.io/openbao/openbao:2.7.2`) |
| `-n openbao --create-namespace` | into namespace `openbao`, created if needed |
| `-f values-openbao.yaml` | our settings (below) |
| `^` | the command continues on the next line |
| `kubectl wait --for=condition=Ready pod/openbao-0` | block until the pod is ready (up to 180 s) |

**Why not `rollout status` like the lesson?** I ran it and got:

```
error: rollout status is only available for RollingUpdate strategy type
```

The chart's StatefulSet uses `updateStrategy: OnDelete` (check:
`kubectl -n openbao get statefulset openbao -o jsonpath="{.spec.updateStrategy.type}"` →
`OnDelete`): Vault-style servers are updated by deleting pods one at a time, by hand, so
`rollout status` has nothing to follow. `kubectl wait` on the pod does the same job.

File: `day-16-secrets-management-openbao\openbao\values-openbao.yaml`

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

The chart creates a ServiceAccount `openbao`, a **ClusterRoleBinding** giving it
`system:auth-delegator` (that's what lets OpenBao ask the API server "is this ServiceAccount token
valid?" in Step 2), Services `openbao` (8200, the one ESO uses: `http://openbao.openbao:8200`),
`openbao-internal` (headless) and `openbao-ui`, and the StatefulSet running `bao server -dev`.

Optional, the UI: in a **second** Command Prompt window run
`kubectl -n openbao port-forward svc/openbao-ui 8200:8200`, then open <http://localhost:8200>,
token `root`. Stop it with Ctrl+C.

## Step 2. Policy, auth, secret

Put the helpers on `PATH` (Part A1), then:

**The policy.** File: `day-16-secrets-management-openbao\openbao\policy-hello-app.hcl`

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

```bat
bao policy write hello-app - < day-16-secrets-management-openbao\openbao\policy-hello-app.hcl
bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443
bao write auth/kubernetes/role/hello-app bound_service_account_names=hello-app bound_service_account_namespaces=apps policies=hello-app ttl=1h
bao write auth/kubernetes/role/postgres bound_service_account_names=postgres-eso bound_service_account_namespaces=data policies=hello-app ttl=1h
```

Output (real):

```
Success! Uploaded policy: hello-app
Success! Enabled kubernetes auth method at: kubernetes/
Success! Data written to: auth/kubernetes/config
Success! Data written to: auth/kubernetes/role/hello-app
Success! Data written to: auth/kubernetes/role/postgres
```

| Command | What it does |
|---|---|
| `bao policy write hello-app - < FILE` | upload the policy; `-` = "read it from stdin", and `< FILE` makes the file stdin. The course copies the file into the pod with `kubectl cp` first; this skips that (and `kubectl cp` with Windows paths is fiddly: a `C:` looks like a pod name) |
| `bao auth enable kubernetes` | turn on the Kubernetes login method at `auth/kubernetes/` |
| `auth/kubernetes/config kubernetes_host=...` | where the API server is (from inside the cluster). OpenBao uses its own ServiceAccount token to verify other tokens (the auth-delegator binding from Step 1) |
| `auth/kubernetes/role/hello-app ...` | a **role**: "a token of ServiceAccount `hello-app` in namespace `apps` gets policy `hello-app`, for 1 hour" |
| `role/postgres` | the same policy for ServiceAccount `postgres-eso` in `data`: Postgres needs the same password |

(The lesson wraps the `config` line in `sh -c '...'`; that's not needed, there are no special
characters in it.)

Check what OpenBao stored: `bao policy read hello-app` prints the policy back.

**The first secret: a step the lesson's file guide doesn't show.** ESO can only sync what exists.
Generate a password, store it, print nothing:

```bat
new-db-secret
bao kv get -field=username secret/hello-app/db
bao kv metadata get secret/hello-app/db
```

Output (real; `kv get` prints `app` with no newline, so the next output starts on the same line in
your window):

```
stored secret/hello-app/db: username=app, password=24 random letters/digits (not shown)
app
======= Metadata Path =======
secret/metadata/hello-app/db

============ Metadata ============
Key                         Value
---                         -----
created_time                2026-12-17T21:20:22.735004476Z
current_version             1
...
====== Version 1 ======
Key              Value
---              -----
created_time     2026-12-17T21:20:22.735004476Z
deletion_time    n/a
destroyed        false
```

What [`new-db-secret.cmd`](cmd/new-db-secret.cmd) runs:

```bat
kubectl -n openbao exec openbao-0 -- sh -c "BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao kv put secret/hello-app/db username=app password=$(LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 24) > /dev/null"
```

| Piece | Meaning |
|---|---|
| `sh -c "..."` | run the whole quoted text as a shell command **inside the pod**. cmd sees one argument in double quotes and leaves `$( )`, `<`, `\|` and `>` alone |
| `tr -dc A-Za-z0-9 < /dev/urandom` | keep only letters and digits from the kernel's cryptographic random stream: safe inside SQL quotes and on command lines |
| `head -c 24` | the first 24 of them |
| `password=$(...)` | the shell in the pod puts the 24 characters there; they never leave the pod |
| `> /dev/null` | hide `kv put`'s output (version info, not the value, but keep the habit) |

`bao kv get -field=username` prints only that one field. Never ask for `-field=password` on screen.
To check the password is there without seeing it, count its characters in the pod:
`kubectl -n openbao exec openbao-0 -- sh -c "BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao kv get -field=password secret/hello-app/db | wc -c"` → `24`.

## Step 3. Install ESO

Also missing from the file guide (`tools/versions.env` pins chart **2.14.0**):

```bat
helm repo add external-secrets https://charts.external-secrets.io
helm repo update external-secrets
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.14.0 ^
  -n external-secrets --create-namespace --wait
kubectl -n external-secrets get pods
kubectl get crd externalsecrets.external-secrets.io -o jsonpath="{.spec.versions[*].name}"
```

Output (real, shortened):

```
Release "external-secrets" does not exist. Installing it now.
NAME: external-secrets
NAMESPACE: external-secrets
STATUS: deployed
...
NAME                                                READY   STATUS    RESTARTS   AGE
external-secrets-76ccc4969-dpsrs                    1/1     Running   0          3m29s
external-secrets-cert-controller-6f58665688-66bgh   1/1     Running   0          3m29s
external-secrets-webhook-745bbf55b6-895wk           1/1     Running   0          3m29s
v1 v1beta1
```

The API versions include **`v1`**, which `eso-stores.yaml` uses. If `v1` is missing, the chart is
older than the files expect.

- `--wait`: Helm returns only when the pods are ready (here it took about 3 minutes, mostly image
  downloads), so the webhook is up before Step 4. Otherwise `kubectl apply` can fail with
  *"failed calling webhook"*.
- `-o jsonpath="{...}"`: in **double** quotes. The lesson's single quotes would reach kubectl as
  part of the template.

## Step 4. Stores

```bat
kubectl create namespace apps --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f day-04-data-services-and-appwrite\data\00-namespace.yaml
kubectl apply -f day-16-secrets-management-openbao\openbao\eso-stores.yaml
```

Output (real):

```
namespace/apps configured
namespace/data created
serviceaccount/hello-app created
serviceaccount/postgres-eso created
secretstore.external-secrets.io/openbao created
secretstore.external-secrets.io/openbao created
externalsecret.external-secrets.io/db-credentials created
externalsecret.external-secrets.io/postgres-credentials created
```

- `create namespace ... --dry-run=client -o yaml | kubectl apply -f -`: "create it if it doesn't
  exist", without an error if it does. The pipe works the same in cmd. (`apps` already existed
  here, so: `configured`.)
- The lesson only creates `apps`, but `eso-stores.yaml` also has objects in **`data`**, so without
  that namespace the apply fails (`namespaces "data" not found`). Day 4's `00-namespace.yaml`
  creates it.

Wait about 15 seconds, then:

```bat
kubectl -n apps get secretstore,externalsecret
kubectl -n apps get secret db-credentials
kubectl -n data get externalsecret,secret
```

Output (real):

```
NAME                                      AGE   STATUS   CAPABILITIES   READY
secretstore.external-secrets.io/openbao   22s   Valid    ReadWrite      True

NAME                                                STORETYPE     STORE     REFRESH INTERVAL   STATUS         READY   LAST SYNC
externalsecret.external-secrets.io/db-credentials   SecretStore   openbao   30s                SecretSynced   True    20s
NAME             TYPE     DATA   AGE
db-credentials   Opaque   2      19s
NAME                                                      STORETYPE     STORE     REFRESH INTERVAL   STATUS         READY   LAST SYNC
externalsecret.external-secrets.io/postgres-credentials   SecretStore   openbao   30s                SecretSynced   True    19s

NAME                          TYPE     DATA   AGE
secret/postgres-credentials   Opaque   1      15s
```

`STATUS SecretSynced` + `DATA 2` = it worked. Anything else: `kubectl -n apps describe externalsecret
db-credentials`, and read the **Events** at the bottom (Part E lists the usual ones).

File: `day-16-secrets-management-openbao\openbao\eso-stores.yaml` (no secret value in it):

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

## Step 5. Postgres

Postgres takes its password from the Secret `postgres-credentials` (Day 4's `postgres.yaml`), which
ESO now creates from OpenBao:

```bat
kubectl apply -f day-04-data-services-and-appwrite\data\postgres.yaml
kubectl -n data rollout status statefulset/postgres --timeout=300s
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select 1"
```

Output (real):

```
service/postgres created
statefulset.apps/postgres created
Waiting for 1 pods to be ready...
partitioned roll out complete: 1 new pods have been updated...
 ?column?
----------
        1
(1 row)
```

(Postgres's StatefulSet uses `RollingUpdate`, so `rollout status` works here, unlike OpenBao's.)

**If `psql` says** *`FATAL: the database system is shutting down`*: wait 10 seconds and run it
again. That happened to me on the first try. On first start the `postgres` image starts a temporary
server, creates the user and database, **stops it**, and starts the real one; the readiness probe
(`pg_isready`) can answer "ready" during the temporary one.

`-c "select 1"`: the SQL in **double** quotes (cmd rule 3). Inside them, single quotes are fine,
which is what the rotation script uses.

Two traps if Postgres existed before:

- **An old PVC keeps the old password.** `POSTGRES_PASSWORD` is only read when the data directory
  is **empty** (first start). With Day 4's PVC still there, the database keeps its old password
  and the app's logins fail. Either delete the PVC (`kubectl -n data delete pvc data-postgres-0`,
  losing the data) or set the password once to the one in OpenBao (`rotate-db-password.cmd`,
  Step 8, does exactly that).
- **A hand-made `postgres-credentials` Secret from Day 4.** With `creationPolicy: Owner`, ESO
  expects to own the Secret; delete the old one first and let ESO create it.

## Step 6. File app

The app image with `PGPASSWORD_FILE` support, as version 1.2, loaded into kind:

```bat
docker build -f day-02-docker-basics\python-hello\Dockerfile.app -t hello-py-app:1.2 day-02-docker-basics\python-hello
kind load docker-image hello-py-app:1.2 --name ai-ops-training
kubectl apply -f day-16-secrets-management-openbao\openbao\hello-py-secrets.yaml
kubectl -n apps rollout status deploy/hello-py-secrets --timeout=120s
curl.exe -s http://hello-py-secrets.localhost:8080/greetings
curl.exe -s -X POST "http://hello-py-secrets.localhost:8080/greetings?name=Ada"
curl.exe -s http://hello-py-secrets.localhost:8080/greetings
```

Output (real; the build output left out; curl prints no newline, so in your window each answer
runs into the next prompt):

```
Image: "hello-py-app:1.2" with ID "sha256:07e63a29..." not yet present on node "ai-ops-training-control-plane", loading...
deployment.apps/hello-py-secrets created
service/hello-py-secrets created
ingress.networking.k8s.io/hello-py-secrets created
Waiting for deployment "hello-py-secrets" rollout to finish: 0 of 1 updated replicas are available...
deployment "hello-py-secrets" successfully rolled out
{"greetings":[]}
{"message":"Hello, Ada!","stored":"postgres"}
{"greetings":[{"id":1,"message":"Hello, Ada!","name":"Ada","source":"python-api"}]}
```

| Piece | Meaning |
|---|---|
| `docker build -f FILE -t TAG CONTEXT` | build the REST API image (gunicorn + `api.py`) |
| `kind load docker-image ...` | copy the image into the kind node, so `imagePullPolicy: IfNotPresent` finds it without a registry |
| `curl.exe -X POST "...?name=Ada"` | store a greeting: proves the app logged in to Postgres. The URL is in double quotes because of `?`; no JSON, so no quoting trap |

File: `day-16-secrets-management-openbao\openbao\hello-py-secrets.yaml`, the part that matters:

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

```bat
kubectl apply -f day-16-secrets-management-openbao\openbao\hello-py-env-secret.yaml
kubectl -n apps rollout status deploy/hello-py-env --timeout=120s
curl.exe -s -o NUL -w "%{http_code}\n" http://hello-py-env.localhost:8080/greetings
```

Output (real):

```
deployment.apps/hello-py-env created
service/hello-py-env created
ingress.networking.k8s.io/hello-py-env created
Waiting for deployment "hello-py-env" rollout to finish: 0 of 1 updated replicas are available...
deployment "hello-py-env" successfully rolled out
200
```

- `-o NUL`: throw the body away (`NUL` is Windows's `/dev/null`).
- `-w "%{http_code}\n"`: print only the HTTP status, then a newline (curl turns `\n` into one).
  Typed at the prompt, `%{http_code}` is left alone by cmd. **Inside a `.cmd` file write
  `%%{http_code}`**, because there a single `%` starts a variable (see `watch-apps.cmd`).

The only difference from Step 6:

```yaml
          env:
            - name: PGPASSWORD                                   # the VALUE, copied in at container start
              valueFrom: {secretKeyRef: {name: db-credentials, key: password}}
```

## Step 8. Rotate

Open a **second** Command Prompt window and start the watcher there (it loops until Ctrl+C):

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day16\cmd
watch-apps %USERPROFILE%\day16-timeline.txt
```

```
13:29:48  secrets(file)=200   env=200
13:29:51  secrets(file)=200   env=200
13:29:54  secrets(file)=200   env=200
```

The argument is optional: with a file name, every line is also appended to that file (cmd has no
`Tee-Object`/`tee`). The times are your PC's **local** time. One line every ~3 s: 2 s of waiting plus
the two requests.

In the **first** window, rotate:

```bat
rotate-db-password
```

```
rotated at 13:29:57 (local time): Postgres and OpenBao now hold the new password.
```

What [`rotate-db-password.cmd`](cmd/rotate-db-password.cmd) does (the cmd version of the course's
`rotate-db-password.sh`):

| Step | Command | Effect |
|---|---|---|
| 1 | `for /f %%p in ('kubectl -n openbao exec openbao-0 -- sh -c "LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom \| head -c 24"') do set "NEWPW=%%p"` | 24 random letters/digits made in the pod, caught into the variable `NEWPW`; never printed |
| 2 | `kubectl -n data exec postgres-0 -- psql -U app -d app -v ON_ERROR_STOP=1 -c "ALTER USER app WITH PASSWORD '%NEWPW%';" > nul` | **Postgres** changes now: new logins with the old password fail |
| 3 | `kubectl -n openbao exec openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao kv put secret/hello-app/db username=app password=%NEWPW% > nul` | **OpenBao** gets version 2 |
| 4 | `set "NEWPW="` and print the time | forget the value; the start of your timeline |

- `for /f %%p in ('COMMAND') do set "NEWPW=%%p"`: cmd's way to catch a command's output in a
  variable (Bash's `NEW=$(...)`). `%%p` because it's in a `.cmd` file; at the prompt it would be `%p`.
- `setlocal` at the top of the script: every variable it sets disappears when it ends. After it
  ran, `set NEWPW` in your window says *"Environment variable NEWPW not defined"* (I checked).
- `if errorlevel 1 (...)`: stop with a message if a step failed. If OpenBao fails after Postgres
  changed, the message says so: run the script again.

**The timeline (real):**

```
13:29:54  secrets(file)=200   env=200
13:29:56  secrets(file)=200   env=500 <- changed     ← Postgres has the new password (the script is still writing OpenBao)
13:29:59  secrets(file)=500 <- changed   env=500     ← both apps now fail to log in
13:30:02  secrets(file)=500   env=500
...                                                  ← ESO refreshes within 30 s → Secret updated
...                                                  ← kubelet updates the mounted file
13:30:42  secrets(file)=500   env=500
13:30:45  secrets(file)=200 <- changed   env=500     ← the file app recovers BY ITSELF: 48 s after the rotation
13:30:47  secrets(file)=200   env=500
...
13:32:50  secrets(file)=200   env=500                ← 3 minutes later, the env app still fails
```

(`env` turned 500 one line before `secrets(file)`: each line asks the file app first, and the
password changed between the two requests. The rotation message is printed only after both steps.)

The file app is broken for **(time to ESO's next refresh, ≤ 30 s) + (kubelet sync, often 30–90 s)**: here 48 s.
The env app stays broken: its `PGPASSWORD` was copied at start. Fix it by hand:

```bat
kubectl -n apps rollout restart deploy/hello-py-env
kubectl -n apps rollout status deploy/hello-py-env
```

Output (real), and in the watcher window:

```
deployment.apps/hello-py-env restarted
Waiting for deployment "hello-py-env" rollout to finish: 0 out of 1 new replicas have been updated...
Waiting for deployment "hello-py-env" rollout to finish: 1 old replicas are pending termination...
deployment "hello-py-env" successfully rolled out
```

```
13:32:53  secrets(file)=200   env=200 <- changed     ← the new pod copied the NEW password at start
```

(Homework 4 removes the need for that.) Stop the watcher in the second window with **Ctrl+C**, then
answer `Y` to *"Terminate batch job (Y/N)?"*.

Why both apps return 500 and not a friendly error: `/greetings` opens a database connection and the
login exception isn't caught, so gunicorn answers *Internal Server Error*. `/readyz` would say
`{"database":"unavailable"}` with 503.

## Step 9. What a Kubernetes Secret really is

```bat
kubectl -n apps get secret db-credentials -o jsonpath="{.data.username}"
kubectl -n apps get secret db-credentials -o json | jq -r ".data.username | @base64d"
kubectl -n apps get secret db-credentials -o go-template="{{.data.username | base64decode}}"
```

Output (real; the first and last print no newline):

```
YXBw
app
app
```

| Command | What it shows |
|---|---|
| `-o jsonpath="{.data.username}"` | the stored value: `YXBw`, base64 of `app` |
| `-o json \| jq -r ".data.username \| @base64d"` | jq decodes base64 itself (`@base64d`); `-r` = no quotes around the text. The lesson's `\| base64 -d` doesn't exist in cmd |
| `-o go-template="{{... \| base64decode}}"` | the same without jq: kubectl's Go templates have a `base64decode` function |

`data` values are **base64**, which is an encoding, not encryption: anyone allowed to `get secrets`
in the namespace can read them. Protect them with RBAC (who may read Secrets) and encryption at rest
in etcd. OpenBao adds what Kubernetes doesn't have: per-secret policies, an audit log, versions, and
rotation in one place. (I decoded the *username* on purpose; do the same with the password only if
you must, and don't paste it anywhere.)

---

# Part D: Clean up

```bat
kubectl delete -f day-16-secrets-management-openbao\openbao\hello-py-env-secret.yaml
kubectl delete -f day-16-secrets-management-openbao\openbao\hello-py-secrets.yaml
kubectl delete -f day-16-secrets-management-openbao\openbao\eso-stores.yaml
kubectl delete -f day-04-data-services-and-appwrite\data\postgres.yaml
helm uninstall external-secrets -n external-secrets
helm uninstall openbao -n openbao
kubectl delete namespace openbao external-secrets
del %USERPROFILE%\day16-timeline.txt 2>nul
```

- `kubectl delete -f postgres.yaml` leaves the PVC `data-postgres-0` (and the data). Delete it too
  with `kubectl -n data delete pvc data-postgres-0` if you want Postgres to start fresh next time.
- `helm uninstall openbao`: dev mode, so every secret is gone with it.
- `del ... 2>nul`: delete the timeline after you've copied what you need; `2>nul` hides the error if
  it isn't there.

**Don't** delete the `apps` namespace: `hello-py`, `hello-java` and `hello-go` from earlier days live
there. Days 19, 20 and 29 use files from today; if you continue soon, keep OpenBao and ESO running.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `'bao' is not recognized as an internal or external command` | `day16\cmd` isn't on `PATH` in this window | `set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day16\cmd` (Part A1) |
| `error: rollout status is only available for RollingUpdate strategy type` | the OpenBao StatefulSet uses `OnDelete` | `kubectl -n openbao wait --for=condition=Ready pod/openbao-0 --timeout=180s` |
| `error: unable to upgrade connection: container not found` | `openbao-0` not ready yet | the `kubectl wait` above |
| `psql: ... FATAL: the database system is shutting down` | Postgres's first-start setup is still running | wait 10 s, run it again |
| All secrets gone after an OpenBao restart | dev mode stores in memory | re-run Step 2 (policy, auth, roles, `new-db-secret`), then `rotate-db-password` so Postgres matches; ESO keeps the *old* Kubernetes Secret until then |
| `namespaces "data" not found` when applying `eso-stores.yaml` | the lesson only creates `apps` | `kubectl apply -f day-04-data-services-and-appwrite\data\00-namespace.yaml` |
| `failed calling webhook "validate.secretstore.external-secrets.io"` | ESO's webhook not ready yet | wait (`--wait` on the helm install), apply again |
| `no matches for kind "SecretStore" in version "external-secrets.io/v1"` | ESO not installed, or an old chart | Step 3, chart 2.14.0 |
| SecretStore `InvalidProviderConfig` / `permission denied` on login | role name, SA name or namespace don't match the role's `bound_*`; or auth config missing | `bao read auth/kubernetes/role/hello-app`; compare with the SecretStore |
| ExternalSecret `SecretSyncedError` ... `403 permission denied` | the policy doesn't cover the path (forgot `data/`?) | `bao policy read hello-app`; KV v2 needs `secret/data/...` |
| ExternalSecret error `... secret does not exist` / `could not get secret data` | `secret/hello-app/db` was never written | `new-db-secret` (Step 2) |
| App 500, Postgres log `password authentication failed for user "app"` | Postgres and OpenBao disagree (old PVC, or a half-done rotation) | run `rotate-db-password` once: it sets both |
| The file app never recovers after rotation | `subPath` mount (never updated), or the app caches the password | mount the whole Secret (no `subPath`); re-read per connection |
| `ImagePullBackOff` for `hello-py-app:1.2` | not loaded into kind | `kind load docker-image hello-py-app:1.2 --name ai-ops-training` |
| `kubectl ... -o jsonpath='{...}'` prints the value wrapped in `'...'`, or an error | single quotes in cmd | double quotes: `-o jsonpath="{...}"` |
| `kubectl patch ... -p "{"spec":...}"` fails | the inner `"` end the cmd string | `--patch-file FILE` (e.g. [`refresh-10s.yaml`](refresh-10s.yaml)) |
| `kubectl cp C:\...\file openbao-0:/tmp/x` fails or copies into a weird place | the `C:` looks like a pod name to `kubectl cp` | feed the file instead: `bao policy write NAME - < FILE` |
| `watch-apps` shows `000` | no answer within 5 s: Traefik/port 8080 down, or the pod is gone | `kubectl -n apps get pods`; `curl.exe -v http://hello-py-env.localhost:8080/healthz` |
| `'base64' is not recognized` | Bash tool from the lesson | `jq -r "... \| @base64d"` or `-o go-template="{{... \| base64decode}}"` (Step 9) |
| `bash rotate-db-password.sh` starts something odd or fails | `bash` in cmd = WSL | use `rotate-db-password.cmd` |

---

# Part F: Cheat sheet

```bat
rem once per window
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day16\cmd

rem OpenBao
helm upgrade --install openbao openbao/openbao --version 0.30.6 -n openbao --create-namespace -f day-16-secrets-management-openbao\openbao\values-openbao.yaml
kubectl -n openbao wait --for=condition=Ready pod/openbao-0 --timeout=180s
bao policy write NAME - < POLICY.hcl
bao policy read NAME
bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443
bao write auth/kubernetes/role/ROLE bound_service_account_names=SA bound_service_account_namespaces=NS policies=NAME ttl=1h
new-db-secret
bao kv get -field=username secret/hello-app/db
bao kv metadata get secret/hello-app/db

rem ESO
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.14.0 -n external-secrets --create-namespace --wait
kubectl -n apps get secretstore,externalsecret
kubectl -n apps describe externalsecret db-credentials
kubectl -n apps patch externalsecret db-credentials --type merge --patch-file heyjobs-labs\day16\refresh-10s.yaml

rem rotation
watch-apps %USERPROFILE%\day16-timeline.txt
rotate-db-password
kubectl -n apps rollout restart deploy/hello-py-env

rem read a Secret value
kubectl -n apps get secret db-credentials -o json | jq -r ".data.username | @base64d"
```

(`rem` starts a comment line in cmd; you can paste these lines as they are.)
