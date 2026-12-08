# Day 4 homework: answers, in detail

Assignments: `day-04-data-services-and-appwrite/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day04/`. Run every command
from the repo root (`aiops-training/`), in Git Bash, with `export MSYS_NO_PATHCONV=1`.

Before you start (tutorial Steps 1–4): namespace `data`, the Secrets, Postgres running, the two
writer images loaded.

Outputs below are real, captured on 2026-12-08 on the `ai-ops-training` cluster (Exercises 1, 3
and 5), or from my first pass (Exercise 2, `durability.md`). Exercise 4 (Appwrite) wasn't re-run.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Rows from two languages | `rows.txt` + `queries.sql` | ⚠️ `rows.txt` has 2 runs per language (3 asked); ✅ `queries.sql` added (tested) |
| 2 | Prove durability, then break it | `durability.md` | ✅ |
| 3 | MinIO and JetStream | `object-and-stream.md` | ❌ missing: model answer below (real output) |
| 4 | Appwrite records | `appwrite.md` | ❌ missing: steps + model paragraph below |
| 5 | (stretch) Python writes to MinIO | script + prompt + `mc ls` | ✅ `hello_db_s3.py`, `hello-db-s3-pod.yaml` (tested) |

---

## Exercise 1: Rows from two languages

> Run the Python and Java writers at least three times each with different `NAME`s, then query
> Postgres into `rows.txt`, and write `queries.sql`: (1) count per source, (2) newest row per
> source, (3) rows from the last 10 minutes.

### Solution

Pods can't be re-run and their names are fixed, so generate copies with a new name and `NAME` each
time:

```bash
n=0
for who in Ada Grace Linus; do
  n=$((n+1))
  sed -e "s/name: hello-db-python/name: hello-db-python-$n/" \
      -e "s/name: hello-db-java/name: hello-db-java-$n/" \
      -e "s/\"Python pod\"/\"$who (py)\"/" -e "s/\"Java pod\"/\"$who (java)\"/" \
      day-04-data-services-and-appwrite/data/hello-db-pods.yaml > /tmp/writers-$n.yaml
  kubectl apply -f /tmp/writers-$n.yaml
  kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/hello-db-python-$n pod/hello-db-java-$n --timeout=180s
done
```

`kubectl wait --for=jsonpath='{.status.phase}'=Succeeded` blocks until the pod has finished
successfully (`condition=Ready` would never come true for a finished pod).

The lesson's alternative, `kubectl run`, one row per command:

```bash
kubectl run w-ada --restart=Never --image=hello-py-app:1.0 --image-pull-policy=IfNotPresent \
  --env NAME=Ada --env PGHOST=postgres.data --env PGDATABASE=app --env PGUSER=app \
  --env PGPASSWORD="$DB_PASSWORD" -- python hello_db.py
```
(simpler, but it puts the password into the pod spec in plain text; the YAML uses the Secret.)

Then:

```bash
kubectl -n data exec postgres-0 -- psql -U app -d app \
  -c "select id, source, name, message, created_at from greetings order by id;" > ~/heyjob-labs/day04/rows.txt
kubectl -n data exec -i postgres-0 -- psql -U app -d app < ~/heyjob-labs/day04/queries.sql
```

### Proof (real, 2026-12-08)

```
 id | source |     name     |       message        |          created_at
----+--------+--------------+----------------------+-------------------------------
  1 | python | Ada (py)     | Hello, Ada (py)!     | 2026-12-08 09:41:30.972714+00
  2 | java   | Ada (java)   | Hello, Ada (java)!   | 2026-12-08 09:41:32.641329+00
  3 | python | Grace (py)   | Hello, Grace (py)!   | 2026-12-08 09:42:02.755114+00
  4 | java   | Grace (java) | Hello, Grace (java)! | 2026-12-08 09:42:05.902492+00
  5 | python | Linus (py)   | Hello, Linus (py)!   | 2026-12-08 09:42:30.162852+00
  6 | java   | Linus (java) | Hello, Linus (java)! | 2026-12-08 09:42:32.34389+00
(6 rows)
```

