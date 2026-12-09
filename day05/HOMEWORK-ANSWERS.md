# Day 5 homework: answers, in detail

Assignments: `day-05-kubernetes-jobs/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day05/`. Run every command
in Git Bash with `export MSYS_NO_PATHCONV=1`.

Before you start (tutorial Part A): Postgres in `data`, `db-credentials` in `default`, images
`hello-go:1.0` and `hello-py-app:1.0` loaded into kind.

All four deliverables exist in this folder from my first pass (2026-11-30), with real output. This
file walks through each solution, adds what a re-run on 2026-12-08 showed, and flags what to fix.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Your own one-shot Job | `jobs/hello-go.yaml`, `job-notes.md` | ✅ (+ `jobs/hello-go-fail.yaml`) |
| 2 | Seed, then migrate | `seed-and-migrate.md` + `jobs/job-migration-002.yaml` | ✅ |
| 3 | A CronJob that ran | `cron.md` | ✅ (+ `jobs/cronjob-hello-2min.yaml`) |
| 4 | Pick the right object | `choose.md` | ✅ |

---

## Exercise 1: Your own one-shot Job

> Write `jobs/hello-go.yaml` from scratch: `hello-go:1.0` once, `NAME` = your name,
> `backoffLimit: 1`, `ttlSecondsAfterFinished: 300`. Apply, read the log, then make a failing
> variant and observe the retries. Deliverable: `job-notes.md` with `get job` at start and end, the
> logs, and for the failing variant the number of pods and the condition reason.

### Solution: [`jobs/hello-go.yaml`](jobs/hello-go.yaml)

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: hello-go
spec:
  backoffLimit: 1                  # 1 retry → at most 2 pods
  ttlSecondsAfterFinished: 300     # auto-delete 5 minutes after finishing
  template:
    spec:
      restartPolicy: Never         # Jobs: Never or OnFailure
      containers:
        - name: hello
          image: hello-go:1.0
          imagePullPolicy: IfNotPresent
          env:
            - name: NAME
              value: "Zohrab"
```

```bash
kubectl apply -f jobs/hello-go.yaml && kubectl get job hello-go          # start
kubectl wait --for=condition=complete job/hello-go --timeout=90s
kubectl get job hello-go                                                  # end
kubectl logs job/hello-go
```

To catch the "start" state (`Running`, `0/1`), run `get` immediately after `apply`, or watch it:
`kubectl get job hello-go -w`. The Go binary finishes in well under a second, so by the time you
type the next command it's usually `Complete` already. My notes show exactly that (Complete 1/1 at
14 s), which is fine; say so in the notes, as I did.

### The failing variant: [`jobs/hello-go-fail.yaml`](jobs/hello-go-fail.yaml)

`hello-go:1.0` is `FROM scratch`: no shell, so `sh -c "exit 1"` is impossible. Options:

| Way to fail | Pod status | Note |
|---|---|---|
| `command: ["/nope"]` (my choice) | `StartError` | the process never starts: `exec: "/nope": stat /nope: no such file or directory` |
| a different image: `busybox` with `sh -c 'exit 1'` | `Error` | a real non-zero exit (the course's `job-fail.yaml`) |
| `image: hello-go:9.9` | `ErrImagePull` | doesn't test retries: image pull errors don't count against `backoffLimit`, the pod just waits |

### Proof (my `job-notes.md`)

```
hello-go        Complete   1/1   10s
Hello, Zohrab! from Go go1.23.12 on hello-go-jkfv4

