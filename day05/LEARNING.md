# LEARNING — Kubernetes Jobs & CronJobs (Day 5)

A reference for the commands and concepts from Day 5: finite work with **Job** and
**CronJob**, built on the kind cluster + Postgres from Days 3–4. Written for future me.
Companion to `day04/LEARNING.md` (kubectl basics, namespaces, type/name/labels, storage).

---

## 1. Why Jobs exist — the Day 3 problem they fix

A **Deployment** forces `restartPolicy: Always`, so a run-once program that exits 0 gets
restarted anyway → `CrashLoopBackOff` (Day 3). The fix is to use the object built for
finite work:

| Object | restartPolicy | Runs | Exits 0 means |
|---|---|---|---|
| **Deployment** | `Always` (fixed) | forever (servers, consumers) | restart it (a stop is a fault) |
| **Job** | `Never` or `OnFailure` | once to completion | **done / success** |
| **CronJob** | (via its Job template) | a Job on a schedule | that run is done; next tick makes another |

Pick by **how long the process should run, and what triggers it** (see `choose.md`).

---

## 2. Job — run once to completion

```yaml
apiVersion: batch/v1
kind: Job
metadata: { name: hello-go }
spec:
  backoffLimit: 1                 # retries on failure before the Job is marked Failed
  ttlSecondsAfterFinished: 300    # auto-delete the Job + its pods N seconds after finishing
  template:
    spec:
      restartPolicy: Never        # Jobs allow only Never or OnFailure
      containers: [ ... ]
```

```bash
kubectl apply -f job.yaml
kubectl get job <name>                              # COMPLETIONS 0/1 -> 1/1, STATUS Complete
kubectl get pods -l job-name=<name>                 # STATUS Completed
kubectl logs job/<name>                             # logs via the controller (pod has a random suffix)
kubectl wait --for=condition=complete job/<name> --timeout=90s
kubectl wait --for=condition=failed   job/<name> --timeout=120s
kubectl describe job <name> | tail -14              # Events: reason on failure
```

- **`backoffLimit: N`** = retry budget. With `restartPolicy: Never`, you get up to **N+1
  pods** (1 original + N retries), each a *new* pod, then the Job is `Failed`
  (reason `BackoffLimitExceeded`). With `OnFailure`, the *same* pod restarts in place.
- **`ttlSecondsAfterFinished`** is the janitor — without it, finished Jobs and their pods
  linger (so you can read logs). If `kubectl get jobs` shows nothing, TTL may have cleaned up.
- **`activeDeadlineSeconds`** (seen in `job-fail.yaml`) is a separate wall-clock cap for the
  whole Job; whichever of it or `backoffLimit` trips first ends the Job.

### Failing a `FROM scratch` image
`hello-go:1.0` has no shell, so `sh -c "exit 1"` can't be used. Force failure with a
missing command: `command: ["/nope"]` → pod status `StartError`
(`exec: "/nope": no such file or directory`). Still a failure, still drives retries.

---

## 3. Parallel Jobs — completions & parallelism

```yaml
spec:
  completions: 8     # how many pods must SUCCEED before the Job is Complete
  parallelism: 4     # max pods running AT ONCE
```

- **rows/work done = `completions`**; **`parallelism`** only changes how fast, not how much.
- Kubernetes keeps `parallelism` pods running, starting a new one as each finishes, until
  `completions` succeed. Proof it worked: the first `parallelism` pods share a start time
  (one wave), the next wave starts as slots free up.
- `completions`/`parallelism` are **immutable** on an existing Job — to change them you must
  `kubectl delete job <name>` and re-apply.

```bash
# see concurrency after the fact (sort pods by start time):
kubectl get pods -l job-name=<name> \
  -o custom-columns='POD:.metadata.name,PHASE:.status.phase,START:.status.startTime' \
  --sort-by=.status.startTime
```

---

## 4. ConfigMap as a mounted file (migrations pattern)

SQL (or any text) lives in a **ConfigMap**, and a generic image (`postgres:16`, for `psql`)
runs it. The ConfigMap has **no path** — the location is set at **mount time**:

```yaml
volumes:
  - name: migrations
    configMap: { name: db-migrations-002 }   # volume FROM the ConfigMap
...
volumeMounts:
  - name: migrations
    mountPath: /migrations                    # the FOLDER
```

