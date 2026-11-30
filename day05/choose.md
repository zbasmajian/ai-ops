# Day 5 · Exercise 4 — Pick the right object

For each task: **Deployment**, **Job**, or **CronJob**, with a one-line reason.

The deciding question is **how long should the process run, and what triggers it?**
- runs **forever / serves requests** → **Deployment** (`restartPolicy: Always`, self-heals)
- runs **once to completion**, triggered by an event/command → **Job** (`restartPolicy: Never`/`OnFailure`)
- runs **once to completion, repeatedly, on a clock** → **CronJob** (a Job factory on a `schedule`)

| # | Task | Object | Why |
|---|---|---|---|
| 1 | A REST API that serves customers. | **Deployment** | Long-running service that must stay up and self-heal; a clean exit should be restarted, not treated as "done." |
| 2 | Re-index search data every night at 01:30. | **CronJob** | Recurring work on a fixed clock time — that is exactly what a `schedule` (`30 1 * * *`) is for. |
| 3 | A one-time import of 50,000 rows from a CSV. | **Job** | Finite work that runs once to completion and then stops; `backoffLimit` retries it if it fails. |
| 4 | A worker that reads from a NATS stream forever. | **Deployment** | Continuous consumer with no natural end — it must run indefinitely and be restarted if it dies. |
| 5 | A DB migration that must succeed before a release. | **Job** | Run-once task whose success/failure is the gate; `Complete` vs `Failed` is the signal the release waits on. |
| 6 | Health-check that pings a vendor API every 5 minutes. | **CronJob** | Recurring on a schedule (`*/5 * * * *`); each check is a short run-once task. |
| 7 | Run the unit tests of your service on each commit. | **Job** | Run-once to completion, but triggered **per commit by CI**, not by the clock — so a Job the pipeline creates, not a CronJob. |

## The two easy-to-confuse pairs

- **Job vs CronJob (#3/#5 vs #2/#6/#7):** both run finite work to completion. The split is
  the **trigger** — a CronJob is only for work driven by a **time schedule**. Event- or
  commit-triggered run-once work (#7) is a **Job** created by whatever triggers it (CI),
  even though it "repeats," because the repetition isn't on a clock.
- **Deployment vs Job (#1/#4 vs #3/#5):** both can run the same image; the split is
  whether the process is **supposed to end**. A server/consumer that exits is a problem
  (Deployment restarts it); a batch task that exits 0 is success (Job marks it done).