hello-go-fail-krrc4   0/1   StartError   0   27s
hello-go-fail-mxhcf   0/1   StartError   0   12s           ← 2 pods = 1 + backoffLimit 1
hello-go-fail         Failed   0/1   39s
Warning  BackoffLimitExceeded  job-controller  Job has reached the specified backoff limit
```

**Answer: 2 pods, condition reason `BackoffLimitExceeded`.**

### Things to notice

- `ttlSecondsAfterFinished: 300`: 5 minutes later, both Jobs and their pods are gone. Capture your
  output before that.
- In my clone, `hello-go.yaml` also ended up in the **course** folder
  (`day-05-kubernetes-jobs/jobs/hello-go.yaml`). Keep your work in `heyjobs-labs/` only;
  `git -C ~/aiops-training status` shows such strays.

---

## Exercise 2: Seed, then migrate

> 1. Run `job-db-seed.yaml` (≥ 5 seed rows); change your copy to `completions: 8`,
> `parallelism: 4`, delete the old Job, run it again, watch the concurrency. 2. Write migration
> `002_add_source_index.sql` in `jobs/job-migration-002.yaml`: an index on `greetings(source)`,
> record `002`, idempotent, run twice. Deliverable: `seed-and-migrate.md`.

### Solution, part 1

```bash
kubectl apply -f jobs/job-db-seed-5x2.yaml                     # the course's 5/2 version
kubectl wait --for=condition=complete job/db-seed --timeout=180s
kubectl delete job db-seed                                      # completions/parallelism are immutable
kubectl apply -f jobs/job-db-seed.yaml                          # my copy: completions 8, parallelism 4
kubectl get pods -l job-name=db-seed -w                         # watch: 4 Running at once
kubectl get pods -l job-name=db-seed --sort-by=.status.startTime \
  -o custom-columns=POD:.metadata.name,PHASE:.status.phase,START:.status.containerStatuses[0].state.terminated.startedAt
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select name, count(*) from greetings where name='seed' group by 1;"
```

### Proof (my `seed-and-migrate.md`)

| Run | completions / parallelism | seed rows after |
|---|---|---|
| baseline (walkthrough) | 5 / 2 | 5 |
| run 1 | 5 / 2 | 10 |
| run 2 | 8 / 4 | 18 |

```
db-seed-7qgkz   Succeeded   07:57:22Z   ┐
db-seed-9jv79   Succeeded   07:57:22Z   │ wave 1: 4 at once
db-seed-zc6jr   Succeeded   07:57:22Z   │
db-seed-jtf65   Succeeded   07:57:23Z   ┘
db-seed-q27hh   Succeeded   07:57:46Z   ┐
db-seed-wjldc   Succeeded   07:57:50Z   │ wave 2: each starts as a slot frees up
db-seed-9w4z8   Succeeded   07:57:54Z   │
db-seed-m5fhc   Succeeded   07:57:56Z   ┘
```

**Rows added = completions; parallelism only changes how fast.** Wave 2 isn't a block: pods start
one by one as earlier ones finish, so at most 4 run at any moment.

### Something the re-run showed (2026-12-08)

On a **fresh** database, the 5/2 seed Job finished `5/5`, but with **6 pods, one `Failed`**:

```
psycopg2.errors.UniqueViolation: duplicate key value violates unique constraint "pg_type_typname_nsp_index"
DETAIL:  Key (typname, typnamespace)=(greetings, 2200) already exists.
```

Two pods ran `CREATE TABLE IF NOT EXISTS greetings` in the same second; both saw "doesn't exist",
and the second create collided. `backoffLimit: 3` retried it and the Job still looked green. Worth
one sentence in `seed-and-migrate.md`: `IF NOT EXISTS` is idempotent for runs **in sequence**, not
for runs **at the same time**. Schema setup belongs in a migration Job before the parallel workers.
My first pass didn't hit it because the table already existed from Day 4.

### Solution, part 2: [`jobs/job-migration-002.yaml`](jobs/job-migration-002.yaml)

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: db-migrations-002                  # own name: doesn't overwrite 001's ConfigMap
data:
  002_add_source_index.sql: |
    CREATE TABLE IF NOT EXISTS schema_migrations (       -- self-contained: works even if 001 never ran
      version    TEXT PRIMARY KEY,
      applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE INDEX IF NOT EXISTS greetings_source_idx ON greetings (source);
    INSERT INTO schema_migrations (version) VALUES ('002') ON CONFLICT DO NOTHING;
---
apiVersion: batch/v1
kind: Job
metadata:
  name: db-migrate-002
spec:
  backoffLimit: 1
  ttlSecondsAfterFinished: 900
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: migrate
          image: postgres:16
          command: ["psql", "-v", "ON_ERROR_STOP=1", "-f", "/migrations/002_add_source_index.sql"]
          env: [ PGHOST=postgres.data, PGDATABASE=app, PGUSER=app, PGPASSWORD from db-credentials ]
          volumeMounts: [{name: migrations, mountPath: /migrations}]
      volumes:
        - name: migrations
          configMap: {name: db-migrations-002}
```

Three idempotency guards: `CREATE TABLE IF NOT EXISTS`, `CREATE INDEX IF NOT EXISTS`,
`INSERT ... ON CONFLICT DO NOTHING`.

```bash
kubectl apply -f jobs/job-migration-002.yaml
kubectl wait --for=condition=complete job/db-migrate-002 --timeout=120s && kubectl logs job/db-migrate-002
kubectl delete job db-migrate-002
kubectl apply -f jobs/job-migration-002.yaml
kubectl wait --for=condition=complete job/db-migrate-002 --timeout=120s && kubectl logs job/db-migrate-002
kubectl -n data exec postgres-0 -- psql -U app -d app -c "\d greetings" -c "select * from schema_migrations;"
```

### Proof (re-run on 2026-12-08, same result as my first pass)

