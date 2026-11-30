# Day 5 · Exercise 2 — Seed, then migrate

Two parts: (1) run the parallel seed Job, then re-run it with more parallelism and watch
how many pods run at once; (2) write and apply a new idempotent migration (`002`) and run
it twice.

All Postgres commands target the `data` namespace (`-n data`); the seed/migrate Jobs run
in `default` and reach the DB at `postgres.data:5432`.

Manifests: [`jobs/job-db-seed.yaml`](jobs/job-db-seed.yaml) (my copy: completions 8,
parallelism 4) and [`jobs/job-migration-002.yaml`](jobs/job-migration-002.yaml).

---

## Part 1 — seed, then seed harder

`job-db-seed` runs `hello_db.py` once per completion; each run inserts one `greetings`
row with `name='seed'`. So **rows added = completions**.

| Step | completions / parallelism | Command | `seed` rows after |
|---|---|---|---|
| Baseline | — | (already present from the walkthrough) | **5** |
| Run #1 | 5 / 2 | `kubectl apply -f jobs/job-db-seed-5x2.yaml` | **10** (+5) |
| Run #2 | 8 / 4 | delete old Job, then `kubectl apply -f jobs/job-db-seed.yaml` | **18** (+8) |

```bash
# Run #2: the exercise requires deleting the old Job first (a completed Job won't re-run,
# and completions/parallelism are immutable on an existing Job).
kubectl delete job db-seed
kubectl apply -f jobs/job-db-seed.yaml        # completions: 8, parallelism: 4
kubectl wait --for=condition=complete job/db-seed --timeout=180s
kubectl get job db-seed                        # COMPLETIONS 8/8
```

### Pod-concurrency observation (parallelism: 4)

`parallelism: 4` means Kubernetes keeps **at most 4 pods running at once**, launching the
next as each finishes, until 8 have completed. Proof from the pods' start times — the
first **4 start together (~07:57:22Z)**, the next **4 start in a second wave (~07:57:46Z+)**
as slots free up:

```
POD             PHASE       START(container)
db-seed-7qgkz   Succeeded   2026-11-30T07:57:22Z   ┐
db-seed-9jv79   Succeeded   2026-11-30T07:57:22Z   │ wave 1 — 4 pods at once
db-seed-zc6jr   Succeeded   2026-11-30T07:57:22Z   │
db-seed-jtf65   Succeeded   2026-11-30T07:57:23Z   ┘
db-seed-q27hh   Succeeded   2026-11-30T07:57:46Z   ┐
db-seed-wjldc   Succeeded   2026-11-30T07:57:50Z   │ wave 2 — next 4, as earlier ones finish
db-seed-9w4z8   Succeeded   2026-11-30T07:57:54Z   │
db-seed-m5fhc   Succeeded   2026-11-30T07:57:56Z   ┘
```

`db-seed   Complete   8/8`. (With 5/2 the same effect holds with 2 at a time instead of 4.)

---

## Part 2 — a new, idempotent migration (002)

[`jobs/job-migration-002.yaml`](jobs/job-migration-002.yaml) ships the SQL in a ConfigMap
(`db-migrations-002`) mounted at `/migrations`; a `postgres:16` Job runs it with
`psql -v ON_ERROR_STOP=1 -f`. The SQL creates an index on `greetings(source)` and records
version `002`, and is idempotent:

```sql
CREATE TABLE IF NOT EXISTS schema_migrations (version TEXT PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE INDEX IF NOT EXISTS greetings_source_idx ON greetings (source);
INSERT INTO schema_migrations (version) VALUES ('002') ON CONFLICT DO NOTHING;
```

Idempotency comes from three guards: `CREATE TABLE IF NOT EXISTS`, `CREATE INDEX IF NOT
EXISTS`, and `INSERT ... ON CONFLICT DO NOTHING` (version is the PRIMARY KEY).

### Run it twice (delete the Job between runs)

```bash
kubectl apply -f jobs/job-migration-002.yaml
kubectl wait --for=condition=complete job/db-migrate-002 --timeout=120s
kubectl logs job/db-migrate-002
kubectl delete job db-migrate-002
kubectl apply -f jobs/job-migration-002.yaml
kubectl logs job/db-migrate-002
```

**Run 1 logs** — the index is created, version 002 is inserted:
```
NOTICE:  relation "schema_migrations" already exists, skipping
CREATE TABLE
CREATE INDEX
INSERT 0 1
```

**Run 2 logs** — everything already exists, nothing changes, still exits 0 (no error):
```
NOTICE:  relation "schema_migrations" already exists, skipping
CREATE TABLE
NOTICE:  relation "greetings_source_idx" already exists, skipping
CREATE INDEX
INSERT 0 0
```

The difference `INSERT 0 1` (run 1) vs `INSERT 0 0` (run 2) is the idempotency proof: the
second insert of version `'002'` hit the primary key and was ignored by `ON CONFLICT DO
NOTHING`.

### Final schema state

`\d greetings` — both migration indexes are present (`greetings_created_at_idx` from 001,
`greetings_source_idx` from 002):
```
Indexes:
    "greetings_pkey" PRIMARY KEY, btree (id)
    "greetings_created_at_idx" btree (created_at)
    "greetings_source_idx" btree (source)
```

`select * from schema_migrations` — both migrations recorded:
```
 version |          applied_at
---------+-------------------------------
 001     | 2026-11-30 07:26:51.870137+00
 002     | 2026-11-30 08:00:38.646108+00
```

---

## Takeaways

- **`completions` = how many successful runs; `parallelism` = how many at once.** Rows
  added equals completions; parallelism only changes how fast, not how many.
- `completions`/`parallelism` are **immutable** on a running Job — to change them you must
  delete and re-apply.
- An **idempotent** migration (`IF NOT EXISTS`, `ON CONFLICT DO NOTHING`) can be applied
  repeatedly with the same end state and no error — essential because a Job may be retried
  and migrations may be re-run across environments. `schema_migrations` is the ledger that
  records which versions have been applied.