My first-pass `rows.txt` has 4 rows (2 runs per language: "Python pod", "Java pod", "Python 2 pod",
"Java 2 pod"). One more run of each completes the exercise.

### `queries.sql` (in this folder) and its output

```sql
-- (1) count of rows per source
SELECT source, count(*) AS rows
FROM greetings
GROUP BY source
ORDER BY source;
```
```
 source | rows
--------+------
 java   |    3
 python |    3
```

```sql
-- (2) the newest row per source
SELECT DISTINCT ON (source) source, id, name, created_at
FROM greetings
ORDER BY source, created_at DESC;
```
```
 source | id |     name     |          created_at
--------+----+--------------+-------------------------------
 java   |  6 | Linus (java) | 2026-12-08 09:42:32.34389+00
 python |  5 | Linus (py)   | 2026-12-08 09:42:30.162852+00
```

`DISTINCT ON (source)` is Postgres-specific: keep the **first** row of each `source` group, where
"first" is decided by `ORDER BY`. That's why the `ORDER BY` must start with the same column. The
portable alternative is a window function:

```sql
SELECT source, id, name, created_at FROM (
  SELECT *, row_number() OVER (PARTITION BY source ORDER BY created_at DESC) AS rn FROM greetings
) t WHERE rn = 1;
```

```sql
-- (3) rows created in the last 10 minutes
SELECT id, source, name, created_at
FROM greetings
WHERE created_at > now() - interval '10 minutes'
ORDER BY created_at;
```

`now() - interval '10 minutes'` is computed by the database in its own clock and time zone. Safer
than putting a timestamp from your laptop into the query.

### Things to notice

- The Java writer prints `2026-12-08 09:42:32.34389` without `+00`: `rs.getTimestamp()` converts to
  the JVM's local zone (UTC in the container) and drops the offset. Python's `datetime` keeps
  `tzinfo=UTC`. The value in the database is the same `timestamptz`.
- `id` comes from a sequence (`SERIAL`), so it's strictly increasing even with two writers at once.

---

## Exercise 2: Prove durability, and then break it

> 1. Delete `postgres-0`, show the count is unchanged. 2. Delete the StatefulSet (keep the PVC),
> recreate, data still there. 3. Delete the PVC, recreate, table gone. Deliverable:
> `durability.md` with commands, counts, and 3–4 sentences on which object owns the data.

### Solution and proof

My [`durability.md`](durability.md) is complete. Summary:

| Step | Command | Rows |
|---|---|---|
| baseline | `select count(*) from greetings;` | 4 |
| 1. delete pod | `kubectl -n data delete pod postgres-0` | 4 |
| 2. delete StatefulSet, keep PVC, re-apply | `kubectl -n data delete statefulset postgres` → `kubectl apply -f .../postgres.yaml` | 4 |
| 3. delete StatefulSet + PVC, re-apply | `... delete statefulset postgres` → `delete pvc data-postgres-0` → apply | `ERROR: relation "greetings" does not exist` |

Proof the disk itself was replaced: the PV name changed from `pvc-d457c0d2-...` to `pvc-370bfa4a-...`.

### The explanation: model answer (short form)

The **PVC `data-postgres-0`** owns the data: it's the claim on the volume mounted at
`/var/lib/postgresql/data`. The pod is only the running process, so deleting it loses nothing: the
StatefulSet recreates `postgres-0`, and because PVC names are derived from the ordinal it re-mounts
the same claim. Deleting the StatefulSet deliberately leaves its PVCs behind (Kubernetes never
deletes volumes created from `volumeClaimTemplates` on its own), so a re-applied StatefulSet
reconnects to the old disk. Only deleting the PVC releases the volume; with reclaim policy `Delete`
the local-path provisioner removes the folder, and the next pod starts with an empty disk.

### Things to notice

- Step 3 needs the StatefulSet gone **before** the PVC delete finishes: a PVC in use stays
  `Terminating` (the `kubernetes.io/pvc-protection` finalizer) until no pod mounts it.
