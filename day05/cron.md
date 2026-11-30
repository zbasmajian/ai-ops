# Day 5 · Exercise 3 — A CronJob that ran

Apply `cronjob-hello.yaml`, let it run until at least two scheduled Jobs have completed,
verify the rows it wrote, then **suspend** it and show it stops creating Jobs. Extra:
a `*/2` + `concurrencyPolicy: Replace` variant.

The CronJob runs `hello_db.py` every minute with `NAME=cron`, so each run inserts one
`greetings` row with `name='cron'`.

Manifests: [`jobs/cronjob-hello.yaml`](jobs/cronjob-hello.yaml) and the extra-credit
variant [`jobs/cronjob-hello-2min.yaml`](jobs/cronjob-hello-2min.yaml).

---

## Apply and let it run

```bash
kubectl apply -f jobs/cronjob-hello.yaml
# ...wait several minutes (I read ahead while it ran)...
kubectl get cronjob hello-cron
kubectl get jobs | grep hello-cron
```

**`kubectl get cronjob`** while running:
```
NAME         SCHEDULE      TIMEZONE   SUSPEND   ACTIVE   LAST SCHEDULE   AGE
hello-cron   */1 * * * *   <none>     False     0        20s             8m2s
```

**`kubectl get jobs`** — multiple `hello-cron-<timestamp>` Jobs, each `Complete 1/1`
(only the last 3 are retained because `successfulJobsHistoryLimit: 3`):
```
NAME                  STATUS     COMPLETIONS   DURATION   AGE
hello-cron-29933760   Complete   1/1           10s        2m30s
hello-cron-29933761   Complete   1/1           9s         90s
hello-cron-29933762   Complete   1/1           9s         30s
```

The Job name suffix (`29933760`, `29933761`, …) increments once per minute — that's the
scheduler firing on each minute boundary. Well past the "at least two" requirement.

**Rows written** (`name='cron'`) — 8 completed runs had landed by this point:
```
 name | count
------+-------
 cron |     8
```

---

## Suspend it, and prove it stops

```bash
kubectl patch cronjob hello-cron -p '{"spec":{"suspend":true}}'
kubectl get cronjob hello-cron
```

At suspend (08:03:25 UTC): `SUSPEND True`, newest Job `hello-cron-29933763`, cron rows = 9.

```
NAME         SCHEDULE      TIMEZONE   SUSPEND   ACTIVE   LAST SCHEDULE   AGE
hello-cron   */1 * * * *   <none>     True      0        25s             9m7s
```

**Proof it stopped** — rechecked at 08:05:22 UTC, after the 08:04:00 **and** 08:05:00
minute boundaries passed (so two new Jobs *would* have been created if it were still
active):
```
### cronjob (SUSPEND still True, ACTIVE 0, LAST SCHEDULE frozen):
hello-cron   */1 * * * *   True   0   2m26s   11m

### jobs — newest is STILL hello-cron-29933763 (no ...764, no ...765):
hello-cron-29933761   Complete   1/1
hello-cron-29933762   Complete   1/1
hello-cron-29933763   Complete   1/1

### cron row count — still 9, unchanged since suspend:
 count
-------
     9
```

No new Jobs, no new rows across two minute boundaries. `suspend: true` tells the CronJob
controller to stop creating Jobs on schedule; existing Jobs and their history are left
alone. (Resume with `kubectl patch cronjob hello-cron -p '{"spec":{"suspend":false}}'`.)

---

## Extra credit: `*/2` schedule + `concurrencyPolicy: Replace`

[`jobs/cronjob-hello-2min.yaml`](jobs/cronjob-hello-2min.yaml) changes two fields:
```yaml
schedule: "*/2 * * * *"        # fire every 2 minutes instead of every minute
concurrencyPolicy: Replace     # was Forbid
```

**One-sentence explanation:** the Job now fires every 2 minutes instead of every 1, and
`concurrencyPolicy: Replace` means that if a scheduled run comes due while the previous
Job is still running, Kubernetes **kills the still-running previous Job and starts the new
one** — whereas the original `Forbid` would instead **skip** the new run until the
previous one finished.

---

## Takeaways

- A **CronJob** is a factory for **Jobs**: on each `schedule` tick it stamps out a new Job
  (named `<cronjob>-<timestamp>`), which runs to completion like any other Job.
- `successfulJobsHistoryLimit` / `failedJobsHistoryLimit` cap how many finished Jobs are
  kept — that's why only the last few show up in `kubectl get jobs`, even though many ran.
- `suspend: true` is the clean "pause" switch — it halts new scheduling without deleting
  the CronJob or its history.
- `concurrencyPolicy` decides what happens when runs overlap: `Forbid` (skip the new one),
  `Replace` (cancel the old, start the new), or `Allow` (run both at once).
