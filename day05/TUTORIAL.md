# Day 5 tutorial: Jobs and CronJobs, for work that finishes

## Purpose

Learn the Kubernetes objects for work that finishes: Jobs and CronJobs. Database migrations, batch imports, reports and backups all run this way in a company, and getting retries and schedules wrong causes duplicate work or silent failures.

**By the end of this day you can:**

- run a Job, and control failure with retries and `backoffLimit`
- run work in parallel with `completions` and `parallelism`
- run a database migration as a Job and schedule work with a CronJob
- choose between a Deployment, a Job and a CronJob

A step-by-step walkthrough you can do from zero. Every file is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 + Git Bash, kind v0.33.0, Kubernetes
v1.37.0. The Job, failure, seed and migration outputs below were captured on the
`ai-ops-training` cluster against a fresh Postgres; the CronJob outputs are from my first pass
(`cron.md`). Pod names and times will differ.

**Time:** about 1.5 hours (plus a few minutes of waiting for the CronJob). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A Job that finishes](#step-1-a-job-that-finishes)
  - [Step 2. A Job that fails: retries and backoffLimit](#step-2-a-job-that-fails)
  - [Step 3. Parallel work: completions and parallelism](#step-3-parallel-work)
  - [Step 4. A database migration as a Job](#step-4-a-database-migration-as-a-job)
  - [Step 5. CronJob: a Job on a schedule](#step-5-cronjob-a-job-on-a-schedule)
  - [Step 6. Choosing Deployment vs Job vs CronJob](#step-6-choosing)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 3: cluster up, `hello-py:1.0` and `hello-go:1.0` loaded with `kind load`.
- Day 4: Postgres running in namespace `data`, the image `hello-py-app:1.0` loaded, and the Secret
  `db-credentials` (key `PGPASSWORD`) in the namespace where you'll run the Jobs (`default`).
  Quick check:
  ```bash
  kubectl -n data get pod postgres-0                 # 1/1 Running
  kubectl get secret db-credentials                  # exists
  ```
- Git Bash, repo root, `export MSYS_NO_PATHCONV=1`.
- Homework copies:
  ```bash
  mkdir -p ~/heyjob-labs/day05/jobs && cp day-05-kubernetes-jobs/jobs/*.yaml ~/heyjob-labs/day05/jobs/
  ```

---

# Part B: The ideas

## B1. The Day 3 problem

On Day 3, `hello.py` (prints once, exits 0) in a **Deployment** went into `CrashLoopBackOff`: a
Deployment's pods have `restartPolicy: Always`, so finishing *is* failing. Kubernetes has a
separate object for work that's supposed to end.

| | Deployment | Job | CronJob |
|---|---|---|---|
| Process should... | run forever | finish | finish, again and again on a clock |
| `restartPolicy` | `Always` (fixed) | `Never` or `OnFailure` | (in its Job template) |
| Exit 0 means | restart it | **done, success** | this run is done |
| Typical use | API, web app, queue consumer | import, migration, batch, test run | nightly report, cleanup, periodic check |

## B2. How a Job works

```
 Job "db-seed"  (completions: 5, parallelism: 2, backoffLimit: 3)
   │  job controller: "want 5 successes, at most 2 pods at once"
   ├── pod db-seed-ct8bf  ✓ Succeeded
   ├── pod db-seed-qzhlj  ✗ Failed        ← counts against backoffLimit; a NEW pod replaces it
   ├── pod db-seed-plccd  ✓
   ├── ...
   └── 5 successes → condition Complete
```

- A Job counts **successful pods** (`completions`) and **failed pods** (`backoffLimit`).
- With `restartPolicy: Never`, each retry is a **new pod**, so you can read every attempt's logs.
  With `OnFailure`, the same pod restarts its container in place.
- A Job is finished when it gets `Complete` (enough successes) or `Failed` (too many failures, or
  out of time).

## B3. A CronJob is a Job factory

```
 CronJob "hello-cron"  schedule "*/1 * * * *"
   ├── 08:00 → Job hello-cron-29933760 → pod → Complete
   ├── 08:01 → Job hello-cron-29933761 → pod → Complete
   └── 08:02 → Job hello-cron-29933762 → ...
```

The number in the Job name is the scheduled time in **minutes since 1970**: it goes up by 1 per
minute.

---

# Part C: The walkthrough

## Step 1. A Job that finishes

File: `day-05-kubernetes-jobs/jobs/job-hello-python.yaml`

```yaml
apiVersion: batch/v1                 # Jobs and CronJobs live in the "batch" API group
kind: Job
metadata:
  name: hello-python
spec:
  backoffLimit: 2                    # retry a failing pod at most 2 times (so ≤ 3 pods)
  ttlSecondsAfterFinished: 600       # 10 min after it finishes, delete the Job and its pods
  template:                          # a pod template, exactly like a Deployment's
    spec:
      restartPolicy: Never           # REQUIRED: Never or OnFailure. Always is rejected for Jobs
      containers:
        - name: hello
          image: hello-py:1.0        # Day 2's one-shot hello.py: the image that crash-looped on Day 3
          imagePullPolicy: IfNotPresent
          env:
            - name: NAME
              value: "Job"
```

No `selector`, no `replicas`: the Job controller labels its pods itself
(`job-name=hello-python`, plus a unique `controller-uid`).

```bash
kubectl apply -f day-05-kubernetes-jobs/jobs/job-hello-python.yaml
kubectl get jobs
#  NAME           STATUS     COMPLETIONS   DURATION   AGE
#  hello-python   Complete   1/1           11s        21s
kubectl get pods -l job-name=hello-python
#  hello-python-jltxt   0/1   Completed   0   37s      ← Completed, not CrashLoopBackOff
kubectl logs job/hello-python
#  Hello, Job! from Python 3.12.16 on hello-python-jltxt
kubectl describe job hello-python | sed -n '/Pods Statuses/p;/Events/,$p'
#  Pods Statuses:  0 Active (0 Ready) / 1 Succeeded / 0 Failed
#  Normal  SuccessfulCreate  50s  job-controller  Created pod: hello-python-jltxt
#  Normal  Completed         38s  job-controller  Job completed
```

Same image, same program as Day 3; only the object changed, and the result went from "crash loop"
to "done".

`kubectl logs job/NAME` finds the Job's pod for you. Waiting in a script:

```bash
kubectl wait --for=condition=complete job/hello-python --timeout=120s
#  job.batch/hello-python condition met
```

**`ttlSecondsAfterFinished`** is the janitor. Without it, finished Jobs and pods stay forever (handy
for logs, messy after a week). With it, 10 minutes after finishing, both disappear. If
`kubectl get jobs` shows nothing, check whether the TTL already cleaned up.

## Step 2. A Job that fails

File: `day-05-kubernetes-jobs/jobs/job-fail.yaml`

```yaml
spec:
  backoffLimit: 2                    # 2 retries → 3 pods in total
  activeDeadlineSeconds: 120         # a hard stop for the WHOLE Job, retries included
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: fail
          image: busybox:1.36
          command: ["sh", "-c", "echo 'about to fail'; exit 1"]
```

```bash
kubectl apply -f day-05-kubernetes-jobs/jobs/job-fail.yaml
kubectl get pods -l job-name=always-fails -w          # watch them appear; Ctrl+C
kubectl wait --for=condition=failed job/always-fails --timeout=200s
kubectl get pods -l job-name=always-fails
#  always-fails-tnh5k   0/1   Error   0   54s       ← attempt 1
#  always-fails-cxzsd   0/1   Error   0   39s       ← attempt 2, ~15 s later
#  always-fails-dcz9w   0/1   Error   0   15s       ← attempt 3, ~24 s after that
kubectl get job always-fails
#  always-fails   Failed   0/1   60s   60s
kubectl describe job always-fails | sed -n '/Events/,$p'
#  Normal   SuccessfulCreate      66s  job-controller  Created pod: always-fails-tnh5k
#  Normal   SuccessfulCreate      51s  job-controller  Created pod: always-fails-cxzsd
#  Normal   SuccessfulCreate      27s  job-controller  Created pod: always-fails-dcz9w
#  Warning  BackoffLimitExceeded  19s  job-controller  Job has reached the specified backoff limit
kubectl logs -l job-name=always-fails --tail=2        # "about to fail", once per pod
kubectl delete job always-fails
```

What to read from this:

- **3 pods** = 1 attempt + `backoffLimit: 2` retries. Each is a new pod (`restartPolicy: Never`),
  each kept, so you can read all three logs.
- The gap between attempts **grows** (10 s, 20 s, 40 s ... capped at 6 min): that's the "backoff".
- The Job's conditions say why it stopped:
  ```bash
  kubectl get job always-fails -o jsonpath='{range .status.conditions[*]}{.type}={.status} reason={.reason}{"\n"}{end}'
  #  FailureTarget=True reason=BackoffLimitExceeded
  #  Failed=True reason=BackoffLimitExceeded
  ```
- If the retries had taken longer than `activeDeadlineSeconds: 120`, the reason would be
  `DeadlineExceeded` instead. Whichever limit hits first ends the Job.

## Step 3. Parallel work

File: `day-05-kubernetes-jobs/jobs/job-db-seed.yaml`

```yaml
kind: Job
metadata:
  name: db-seed
spec:
  completions: 5                     # the Job is Complete after 5 SUCCESSFUL pods
  parallelism: 2                     # at most 2 pods running at the same time
  backoffLimit: 3                    # up to 3 failed pods are tolerated
  ttlSecondsAfterFinished: 900
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: seed
          image: hello-py-app:1.0
          imagePullPolicy: IfNotPresent
          command: ["python", "hello_db.py"]       # Day 4's writer: inserts one row per run
          env:
            - {name: NAME, value: "seed"}
            - {name: PGHOST, value: postgres.data}
            - {name: PGDATABASE, value: app}
            - {name: PGUSER, value: app}
            - name: PGPASSWORD
              valueFrom: {secretKeyRef: {name: db-credentials, key: PGPASSWORD}}
```

```bash
kubectl apply -f day-05-kubernetes-jobs/jobs/job-db-seed.yaml
kubectl wait --for=condition=complete job/db-seed --timeout=240s
kubectl get job db-seed
#  db-seed   Complete   5/5   40s   46s
kubectl get pods -l job-name=db-seed --sort-by=.status.startTime \
  -o custom-columns=POD:.metadata.name,PHASE:.status.phase,STARTED:.status.containerStatuses[0].state.terminated.startedAt
#  db-seed-ct8bf   Succeeded   2026-12-08T10:04:49Z   ┐ 2 at once
#  db-seed-qzhlj   Failed      2026-12-08T10:04:50Z   ┘          ← !
#  db-seed-plccd   Succeeded   2026-12-08T10:05:06Z   ┐ next 2
#  db-seed-qnfh7   Succeeded   2026-12-08T10:05:06Z   ┘
#  db-seed-2thl4   Succeeded   2026-12-08T10:05:17Z   ┐ last 2 (one replaces the failure)
#  db-seed-p4dqk   Succeeded   2026-12-08T10:05:18Z   ┘
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select source, name, count(*) from greetings group by 1,2;"
#   python | seed |     5
```

`-o custom-columns=NAME:jsonpath,...` prints exactly the fields you ask for: handy for "when did
each pod run".

**Why one pod failed: a real race condition.** This was a fresh database. The first two pods
started within a second of each other, and **both** ran `CREATE TABLE IF NOT EXISTS greetings`:

```bash
kubectl logs db-seed-qzhlj
#  psycopg2.errors.UniqueViolation: duplicate key value violates unique constraint "pg_type_typname_nsp_index"
#  DETAIL:  Key (typname, typnamespace)=(greetings, 2200) already exists.
```

Both checked "does it exist?" → no → both tried to create it → the second one collided. `IF NOT
EXISTS` is **not** safe against concurrent runs. The Job still finished `5/5` because
`backoffLimit: 3` allowed a retry, and the retry found the table. Lessons:

- Retries hide bugs. `5/5` looked fine; only the pod list showed a failure.
- Schema changes don't belong in parallel workers. Create the table **once, first**: a migration
  Job (Step 4) before the seed Job. On a database that already had the table (my first pass), all
  pods succeeded.

## Step 4. A database migration as a Job

A **migration** is a versioned change to the database schema ("add an index", "add a column"),
applied once per environment, in order. A Job fits: it runs once and reports success or failure,
and a release pipeline can wait for it.

File: `day-05-kubernetes-jobs/jobs/job-migration.yaml`

```yaml
apiVersion: v1
kind: ConfigMap                      # holds the SQL file; mounted into the pod as a real file
metadata:
  name: db-migrations
data:
  001_add_greetings_index.sql: |     # key = file name, value = file content ("|" keeps newlines)
    CREATE INDEX IF NOT EXISTS greetings_created_at_idx ON greetings (created_at);
    CREATE TABLE IF NOT EXISTS schema_migrations (
      version    TEXT PRIMARY KEY,
      applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    INSERT INTO schema_migrations (version) VALUES ('001') ON CONFLICT DO NOTHING;
---
apiVersion: batch/v1
kind: Job
metadata:
  name: db-migrate-001
spec:
  backoffLimit: 1
  ttlSecondsAfterFinished: 900
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: migrate
          image: postgres:16                 # only for its psql client
          command: ["psql", "-v", "ON_ERROR_STOP=1", "-f", "/migrations/001_add_greetings_index.sql"]
          env: [ ... PGHOST, PGDATABASE, PGUSER, PGPASSWORD from db-credentials ... ]
          volumeMounts:
            - name: migrations
              mountPath: /migrations         # every ConfigMap key appears as a file here
      volumes:
        - name: migrations
          configMap:
            name: db-migrations
```

- **`-v ON_ERROR_STOP=1`**: by default psql *continues* after a failing statement and exits 0.
  With this, the first error stops it with a non-zero exit, so the Job fails as it should.
- **Idempotent**: every statement is safe to run again: `IF NOT EXISTS` and
  `ON CONFLICT DO NOTHING` (version is the primary key). A retried Job or a second run doesn't
  break anything.
- **`schema_migrations`** is the ledger: which versions are applied, and when.

```bash
kubectl apply -f day-05-kubernetes-jobs/jobs/job-migration.yaml
kubectl wait --for=condition=complete job/db-migrate-001 --timeout=180s
kubectl logs job/db-migrate-001
#  CREATE INDEX
#  CREATE TABLE
#  INSERT 0 1                 ← 1 row inserted: version 001 recorded

kubectl delete job db-migrate-001 && kubectl apply -f day-05-kubernetes-jobs/jobs/job-migration.yaml
kubectl logs job/db-migrate-001
#  NOTICE:  relation "greetings_created_at_idx" already exists, skipping
#  CREATE INDEX
#  NOTICE:  relation "schema_migrations" already exists, skipping
#  CREATE TABLE
#  INSERT 0 0                 ← 0 rows: already recorded. Same end state, exit 0: idempotent

kubectl -n data exec postgres-0 -- psql -U app -d app -c "\d greetings" -c "select * from schema_migrations;"
#  Indexes:
#      "greetings_pkey" PRIMARY KEY, btree (id)
#      "greetings_created_at_idx" btree (created_at)
#   version |          applied_at
#   001     | 2026-12-08 10:05:55.120183+00
```

Why `delete` before re-applying: a Job's pod template is **immutable**, and a completed Job never
runs again. `kubectl apply` on an unchanged completed Job just says `unchanged`. To run it again,
delete it (or give it a new name: `db-migrate-001-rerun`).

> Real projects use a migration tool (Flyway, Liquibase, Alembic, golang-migrate) that keeps the
> ledger and ordering for you. The Job + ConfigMap pattern is the same idea with nothing installed.

## Step 5. CronJob: a Job on a schedule

File: `day-05-kubernetes-jobs/jobs/cronjob-hello.yaml`

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: hello-cron
spec:
  schedule: "*/1 * * * *"            # every minute (see the table below)
  concurrencyPolicy: Forbid          # if the previous run is still going, SKIP this one
  successfulJobsHistoryLimit: 3      # keep the last 3 successful Jobs (older ones are deleted)
  failedJobsHistoryLimit: 1          # keep the last failed Job
  jobTemplate:                       # a full Job spec, stamped out on every tick
    spec:
      backoffLimit: 1
      template:
        spec:
          restartPolicy: Never
          containers:
            - name: hello
              image: hello-py-app:1.0
              command: ["python", "hello_db.py"]
              env: [ NAME=cron, PGHOST=postgres.data, ... PGPASSWORD from db-credentials ]
```

**The schedule** is classic cron: five fields.

```
 ┌───────── minute        0-59
 │ ┌─────── hour          0-23
 │ │ ┌───── day of month  1-31
 │ │ │ ┌─── month         1-12
 │ │ │ │ ┌─ day of week   0-6 (Sunday = 0)
 * * * * *
```

(The comment in the course file says "day-of-day" for the last field; it's **day of week**.)

| Schedule | Means |
|---|---|
| `*/1 * * * *` | every minute |
| `*/5 * * * *` | every 5 minutes |
| `30 1 * * *` | every day at 01:30 |
| `0 9 * * 1-5` | 09:00 Monday to Friday |
| `0 0 1 * *` | midnight on the 1st of every month |

Times are in the controller's time zone (UTC on kind) unless you set `spec.timeZone:
"Europe/Berlin"`. crontab.guru explains any expression in plain words.

**`concurrencyPolicy`**, what happens when a run is due while the previous one is still running:

| Value | Does |
|---|---|
| `Allow` (default) | start another; both run at once |
| `Forbid` | skip the new run |
| `Replace` | stop the running Job, start the new one |

Run it and wait at least 2 minutes:

```bash
kubectl apply -f day-05-kubernetes-jobs/jobs/cronjob-hello.yaml
kubectl get cronjob hello-cron
#  NAME         SCHEDULE      TIMEZONE   SUSPEND   ACTIVE   LAST SCHEDULE   AGE
#  hello-cron   */1 * * * *   <none>     False     0        20s             8m2s
kubectl get jobs
#  hello-cron-29933760   Complete   1/1   10s   2m30s
#  hello-cron-29933761   Complete   1/1   9s    90s
#  hello-cron-29933762   Complete   1/1   9s    30s      ← only 3 kept (successfulJobsHistoryLimit)
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select name, count(*) from greetings where name='cron' group by 1;"
#   cron |     8
```

Pause and resume, without deleting anything:

```bash
kubectl patch cronjob hello-cron -p '{"spec":{"suspend":true}}'
kubectl get cronjob hello-cron                # SUSPEND True; LAST SCHEDULE stops moving
# ... wait 2+ minutes: no new hello-cron-... Jobs, the cron row count stays the same
kubectl patch cronjob hello-cron -p '{"spec":{"suspend":false}}'
```

`kubectl patch -p '<json>'` changes just the given fields of a live object. Like `kubectl scale`
on Day 3, it's a live change: your YAML file doesn't know about it.

Don't want to wait a minute? Start one run right now from the CronJob's template:

```bash
kubectl create job hello-cron-manual --from=cronjob/hello-cron
```

## Step 6. Choosing

Ask two questions: **should the process end?** and **what starts it?**

| Should it end? | Started by | Object |
|---|---|---|
| no (serves, listens, consumes) | always on | **Deployment** |
| yes | a person, a pipeline, an event | **Job** |
| yes | the clock | **CronJob** |

Running tests on each commit is a **Job** (created by CI per commit), not a CronJob: it repeats,
but not on a clock.

---

# Part D: Clean up

```bash
kubectl delete job hello-python db-seed db-migrate-001 --ignore-not-found
kubectl delete cronjob hello-cron                     # also deletes the Jobs it created
kubectl delete configmap db-migrations
# Keep Postgres for later days, or remove it with: kubectl delete ns data
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `spec.template.spec.restartPolicy: Unsupported value: "Always"` | Jobs only accept `Never`/`OnFailure` | set `restartPolicy: Never` |
| `field is immutable` on `kubectl apply` | you changed `template`, `completions` or `parallelism` of an existing Job | `kubectl delete job NAME`, then apply |
| `kubectl apply` says `unchanged` and nothing runs | a completed Job doesn't run again | delete it first, or use a new name |
| `kubectl get jobs` is empty, though it ran | `ttlSecondsAfterFinished` already deleted it | read results from the database or logs elsewhere; raise the TTL while learning |
| Job `Failed`, reason `BackoffLimitExceeded` | every attempt failed | `kubectl logs -l job-name=NAME --tail=20` for the attempts |
| Job `Failed`, reason `DeadlineExceeded` | `activeDeadlineSeconds` passed | the work is too slow or stuck; raise it or fix the hang |
| Seed Job `5/5` but some pods `Failed`, `UniqueViolation ... pg_type_typname_nsp_index` | parallel `CREATE TABLE IF NOT EXISTS` race | create the schema in a migration Job first |
| Migration Job "succeeds" although a statement failed | psql continues after errors by default | `psql -v ON_ERROR_STOP=1` |
| Job pods `CreateContainerConfigError` | `db-credentials` missing in this namespace | `kubectl create secret generic db-credentials --from-literal=PGPASSWORD=...` |
| CronJob never creates Jobs | `suspend: true`, wrong schedule, or you waited < 1 min | `kubectl get cronjob` (SUSPEND, LAST SCHEDULE); check the schedule on crontab.guru |
| `hello-go:1.0` failing variant: `sh: not found` | the image is `FROM scratch`, no shell | fail it another way, e.g. `command: ["/nope"]` (→ `StartError`) |

---

# Part F: Cheat sheet

```bash
# Jobs
kubectl apply -f job.yaml
kubectl get jobs
kubectl get pods -l job-name=NAME
kubectl logs job/NAME                     # one pod;  -l job-name=NAME for all attempts
kubectl wait --for=condition=complete job/NAME --timeout=120s
kubectl wait --for=condition=failed   job/NAME --timeout=120s
kubectl describe job NAME                 # Pods Statuses + Events (BackoffLimitExceeded, ...)
kubectl delete job NAME                   # needed before re-running

# CronJobs
kubectl get cronjob
kubectl create job NAME --from=cronjob/CRON          # run now
kubectl patch cronjob CRON -p '{"spec":{"suspend":true}}'

# Job spec knobs
#   completions / parallelism / backoffLimit / activeDeadlineSeconds / ttlSecondsAfterFinished
# CronJob spec knobs
#   schedule / timeZone / concurrencyPolicy / suspend / successfulJobsHistoryLimit / failedJobsHistoryLimit
```