- Newer Kubernetes has `persistentVolumeClaimRetentionPolicy` on StatefulSets (`whenDeleted:
  Delete`) to change this behaviour. The default, `Retain`, is what the exercise shows.

---

## Exercise 3: MinIO and JetStream

> 1. Create bucket `homework`, upload two objects (a text file and an image), list them with
> `mc ls`. 2. Create stream `HW` for `hw.>`, publish 5 messages, read them with
> `nats stream view HW`; delete the NATS pod and show the messages still exist.
> Deliverable: `object-and-stream.md`.

### Solution: object storage

MinIO's image and `mc` no longer exist publicly (`quay.io/minio/minio` → 401,
`docker.io/minio/mc` → "repository does not exist"), so: `seaweedfs.yaml` (same Service `minio`,
same Secret) and the AWS CLI, which speaks S3 to any server.

```bash
kubectl apply -f day-04-data-services-and-appwrite/data/seaweedfs.yaml
kubectl -n data rollout status deploy/seaweedfs
kubectl -n data run awscli --image=amazon/aws-cli:latest --restart=Never --command -- sleep 3600
kubectl -n data wait --for=condition=Ready pod/awscli

S3_USER=$(kubectl -n data get secret minio-credentials -o jsonpath='{.data.MINIO_ROOT_USER}' | base64 -d)
S3_PASS=$(kubectl -n data get secret minio-credentials -o jsonpath='{.data.MINIO_ROOT_PASSWORD}' | base64 -d)
s3() { kubectl -n data exec awscli -- env AWS_ACCESS_KEY_ID="$S3_USER" AWS_SECRET_ACCESS_KEY="$S3_PASS" \
         AWS_DEFAULT_REGION=us-east-1 aws --endpoint-url http://minio.data:9000 s3 "$@"; }

s3 mb s3://homework
echo "hello from day 4" > /tmp/hello.txt
kubectl cp /tmp/hello.txt data/awscli:/tmp/hello.txt            # laptop → pod
kubectl cp ~/Pictures/some-image.png data/awscli:/tmp/pixel.png  # the image from your laptop
s3 cp /tmp/hello.txt s3://homework/hello.txt
s3 cp /tmp/pixel.png s3://homework/pixel.png
s3 ls s3://homework/
```

(Or upload the image in the web UI: `kubectl -n data port-forward svc/minio 9001:9001` →
`http://localhost:9001`.)

### Proof (real)

```
make_bucket: homework
upload: ../tmp/hello.txt to s3://homework/hello.txt
upload: ../tmp/pixel.png to s3://homework/pixel.png

$ s3 ls s3://homework/                   # the equivalent of `mc ls local/homework`
2026-12-08 09:50:00         17 hello.txt
2026-12-08 09:50:10         25 pixel.png

$ s3 cp s3://homework/hello.txt -
hello from day 4
```

(My test image was a 25-byte stand-in; yours will be larger.)

### Solution: JetStream

```bash
kubectl -n data run nats-box --image=natsio/nats-box:latest --restart=Never --command -- sleep 3600
nats() { kubectl -n data exec nats-box -- nats -s nats://nats.data:4222 "$@"; }

nats stream add HW --subjects 'hw.>' --storage file --defaults
for i in 1 2 3 4 5; do nats pub hw.greetings "message $i"; done
nats stream info HW
kubectl -n data exec -it nats-box -- nats -s nats://nats.data:4222 stream view HW   # needs -it (a terminal)

kubectl -n data delete pod -l app=nats
kubectl -n data rollout status deploy/nats
nats stream info HW
kubectl -n data exec -it nats-box -- nats -s nats://nats.data:4222 stream view HW
```

### Proof (real)

Before the pod deletion, `nats stream info HW` (State section):

```
State:
                     Messages: 5
                        Bytes: 255 B
               First Sequence: 1 @ 2026-12-08 09:51:43
                Last Sequence: 5 @ 2026-12-08 09:52:11
             Active Consumers: 0
           Number of Subjects: 1
```