```
# run 1                                            # run 2
CREATE TABLE                                       NOTICE: relation "schema_migrations" already exists, skipping
CREATE INDEX                                       CREATE TABLE
INSERT 0 1        ← version 002 recorded           NOTICE: relation "greetings_source_idx" already exists, skipping
                                                   CREATE INDEX
                                                   INSERT 0 0        ← nothing to do, still exit 0
Indexes:
    "greetings_pkey" PRIMARY KEY, btree (id)
    "greetings_created_at_idx" btree (created_at)       ← 001
    "greetings_source_idx" btree (source)                ← 002
 version |          applied_at
 001     | 2026-11-30 07:26:51.870137+00
 002     | 2026-11-30 08:00:38.646108+00
```

### Things to notice

- `INSERT 0 1` vs `INSERT 0 0` is the cleanest idempotency proof: same statement, different
  effect, no error.
- `CREATE INDEX` locks writes to the table while it builds. On a big production table you'd use
  `CREATE INDEX CONCURRENTLY IF NOT EXISTS ...`, which can't run inside a transaction (psql `-f`
  doesn't wrap one, so it would work here).

---

## Exercise 3: A CronJob that ran

> Apply `cronjob-hello.yaml`, let ≥ 2 scheduled Jobs complete, verify the `name='cron'` rows,
> suspend it and show it stops. Extra: every 2 minutes + `concurrencyPolicy: Replace`, explain in
> one sentence. Deliverable: `cron.md`.

### Solution

```bash
kubectl apply -f jobs/cronjob-hello.yaml
# wait ≥ 2–3 minutes
kubectl get cronjob hello-cron
kubectl get jobs | grep hello-cron
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select name, count(*) from greetings where name='cron' group by 1;"

kubectl patch cronjob hello-cron -p '{"spec":{"suspend":true}}'
date -u; kubectl get jobs | grep hello-cron | tail -1          # note the newest Job and the time
# wait past two minute boundaries
date -u; kubectl get cronjob hello-cron; kubectl get jobs | grep hello-cron | tail -1   # same newest Job
```

### Proof (my `cron.md`)

```
hello-cron   */1 * * * *   <none>   False   0   20s   8m2s
hello-cron-29933760   Complete   1/1   10s   2m30s
hello-cron-29933761   Complete   1/1   9s    90s
hello-cron-29933762   Complete   1/1   9s    30s
 cron |     8

# suspended at 08:03:25 (newest: hello-cron-29933763, 9 rows); checked again at 08:05:22:
hello-cron   */1 * * * *   True   0   2m26s   11m
newest Job still hello-cron-29933763, cron rows still 9
```

Two minute boundaries passed with no new Job and no new row: suspend works.

### The extra: model answer

[`jobs/cronjob-hello-2min.yaml`](jobs/cronjob-hello-2min.yaml): `schedule: "*/2 * * * *"` and
`concurrencyPolicy: Replace`.

> It now fires every 2 minutes instead of every minute, and if a run comes due while the previous
> Job is still running, Kubernetes deletes the running Job and starts the new one, where `Forbid`
> would have skipped the new run.

(For this script, which finishes in seconds, the policy never matters in practice; it would for a
job that sometimes takes longer than its interval.)

### Things to notice

- Only 3 Jobs are visible although 8+ ran: `successfulJobsHistoryLimit: 3`. The rows in Postgres
  are the complete record.
- Apply the 2-minute file over the existing CronJob (same name `hello-cron`) and the change shows
  as `configured`; existing Jobs are untouched.
- Unsuspend or delete it when done, or it keeps writing a row per minute:
  `kubectl delete cronjob hello-cron`.

---

## Exercise 4: Pick the right object

> Deployment, Job or CronJob for seven tasks, one-line reason each. Deliverable: `choose.md`.

### Model answer (matches my `choose.md`)

| # | Task | Object | Why |
|---|---|---|---|
| 1 | REST API serving customers | **Deployment** | must run forever and be restarted if it stops |
| 2 | Re-index search every night at 01:30 | **CronJob** | finite work on a clock: `30 1 * * *` |
| 3 | One-time import of 50,000 CSV rows | **Job** | runs once to completion; `backoffLimit` retries it |
| 4 | Worker reading a NATS stream forever | **Deployment** | a consumer has no natural end |
| 5 | DB migration that must succeed before a release | **Job** | its `Complete`/`Failed` is the gate the release waits for |
| 6 | Ping a vendor API every 5 minutes | **CronJob** | short check on a clock: `*/5 * * * *` |
| 7 | Unit tests on each commit | **Job** | finite, but triggered by CI per commit, not by time |

The rule in one line: **should it end?** no → Deployment; yes → **what starts it?** the clock →
CronJob, anything else → Job.

Two refinements worth knowing:

- **#5** is often run by the deploy tool rather than by hand: a Helm `pre-upgrade` hook, an Argo CD
  `PreSync` hook, or an init container. Underneath it's still a Job (or a run-to-completion
  container).
- **#7**: in practice the CI system (GitHub Actions, Forgejo runner on Day 10) usually runs tests
  in its own runner; when tests do run inside Kubernetes, it's as a Job the pipeline creates.