Rule: **each ConfigMap key becomes a file at `mountPath`; filename = key, contents = value.**
So key `002_add_source_index.sql` → file `/migrations/002_add_source_index.sql`. Three names
must match: `volumeMounts.name` == `volumes.name`; `volumes.configMap.name` == ConfigMap
`metadata.name`; and the command's file path == `mountPath` + key.

### Idempotent migrations
`psql -v ON_ERROR_STOP=1 -f <file>` — `ON_ERROR_STOP=1` makes psql exit non-zero on the
first SQL error (default psql keeps going and exits 0 — a half-failed migration would look
OK). Make the SQL safe to run twice:
- `CREATE TABLE IF NOT EXISTS` / `CREATE INDEX IF NOT EXISTS`
- `INSERT ... ON CONFLICT DO NOTHING` (version is the PRIMARY KEY of `schema_migrations`)

Proof of idempotency in the logs: run 1 → `INSERT 0 1`; run 2 → `already exists, skipping`
+ `INSERT 0 0`. `schema_migrations` is the **ledger** of which versions have been applied.

---

## 5. CronJob — a Job on a schedule

```yaml
apiVersion: batch/v1
kind: CronJob
metadata: { name: hello-cron }
spec:
  schedule: "*/1 * * * *"          # min hour day-of-month month day-of-week
  concurrencyPolicy: Forbid        # Allow | Forbid | Replace
  successfulJobsHistoryLimit: 3    # keep only the last 3 successful Jobs
  failedJobsHistoryLimit: 1
  jobTemplate:
    spec: { ...a normal Job spec... }
```

- A CronJob is a **factory for Jobs**: each tick stamps out a Job named
  `<cronjob>-<timestamp>` that runs to completion like any other Job.
- **History limits** cap how many finished Jobs are kept — that's why `kubectl get jobs`
  shows only the last few even when many ran. The DB rows are the real count.
- **`concurrencyPolicy`** — what happens if a tick comes due while the previous run is still
  going: `Forbid` (skip the new one), `Replace` (kill the old, start the new), `Allow` (both).

```bash
kubectl get cronjob <name>                                   # SCHEDULE, SUSPEND, ACTIVE, LAST SCHEDULE
kubectl get jobs | grep <name>                               # the Jobs it created
# suspend / resume (pause scheduling without deleting anything):
kubectl patch cronjob <name> -p '{"spec":{"suspend":true}}'
kubectl patch cronjob <name> -p '{"spec":{"suspend":false}}'
kubectl delete cronjob <name>                                # remove it entirely
```

Proof a suspend worked: `SUSPEND True`, `ACTIVE 0`, `LAST SCHEDULE` frozen, and no new
`<name>-<timestamp>` Job across one or more schedule boundaries.

---

## 6. Patterns that recur across every manifest

- **DB connection by env** — Postgres clients read libpq vars automatically: `PGHOST`
  (`postgres.data` = `<service>.<namespace>`), `PGDATABASE`, `PGUSER`, `PGPASSWORD`. No
  connection string in code.
- **Secrets by reference** — `PGPASSWORD` via `secretKeyRef` to `db-credentials`; the Secret
  must live **in the same namespace as the pod**. Missing → `CreateContainerConfigError`.
- **`imagePullPolicy: IfNotPresent`** — use the image side-loaded into kind; never try a
  registry. Missing/mismatched image → `ImagePullBackOff` / `ErrImageNeverPull`.
- **`restartPolicy: Never`** on every Job/CronJob pod (required; `Always` is a Deployment thing).

---

## 7. Windows / kind gotchas hit on Day 5

- **Foreground `sleep` is blocked** in this shell, so poll loops with `sleep` exit early.
  To wait on time/condition, run the wait with Bash `run_in_background` + an `until` loop,
  or capture state **after the fact** (e.g. pod `startTime`s prove parallelism retroactively).
- **`kind load docker-image` fails with `content digest ... not found`** when Docker Desktop
  uses the **containerd image store** and exports a multi-arch / attestation manifest. Fix:
  build single-arch, no attestation — `docker build --platform linux/amd64 --provenance=false
  --sbom=false -t <img> .` — then `kind load docker-image`. (This is how `hello-go:1.0` loaded.)
- **MinIO images are auth-gated now** (`quay.io/minio/minio:latest` → 401); unrelated to Jobs
  but it blocked Day 4 Ex3. A maintained substitute is `bitnamilegacy/minio`.