The messages. `stream view` refuses to page without a terminal ("interactive stream paging
requires a valid terminal"), so this is the non-interactive equivalent, `nats sub 'hw.>' --stream HW
--all --count 5`:

```
[#1] Received JetStream message: stream: HW seq: 1 / pending: 4 / subject: hw.greetings / time: 2026-12-08 09:51:43
message 1
[#2] Received JetStream message: stream: HW seq: 2 / pending: 3 / subject: hw.greetings / time: 2026-12-08 09:51:50
message 2
[#3] ... message 3
[#4] ... message 4
[#5] Received JetStream message: stream: HW seq: 5 / pending: 0 / subject: hw.greetings / time: 2026-12-08 09:52:11
message 5
```

After `kubectl -n data delete pod -l app=nats` (new pod `nats-577dfdcc4-f2rls`, 20 s old):

```
                     Messages: 5
                        Bytes: 255 B
               First Sequence: 1 @ 2026-12-08 09:51:43       ← same sequence numbers and timestamps
                Last Sequence: 5 @ 2026-12-08 09:52:11
[#1] ... seq: 1 ... message 1   ...   [#5] ... seq: 5 ... message 5

$ kubectl -n data exec deploy/nats -- ls '/data/jetstream/$G/streams/HW'
meta.inf  meta.sum  msgs  obs              ← the stream lives on the PVC nats-data
```

### `object-and-stream.md`: what to put in it

The commands and the four outputs above (bucket listing; `stream info` + messages before; the same
after the pod deletion), plus two sentences:

> The objects and the messages survive pod restarts for the same reason the Postgres rows do: both
> servers write to a PVC (`minio-data`, `nats-data`), and the Deployment's new pod mounts the same
> claim. The stream was created with `--storage file`; with `--storage memory` the 5 messages would
> have been lost with the pod.

---

## Exercise 4: Appwrite records

> Create five records with `appwrite_hello.py` (three from the laptop, two from a pod). Create a
> second collection `notes` in the console and add one document there. Deliverable: `appwrite.md`
> with `appwrite_hello.py list`, the console page for `notes`, and a paragraph.

### Solution

Install and configure Appwrite as in TUTORIAL Step 9 (project ID + API key with database scopes).

```bash
cd ~/aiops-training/day-02-docker-basics/python-hello
export APPWRITE_ENDPOINT=http://localhost/v1 APPWRITE_PROJECT_ID=<id>
read -rsp "API key: " APPWRITE_API_KEY; echo; export APPWRITE_API_KEY

python appwrite_hello.py setup
for n in Ada Grace Linus; do python appwrite_hello.py add "$n (laptop)"; done

# two from a pod; the laptop is host.docker.internal from inside kind on Docker Desktop
for n in 1 2; do
  kubectl run appwrite-add-$n --rm -i --restart=Never --image=hello-py-app:1.0 \
    --env APPWRITE_ENDPOINT=http://host.docker.internal/v1 \
    --env APPWRITE_PROJECT_ID="$APPWRITE_PROJECT_ID" --env APPWRITE_API_KEY="$APPWRITE_API_KEY" \
    -- python appwrite_hello.py add "Pod $n"
done
python appwrite_hello.py list | tee ~/heyjob-labs/day04/appwrite-list.txt
```

Expected shape of `list`:

```
5 document(s)
{"$id": "6755a1...", "name": "Ada (laptop)", "message": "Hello, Ada (laptop)!", "$createdAt": "2026-..."}
...
{"$id": "6755a2...", "name": "Pod 2", "message": "Hello, Pod 2!", "$createdAt": "2026-..."}
```

If the pod can't reach `host.docker.internal`, check from inside the cluster first:
`kubectl run t --rm -i --restart=Never --image=curlimages/curl -- curl -s http://host.docker.internal/v1/health/version`.

**The `notes` collection, in the console:** Databases → `Hello` → *Create collection* `notes` →
Attributes: `title` (string, 128, required), `body` (string, 4096) → Settings → Permissions: add
*Any* with *read* if you want to see it without a session → Documents → *Create document*. Note the
document ID, the attributes and the permissions in `appwrite.md` (or a screenshot, with no keys in
it).

### The paragraph: model answer

Without Appwrite I'd have had to build the backend myself: run and secure Postgres (or another
database), design tables and migrations, write a REST API with validation and error handling,
implement users, sessions, password resets and per-document permissions, add file storage with
upload limits, and put an admin UI on top so someone can look at the data. Then I'd still have to
deploy, back up and upgrade all of it. Appwrite gives me those pieces behind one API and one
console, so a collection with two attributes and an API key is minutes of work. The trade-off is
that I'm bound to its data model, API versions and upgrade path (the `appwrite_hello.py` comment
about the newer "Tables" API is exactly that risk), and complex queries or transactions are easier
in plain Postgres.

---

## Exercise 5 (stretch): Python writes to MinIO

> Extend `hello_db.py` so it also uploads a JSON file describing the new row to the `homework`
> bucket (the `minio` package, endpoint `minio.data:9000`, credentials from a Secret). Review the
> diff, run it as a pod. Deliverable: the script, the prompt, and the listing.

### Solution: [`hello_db_s3.py`](hello_db_s3.py) + [`hello-db-s3-pod.yaml`](hello-db-s3-pod.yaml)

The prompt I'd give Claude Code:

> Copy `day-02-docker-basics/python-hello/hello_db.py` to `~/heyjob-labs/day04/hello_db_s3.py`.
> After inserting the row, upload a JSON file with the row's id, source, name, message and
> created_at to the S3 bucket `homework` as `greetings/<id>.json`, using the `minio` package.
> Endpoint from `S3_ENDPOINT` (default `minio.data:9000`, plain HTTP), credentials from
> `S3_ACCESS_KEY`/`S3_SECRET_KEY`. Create the bucket if it's missing. Don't hard-code secrets.
> Also write a Pod manifest that runs it in namespace `data` with the credentials from the
> `minio-credentials` and `db-credentials` Secrets. Show me the diff before writing.

What to check in the diff (the review step):

| Look for | Why |
|---|---|
| `INSERT ... RETURNING id, created_at` | gets the new row's values without a second, racy `SELECT max(id)` |
| `secure=False` | the in-cluster endpoint is plain HTTP; `True` would fail with an SSL error |
| `os.environ["S3_ACCESS_KEY"]` (no default) | fails loudly when the Secret is missing, instead of trying empty credentials |
| no keys or passwords in the code or YAML | the YAML uses `secretKeyRef` |
| `length=len(body)` | `put_object` needs the size up front for a stream |

Run it:

```bash
kubectl -n data create secret generic db-credentials --from-literal=PGPASSWORD="$DB_PASSWORD"
kubectl -n data create configmap hello-db-s3 --from-file=heyjobs-labs/day04/hello_db_s3.py
kubectl apply -f heyjobs-labs/day04/hello-db-s3-pod.yaml
kubectl -n data wait --for=jsonpath='{.status.phase}'=Succeeded pod/hello-db-s3 --timeout=240s
kubectl -n data logs hello-db-s3
s3 ls s3://homework/ --recursive
```

### Proof (real)

```
row 7 written to Postgres and s3://homework/greetings/7.json
{
  "id": 7,
  "source": "python",
  "name": "S3 pod",
  "message": "Hello, S3 pod!",
  "created_at": "2026-12-08T09:55:31.607930+00:00"
}

$ s3 ls s3://homework/ --recursive
2026-12-08 09:55:31        138 greetings/7.json
2026-12-08 09:50:00         17 hello.txt
2026-12-08 09:50:10         25 pixel.png
```

### Things to notice

- The pod installs `psycopg2-binary` and `minio` at start (`pip install` in `command`). Fine for a
  lab, but it needs internet and adds ~10 s each run. The production version bakes them into an
  image (add `minio` to `requirements.txt`, rebuild `hello-py-app`).
- Postgres and S3 aren't one transaction: if the upload fails, the row exists without its JSON.
  Real systems fix that with retries, or an outbox table plus a worker (the kind of job NATS is good
  at).
