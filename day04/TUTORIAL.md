# Day 4 tutorial: data services on Kubernetes (Postgres, S3, NATS) and Appwrite

## Purpose

Run the data services real apps depend on (Postgres, S3-compatible object storage, NATS JetStream) inside the cluster, connect your apps to them, and prove the data survives restarts. Also a first look at Appwrite, a backend platform. Stateful services are where most production incidents and data-loss stories come from, so knowing how they are stored matters.

**By the end of this day you can:**

- keep credentials in Secrets and run Postgres as a StatefulSet
- write rows from Python and Java and prove durability across pod restarts
- use object storage (SeaweedFS) and a message stream (NATS JetStream)
- install and explore Appwrite

A step-by-step walkthrough you can do from zero. Every file is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My kubectl reference notes for Days 3–4 are in
[`LEARNING.md`](LEARNING.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 + Git Bash, kind v0.33.0, Kubernetes
v1.37.0. Postgres, the Python/Java writers, SeaweedFS (S3), NATS JetStream and the S3-writing pod
were all run on the `ai-ops-training` cluster, and the outputs are real. Appwrite (Step 9) wasn't
re-run; its commands follow the lesson. Pod names, IDs and times will differ on your machine.

**Time:** about 3 hours. **Cost:** nothing.

> ⚠️ **Two course images no longer exist.** `quay.io/minio/minio` returns 401 and `minio/mc` is gone
> from Docker Hub (MinIO archived its community images). The course ships `data/seaweedfs.yaml` as a
> drop-in replacement (same Service name `minio`, same Secret), and this tutorial uses the AWS CLI
> instead of `mc`. Everything that talks S3 works unchanged.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A namespace and Secrets](#step-1-a-namespace-and-secrets)
  - [Step 2. Postgres as a StatefulSet](#step-2-postgres-as-a-statefulset)
  - [Step 3. Build and load the two writer images](#step-3-build-and-load-the-two-writer-images)
  - [Step 4. Write rows from Python and Java](#step-4-write-rows-from-python-and-java)
  - [Step 5. Query and prove durability](#step-5-query-and-prove-durability)
  - [Step 6. S3 object storage (SeaweedFS in place of MinIO)](#step-6-s3-object-storage)
  - [Step 7. NATS JetStream](#step-7-nats-jetstream)
  - [Step 8. Python writes to Postgres and S3](#step-8-python-writes-to-postgres-and-s3)
  - [Step 9. Appwrite](#step-9-appwrite)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Days 1–3 done: the cluster runs, you can `kind load` images.
- **Git Bash**, from the repo root. Set this once per terminal; it stops Git Bash from rewriting
  paths like `/tmp/x` in `kubectl exec` commands into `C:/Program Files/Git/tmp/x`:
  ```bash
  export MSYS_NO_PATHCONV=1
  ```
- Homework folder: `mkdir -p ~/heyjob-labs/day04`. **Never commit passwords, `.env` files or API
  keys.**

---

# Part B: The ideas

## B1. Stateless vs stateful

The Day 3 apps were **stateless**: kill a pod, a new one is identical. A database is **stateful**:
its value *is* the data on disk. Kubernetes runs both, but the stateful kind needs three extra
things:

| Need | Kubernetes answer |
|---|---|
| a disk that outlives the pod | **PersistentVolumeClaim** (PVC) |
| a stable name, so clients and the disk find the same instance | **StatefulSet**: pods named `postgres-0`, `postgres-1`, ... and one PVC per ordinal |
| a stable address | **Service**: `postgres.data` always points at the ready pod |
| a password that isn't in the YAML | **Secret** |

## B2. What we build today

```
 namespace "data"
 ┌──────────────────────────────────────────────────────────────────────────┐
 │  Service postgres:5432 ──▶ pod postgres-0 ──▶ PVC data-postgres-0 (1Gi)   │ ← rows
 │  Service minio:9000    ──▶ pod seaweedfs-… ──▶ PVC minio-data (2Gi)       │ ← files (S3)
 │  Service nats:4222     ──▶ pod nats-…      ──▶ PVC nats-data (1Gi)        │ ← messages (JetStream)
 │  Secrets: postgres-credentials, minio-credentials                        │
 └──────────────────────────────────────────────────────────────────────────┘
        ▲ postgres.data:5432
 one-shot writer pods (Python hello_db.py, Java HelloDb) ── Secret db-credentials
```

| Service | What it stores | Talk to it with |
|---|---|---|
| **Postgres** | rows in tables (SQL) | `psql`, psycopg2 (Python), JDBC (Java) |
| **S3** (MinIO/SeaweedFS) | files ("objects") in "buckets", by key | the S3 API: `aws s3`, boto3, the `minio` Python package |
| **NATS JetStream** | messages in "streams", replayable | the `nats` CLI, client libraries |
| **Appwrite** | a whole backend: database + auth + storage + functions, behind a REST API and a web console | its REST API / SDKs |

## B3. Service DNS

Inside the cluster, a Service is reachable by name:

| Name | Works from |
|---|---|
| `postgres` | pods in the **same** namespace (`data`) |
| `postgres.data` | any namespace |
| `postgres.data.svc.cluster.local` | anywhere (the fully qualified name) |

That's why the writers (in another namespace) use `PGHOST=postgres.data`.

---

# Part C: The walkthrough

## Step 1. A namespace and Secrets

```bash
kubectl apply -f day-04-data-services-and-appwrite/data/00-namespace.yaml     # namespace/data created

read -rsp "Throwaway DB password: " DB_PASSWORD; echo                          # -s: don't echo it
kubectl -n data create secret generic postgres-credentials \
  --from-literal=POSTGRES_PASSWORD="$DB_PASSWORD"
kubectl create secret generic db-credentials \
  --from-literal=PGPASSWORD="$DB_PASSWORD"                                     # default ns: for the writers
```

| Piece | Meaning |
|---|---|
| `read -rsp "..." VAR` | prompt, read a line into `VAR` without showing it (`-s`) or treating `\` specially (`-r`) |
| `create secret generic NAME` | a Secret of arbitrary key/values |
| `--from-literal=KEY=VALUE` | one key. Typed on the command line, so not in any file you could commit |

A Secret is **namespaced**: a pod can only use Secrets from its own namespace. Postgres (in `data`)
and the writers (in `default`) each need their own copy, with the same password.

> Secrets are only base64-*encoded*, not encrypted:
> `kubectl get secret db-credentials -o jsonpath='{.data.PGPASSWORD}' | base64 -d` prints it.
> They're kept out of your YAML and git, and access is controlled by RBAC. Day 16 adds real secret
> management.

## Step 2. Postgres as a StatefulSet

File: `day-04-data-services-and-appwrite/data/postgres.yaml`

```yaml
apiVersion: v1
kind: Service
metadata:
  name: postgres
  namespace: data
spec:
  selector:
    app: postgres                 # send traffic to pods with this label
  ports:
    - name: postgres
      port: 5432                  # the Service's port
      targetPort: 5432            # the container's port
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: postgres
  namespace: data
spec:
  serviceName: postgres           # the Service that gives pods stable DNS (postgres-0.postgres.data)
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
        - name: postgres
          image: postgres:16
          ports:
            - containerPort: 5432
          env:
            - name: POSTGRES_DB             # the official image creates this database on first start
              value: app
            - name: POSTGRES_USER           # ... and this user (superuser of that database)
              value: app
            - name: POSTGRES_PASSWORD       # ... with this password, taken from the Secret:
              valueFrom:
                secretKeyRef:
                  name: postgres-credentials
                  key: POSTGRES_PASSWORD
            - name: PGDATA                  # keep data in a SUBdirectory: a fresh volume root may
              value: /var/lib/postgresql/data/pgdata   # contain lost+found, and initdb refuses non-empty dirs
          readinessProbe:                   # "ready" only when Postgres accepts connections
            exec:
              command: ["pg_isready", "-U", "app", "-d", "app"]
            initialDelaySeconds: 5
            periodSeconds: 5
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql/data
  volumeClaimTemplates:               # ← the StatefulSet's superpower: one PVC PER POD
    - metadata:
        name: data                    # PVC name = <this>-<statefulset>-<ordinal> = data-postgres-0
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 1Gi
```

The `POSTGRES_*` variables are only used on the **first** start, when the data directory is empty.
Change the password in the Secret later and Postgres won't notice: the old one is stored in the
data.

```bash
kubectl apply -f day-04-data-services-and-appwrite/data/postgres.yaml
kubectl -n data rollout status statefulset/postgres
#  partitioned roll out complete: 1 new pods have been updated...
kubectl -n data get pods,svc,pvc
#  pod/postgres-0                   1/1   Running
#  service/postgres   ClusterIP   10.96.235.156   5432/TCP
#  persistentvolumeclaim/data-postgres-0   Bound   pvc-a09f46b5-...   1Gi   RWO   standard
```

**Readiness probe**: until `pg_isready` succeeds, the pod is `0/1` and the Service sends it no
traffic. Without it, clients would connect while Postgres is still initialising and get errors.

Talk to it:

```bash
kubectl -n data exec -it postgres-0 -- psql -U app -d app
#  app=# \dt          list tables (none yet)
#  app=# \q           quit
```

Inside the pod `psql` connects over a local socket, which the official image trusts, so no password
is asked. Over the network (from the writers) it is.

## Step 3. Build and load the two writer images

**Python**, file `day-02-docker-basics/python-hello/Dockerfile.app`: Day 2's image plus
`requirements.txt` (flask, gunicorn, **psycopg2-binary**, requests) and the extra scripts.

```bash
docker build -f day-02-docker-basics/python-hello/Dockerfile.app -t hello-py-app:1.0 day-02-docker-basics/python-hello
kind load docker-image hello-py-app:1.0 --name ai-ops-training
```

`docker build -f FILE -t TAG CONTEXT`: here the Dockerfile isn't called `Dockerfile` and the
context is a folder, not `.`.

**Java**, file `day-04-data-services-and-appwrite/java-app/Dockerfile`:

```dockerfile
FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /src
COPY pom.xml .
RUN mvn -q -B dependency:go-offline      # download every dependency: cached until pom.xml changes
COPY src ./src
RUN mvn -q -B package -DskipTests        # compile + build target/app.jar (a "fat" jar with the
                                         # Postgres JDBC driver inside, via the shade plugin)
FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /src/target/app.jar /app/app.jar
EXPOSE 8080
CMD ["java", "-cp", "/app/app.jar", "com.example.Api"]
```

Day 2's cache rule again: `pom.xml` first, so the slow download step is reused while you edit code.
`-q` quiet, `-B` batch mode (no colours/progress bars).

```bash
docker build -t hello-java-app:1.0 day-04-data-services-and-appwrite/java-app    # first time: several minutes
kind load docker-image hello-java-app:1.0 --name ai-ops-training
```

## Step 4. Write rows from Python and Java

**`hello_db.py`** (in `day-02-docker-basics/python-hello/`), the key parts:

```python
with psycopg2.connect() as conn:          # no arguments: psycopg2 reads PGHOST, PGDATABASE, PGUSER,
                                          # PGPASSWORD, PGPORT from the environment (libpq convention)
    with conn.cursor() as cur:
        cur.execute("CREATE TABLE IF NOT EXISTS greetings (id SERIAL PRIMARY KEY, name TEXT NOT NULL,"
                    " message TEXT NOT NULL, source TEXT NOT NULL DEFAULT 'unknown',"
                    " created_at TIMESTAMPTZ NOT NULL DEFAULT now())")
        cur.execute("INSERT INTO greetings (name, message, source) VALUES (%s, %s, %s)",
                    (name, f"Hello, {name}!", "python"))      # %s placeholders: the driver escapes values
        cur.execute("SELECT ... FROM greetings ORDER BY id DESC LIMIT 5")
        for row in cur.fetchall(): print(row)
```

- `CREATE TABLE IF NOT EXISTS`: whoever runs first creates the table. Good for a lab; real apps
  use migrations (Day 5).
- **Placeholders** (`%s` / JDBC `?`) instead of building SQL with f-strings: the driver sends values
  separately, so a name like `'); DROP TABLE greetings;--` is just text. That's how you prevent SQL
  injection.
- `with psycopg2.connect()` commits on success.

**`HelloDb.java`** does the same with JDBC: builds `jdbc:postgresql://$PGHOST:5432/$PGDATABASE`,
uses `PreparedStatement` with `?` placeholders, and `source = 'java'`.

**The pods**, file `day-04-data-services-and-appwrite/data/hello-db-pods.yaml`:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: hello-db-python
spec:
  restartPolicy: Never                     # run once; a finished pod shows "Completed"
  containers:
    - name: app
      image: hello-py-app:1.0
      imagePullPolicy: IfNotPresent
      command: ["python", "hello_db.py"]   # override the image's CMD (gunicorn API)
      env:
        - name: NAME
          value: "Python pod"
        - name: PGHOST
          value: postgres.data             # Service "postgres" in namespace "data"
        - name: PGDATABASE
          value: app
        - name: PGUSER
          value: app
        - name: PGPASSWORD
          valueFrom:
            secretKeyRef: {name: db-credentials, key: PGPASSWORD}
# --- and a second pod, hello-db-java: image hello-java-app:1.0,
#     command ["java", "-cp", "/app/app.jar", "com.example.HelloDb"]
```

```bash
kubectl apply -f day-04-data-services-and-appwrite/data/hello-db-pods.yaml
kubectl get pods -w                             # Ctrl+C when both show Completed
kubectl logs hello-db-python
#  (5, 'python', 'Linus (py)', 'Hello, Linus (py)!', datetime.datetime(2026, 12, 8, 9, 42, 30, ...))
#  (4, 'java', 'Grace (java)', 'Hello, Grace (java)!', ...)
#  ...                                          ← the 5 newest rows, from BOTH languages
kubectl logs hello-db-java
#  6 | java | Linus (java) | Hello, Linus (java)! | 2026-12-08 09:42:32.34389
#  5 | python | Linus (py) | Hello, Linus (py)! | 2026-12-08 09:42:30.162852
```

Pods are immutable and the names are fixed, so to run again with another `NAME`: delete them
first (`kubectl delete -f ...`), or make copies with different `metadata.name`s (Exercise 1). Day 5
replaces this with Jobs.

## Step 5. Query and prove durability

```bash
kubectl -n data exec postgres-0 -- psql -U app -d app \
  -c "select id, source, name, message, created_at from greetings order by id;"
#   id | source |     name     |       message        |          created_at
#  ----+--------+--------------+----------------------+-------------------------------
#    1 | python | Ada (py)     | Hello, Ada (py)!     | 2026-12-08 09:41:30.972714+00
#    2 | java   | Ada (java)   | Hello, Ada (java)!   | 2026-12-08 09:41:32.641329+00
#  ...
#  (6 rows)
```

Run a SQL file from your laptop: `-i` passes stdin into the pod.

```bash
kubectl -n data exec -i postgres-0 -- psql -U app -d app < ~/heyjob-labs/day04/queries.sql
```

Durability in one experiment each (details: [`durability.md`](durability.md)):

| You delete | What comes back | Rows |
|---|---|---|
| pod `postgres-0` | the StatefulSet recreates `postgres-0`, which mounts the **same** PVC | unchanged |
| the StatefulSet (PVC kept) | re-apply the YAML → `postgres-0` finds `data-postgres-0` by name | unchanged |
| the PVC `data-postgres-0` | a **new** empty volume, Postgres re-initialises | **gone** (`relation "greetings" does not exist`) |

Deleting a StatefulSet never deletes its PVCs: Kubernetes protects data from an accidental
`delete`. The PVC (and the PV behind it) owns the data.

## Step 6. S3 object storage

**S3** is Amazon's storage API, now a standard many products speak: **buckets** hold **objects**
(any bytes) under **keys** (`greetings/7.json`). No folders really; `/` in a key is just a
character that tools display as folders.

The course originally ran MinIO. Use the drop-in file instead:
`day-04-data-services-and-appwrite/data/seaweedfs.yaml`. What matters in it:

```yaml
kind: Service
metadata: {name: minio, namespace: data}      # SAME name as before → apps keep using minio.data:9000
spec:
  selector: {app: seaweedfs}
  ports:
    - {name: api,     port: 9000, targetPort: s3}      # S3 API      (container port 8333)
    - {name: console, port: 9001, targetPort: filer}   # a file-browser web UI (no login: local only!)
---
kind: Deployment
metadata: {name: seaweedfs, namespace: data}
spec:
  strategy: {type: Recreate}      # RWO volume: stop the old pod BEFORE starting the new one
  template:
    spec:
      securityContext: {runAsNonRoot: true, runAsUser: 1000, runAsGroup: 1000, fsGroup: 1000}
      containers:
        - name: seaweedfs
          image: chrislusf/seaweedfs:4.48
          command:                # writes an S3 identity file from the Secret, then starts the server
            - sh
            - -c
            - |
              printf '{"identities":[{"name":"admin","credentials":[{"accessKey":"%s","secretKey":"%s"}],...}]}' \
                "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" > /tmp/s3.json
              exec weed server -dir=/data ... -s3 -s3.port=8333 -s3.config=/tmp/s3.json ...
          envFrom:
            - secretRef: {name: minio-credentials}     # every key of the Secret becomes an env var
          volumeMounts: [{name: data, mountPath: /data}, {name: tmp, mountPath: /tmp}]
      volumes:
        - {name: data, persistentVolumeClaim: {claimName: minio-data}}
        - {name: tmp, emptyDir: {}}
```

Two things worth learning from this file:
- **Named ports** (`targetPort: s3`): the Service refers to the container port by name, so the
  container's number can change without touching the Service.
- **`envFrom`** loads a whole Secret as environment variables, instead of one `secretKeyRef` each.

```bash
read -rsp "Throwaway S3 password (8+ chars): " S3_PASSWORD; echo
kubectl -n data create secret generic minio-credentials \
  --from-literal=MINIO_ROOT_USER=minioadmin --from-literal=MINIO_ROOT_PASSWORD="$S3_PASSWORD"
kubectl apply -f day-04-data-services-and-appwrite/data/seaweedfs.yaml
kubectl -n data rollout status deploy/seaweedfs
```

A client: the AWS CLI works with any S3 server via `--endpoint-url`. Run it as a pod in `data`:

```bash
kubectl -n data run awscli --image=amazon/aws-cli:latest --restart=Never --command -- sleep 3600
kubectl -n data wait --for=condition=Ready pod/awscli
s3() { kubectl -n data exec awscli -- env AWS_ACCESS_KEY_ID=minioadmin AWS_SECRET_ACCESS_KEY="$S3_PASSWORD" \
         AWS_DEFAULT_REGION=us-east-1 aws --endpoint-url http://minio.data:9000 s3 "$@"; }

s3 mb s3://homework                                  # make_bucket: homework
kubectl -n data exec awscli -- sh -c 'echo "hello from day 4" > /tmp/hello.txt'
s3 cp /tmp/hello.txt s3://homework/hello.txt          # upload: ../tmp/hello.txt to s3://homework/hello.txt
s3 ls s3://homework/
#  2026-12-08 09:50:00         17 hello.txt
#  2026-12-08 09:50:10         25 pixel.png
s3 cp s3://homework/hello.txt -                       # "-" = print to stdout → hello from day 4
```

The function `s3() { ...; }` saves retyping: `"$@"` passes along all its arguments. A file from
your **laptop** gets in with `kubectl cp ~/Pictures/cat.png data/awscli:/tmp/cat.png` first, or
upload it in the web UI:

```bash
kubectl -n data port-forward svc/minio 9001:9001     # then open http://localhost:9001 (SeaweedFS filer)
```

## Step 7. NATS JetStream

**NATS** is a message bus: publishers send messages to **subjects** (`hw.greetings`), subscribers
listen. Plain NATS forgets a message once delivered. **JetStream** adds **streams**: messages on
matching subjects are stored (on disk here), so they can be replayed later, even after a restart.

File: `day-04-data-services-and-appwrite/data/nats.yaml`. The key line:

```yaml
          image: nats:2.10-alpine
          args: ["-js", "-sd", "/data", "-m", "8222"]
          #       │      │            └─ monitoring HTTP port (the readinessProbe calls /healthz on it)
          #       │      └─ store directory = the PVC
          #       └─ enable JetStream
```

```bash
kubectl apply -f day-04-data-services-and-appwrite/data/nats.yaml
kubectl -n data rollout status deploy/nats
kubectl -n data run nats-box --image=natsio/nats-box:latest --restart=Never --command -- sleep 3600
nats() { kubectl -n data exec nats-box -- nats -s nats://nats.data:4222 "$@"; }

nats stream add HW --subjects 'hw.>' --storage file --defaults
#  Stream HW was created
for i in 1 2 3 4 5; do nats pub hw.greetings "message $i"; done
#  09:51:43 Published 9 bytes to "hw.greetings"   (x5)
nats stream info HW | sed -n '/State:/,$p'
#  Messages: 5
#  Bytes: 255 B
#  First Sequence: 1 @ 2026-12-08 09:51:43
#  Last Sequence: 5 @ 2026-12-08 09:52:11
```

| Piece | Meaning |
|---|---|
| `--subjects 'hw.>'` | capture every subject starting with `hw.` (`>` = one or more tokens; `*` = exactly one) |
| `--storage file` | on disk (survives restarts); `memory` would not |
| `--defaults` | accept defaults for everything else instead of asking (retention: limits, no max age/size) |

Read them back. `nats stream view HW` pages interactively, so it needs a real terminal
(`kubectl exec -it nats-box -- nats -s nats://nats.data:4222 stream view HW`). Without a TTY it says
"interactive stream paging requires a valid terminal". Non-interactive alternatives:

```bash
nats sub 'hw.>' --stream HW --all --count 5           # replay everything, stop after 5
#  [#1] Received JetStream message: stream: HW seq: 1 / pending: 4 / subject: hw.greetings / ...
#  message 1
#  ...
nats stream get HW 1                                  # one message by sequence number
```

Kill the server and check:

```bash
kubectl -n data delete pod -l app=nats && kubectl -n data rollout status deploy/nats
nats stream info HW | grep Messages                   # Messages: 5   ← survived (on the PVC)
kubectl -n data exec deploy/nats -- ls '/data/jetstream/$G/streams/HW'
#  meta.inf  meta.sum  msgs  obs                     ← the stream's files on disk
```

## Step 8. Python writes to Postgres and S3

The stretch exercise, solved and run: [`hello_db_s3.py`](hello_db_s3.py) and
[`hello-db-s3-pod.yaml`](hello-db-s3-pod.yaml). The idea:

```python
cur.execute("INSERT ... VALUES (%s, %s, %s) RETURNING id, created_at", (...))   # get the new row back
row_id, created_at = cur.fetchone()
...
s3 = Minio(os.environ.get("S3_ENDPOINT", "minio.data:9000"),
           access_key=os.environ["S3_ACCESS_KEY"], secret_key=os.environ["S3_SECRET_KEY"], secure=False)
s3.put_object(bucket, f"greetings/{row_id}.json", io.BytesIO(body), length=len(body),
              content_type="application/json")
```

The pod runs it straight from a **ConfigMap** (a Kubernetes object holding files/config), with no
image build:

```bash
kubectl -n data create secret generic db-credentials --from-literal=PGPASSWORD="$DB_PASSWORD"
kubectl -n data create configmap hello-db-s3 --from-file=heyjobs-labs/day04/hello_db_s3.py
kubectl apply -f heyjobs-labs/day04/hello-db-s3-pod.yaml
kubectl -n data logs -f hello-db-s3
#  row 7 written to Postgres and s3://homework/greetings/7.json
#  { "id": 7, "source": "python", "name": "S3 pod", "message": "Hello, S3 pod!",
#    "created_at": "2026-12-08T09:55:31.607930+00:00" }
s3 ls s3://homework/ --recursive
#  2026-12-08 09:55:31        138 greetings/7.json
```

## Step 9. Appwrite

**Appwrite** is an open-source "backend in a box": database, auth, file storage, functions and a
web console, all behind one REST API. Instead of running Postgres + S3 + writing an API + auth
yourself, you click a collection together and call `POST /v1/databases/.../documents`.

The lesson runs it with Docker (not in kind), using its installer:

```bash
mkdir -p ~/appwrite && cd ~/appwrite
docker run -it --rm \
  --volume /var/run/docker.sock:/var/run/docker.sock \
  --volume "$(pwd)"/appwrite:/usr/src/code/appwrite:rw \
  --entrypoint="install" \
  appwrite/appwrite:2.7.1          # the version pinned in tools/versions.env (APPWRITE_DOCKER_VERSION)
```

The installer asks for ports (keep **80/443**: that's why the kind cluster uses 8080/8443) and a
hostname (`localhost`), then starts ~20 containers with `docker compose`. Then:

1. Open `http://localhost`, sign up (a local account, stored only in your Appwrite).
2. Create a project → copy its **Project ID**.
3. Project → Overview → **API keys** → create a key with the *databases* scopes → copy it.

```bash
cd ~/aiops-training/day-02-docker-basics/python-hello
python -m venv .venv && source .venv/Scripts/activate      # macOS/Linux: .venv/bin/activate
pip install requests
export APPWRITE_ENDPOINT=http://localhost/v1
export APPWRITE_PROJECT_ID=<project id>
read -rsp "Appwrite API key: " APPWRITE_API_KEY; echo; export APPWRITE_API_KEY
python appwrite_hello.py setup          # database "hello", collection "greetings", attributes name + message
python appwrite_hello.py add Ada        # created 6751...
python appwrite_hello.py list           # N document(s), one JSON line each
```

What `appwrite_hello.py` does: every call is `requests.request(method, ENDPOINT + path)` with two
headers, `X-Appwrite-Project` (which project) and `X-Appwrite-Key` (the server key). `setup`
ignores HTTP 409 Conflict, so it's safe to run twice, and waits until the attributes are
`available` (Appwrite creates them asynchronously).

> The script targets the Appwrite **1.6 Databases API** ("collections/documents"). Newer Appwrite
> also offers a "Tables/rows" API. If a call returns 404, check whether the endpoint moved in
> your version's API docs.

From a **pod**, `localhost` is the pod itself, not your laptop. On Docker Desktop the laptop is
usually reachable as `host.docker.internal`:

```bash
kubectl run appwrite-add --rm -i --restart=Never --image=hello-py-app:1.0 \
  --env APPWRITE_ENDPOINT=http://host.docker.internal/v1 \
  --env APPWRITE_PROJECT_ID=$APPWRITE_PROJECT_ID --env APPWRITE_API_KEY=$APPWRITE_API_KEY \
  -- python appwrite_hello.py add "From a pod"
```

(`kubectl run --rm -i` runs a one-off pod, shows its output and deletes it. Putting the key on the
command line is fine for a throwaway local key; for anything real, use a Secret.)

---

# Part D: Clean up

```bash
kubectl delete -f day-04-data-services-and-appwrite/data/hello-db-pods.yaml
kubectl -n data delete pod awscli nats-box hello-db-s3 --ignore-not-found
# keep the data services for Day 5 (Jobs write to the same Postgres). To remove everything:
kubectl delete ns data                    # deletes every object in it, including the PVCs → data gone
cd ~/appwrite && docker compose stop      # Appwrite: stop (keep data); "down -v" deletes it
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `CreateContainerConfigError`, Events: `secret "db-credentials" not found` | the Secret is missing in **that** pod's namespace | create it in the right namespace (`-n`) |
| writer logs `could not translate host name "postgres.data"` | the Postgres Service doesn't exist yet, or wrong namespace | `kubectl -n data get svc postgres` |
| writer logs `password authentication failed for user "app"` | the two Secrets have different passwords, **or** the PVC was initialised with an older password | same value in both; or delete the StatefulSet **and** PVC to re-initialise |
| `postgres-0` CrashLoop: `initdb: directory ... exists but is not empty` | data dir at the volume root (lost+found) | keep `PGDATA=/var/lib/postgresql/data/pgdata` |
| PVC stuck `Terminating` | a pod still uses it | delete the StatefulSet/pod first |
| `ErrImagePull` for `quay.io/minio/minio` or `minio/mc` | MinIO's public images are gone | `seaweedfs.yaml` + AWS CLI (Step 6) |
| `kubectl exec ... ls /data/x`: path becomes `C:/Program Files/Git/data/x` | Git Bash path conversion | `export MSYS_NO_PATHCONV=1` |
| `nats stream view`: `interactive stream paging requires a valid terminal` | no TTY | `kubectl exec -it ...`, or `nats sub ... --stream HW --all` |
| rows written by PowerShell redirect look like `ÿþ i d` on GitHub | PowerShell `>` writes UTF-16 | redirect from Git Bash |
| Appwrite says port 80 in use | another web server, or a kind cluster created with 80 mapped | stop it, or install Appwrite on other ports |

---

# Part F: Cheat sheet

```bash
# Secrets
kubectl -n NS create secret generic NAME --from-literal=KEY="$VALUE"
kubectl -n NS get secret NAME -o jsonpath='{.data.KEY}' | base64 -d

# Postgres
kubectl -n data exec -it postgres-0 -- psql -U app -d app
kubectl -n data exec -i postgres-0 -- psql -U app -d app < file.sql
kubectl -n data get pods,statefulset,pvc

# S3 (AWS CLI pod)
aws --endpoint-url http://minio.data:9000 s3 mb|ls|cp ...

# NATS (nats-box pod)
nats -s nats://nats.data:4222 stream add|info|view|get ...
nats -s nats://nats.data:4222 pub SUBJECT MSG
nats -s nats://nats.data:4222 sub 'hw.>' --stream HW --all

# One-off pods
kubectl run NAME --rm -i --restart=Never --image=IMG -- cmd args
kubectl -n NS create configmap NAME --from-file=script.py
```
