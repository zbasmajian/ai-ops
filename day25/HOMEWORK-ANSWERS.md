# Day 25 homework: worked answers

PowerShell 5.1. `$P`, `$COURSE`, `$APPS` as in [`TUTORIAL.md`](TUTORIAL.md) Part C. "Real" = I
ran it on 2026-12-11; "expected (not run)" = I didn't.

---

## Exercise 1: template variants (canary, Go)

**Files:** [`template-extras\canary\k8s\canary.yaml`](template-extras/canary/k8s/canary.yaml),
[`template-extras\canary\k8s\ingressroute.yaml`](template-extras/canary/k8s/ingressroute.yaml),
[`template-extras\lang-go\`](template-extras/lang-go/), wired into [`platform.ps1`](platform.ps1)
as `-Canary` and `-Lang go`.

**Canary variant.** Same idea as Day 22 Homework 3:

- `canary.yaml`: Flagger `Canary` targeting `Deployment/__APP__`, `provider: traefik`, service port
  80 → `http`; analysis `interval: 15s`, `threshold: 3`, `stepWeight: 10`, `maxWeight: 50`,
  `request-success-rate` ≥ 99 and `request-duration` ≤ 500 ms; webhooks: a **pre-rollout smoke
  test** (`curl -sf http://__APP__-canary.__APP__/readyz`, so a canary that can't reach its
  database never gets traffic) and a **load test** (`hey` on `/healthz`) through the loadtester.
- `ingressroute.yaml`: routes to `kind: TraefikService` `__APP__-__APP__-80` (the weighted service
  Flagger creates) instead of the plain Service.
- `-Canary` deletes `k8s\service.yaml`: Flagger creates `__APP__`, `-primary`, `-canary` Services
  itself, and a hand-written one would fight it.
- Needs Day 22's Flagger + loadtester in the cluster. Not applied; manifests from the same pattern as
  Day 22, which rendered and dry-ran cleanly.

**Go variant.** `main.go` with the same contract as `app.py` (`/`, `/healthz`, `/readyz`,
`/version` reading `APP_VERSION`/`GIT_SHA`), routes built in a `newHandler()` function so
`main_test.go` can test them with `httptest` without opening a port; `go.mod` (`module
example.com/__APP__`, `go 1.23`, no dependencies); multi-stage `Dockerfile` (`golang:1.23` →
`gcr.io/distroless/static-debian12:nonroot`, `CGO_ENABLED=0`, `USER 65532:65532`); CI runs `go vet`
and `go test -cover` in a `golang:1.23` container. `-Lang go` removes the Python files (`app.py`,
`requirements.txt`, `tests\`, `Dockerfile`, `.dockerignore`) and copies these in.

Real run of the generator:

```
created ...\stock-api  (lang: go, canary)
stock-api\.dockerignore  .gitignore  Dockerfile  gatus-endpoint.yaml  go.mod  main.go  main_test.go
README.md  renovate.json  .forgejo\workflows\ci.yaml  docs\...  k8s\canary.yaml  k8s\deployment.yaml
k8s\ingressroute.yaml  k8s\namespace.yaml  k8s\networkpolicy.yaml          (no service.yaml)
leftover __APP__: 0
```

Not run: compiling/testing the Go code (`docker run --rm -v "${PWD}:/src" -w /src golang:1.23 go
test ./...`). Two things to check when you do: the template's `deployment.yaml` sets
`runAsUser: 10001`, which overrides the image's 65532; fine (distroless static doesn't care), but
keep them consistent if you prefer. And the Python-specific README lines ("pip install") need editing.

---

## Exercise 2: a connection limit per app

**File:** [`provision-db.ps1`](provision-db.ps1), `-ConnectionLimit` (default 20, allowed 1–500).

The added SQL (real, from `-DryRun`):

```
\set connlimit 20
SELECT format('ALTER ROLE %I CONNECTION LIMIT %s', :'role', :connlimit) \gexec
```

`ALTER`, not part of `CREATE ROLE`, so re-running the script also changes the limit of an existing
role. `%s` is fine for a number because `[ValidateRange(1,500)] [int]` already guarantees it's one.

**Why 20.** Postgres' default `max_connections` is 100, of which 3 are reserved for superusers →
97 for apps. A template app runs 2 replicas with a pool of ~5 → 10; during a rolling update old and
new pods overlap → 20. So ~4 apps at their limit fill the server: past that, put **PgBouncer** in
front (many client connections → few server connections) rather than raising limits.

Real test against a local `postgres:17-alpine` container (beta provisioned with `-ConnectionLimit 2`,
two `psql` sessions held open with `pg_sleep`, then a third):

```
 rolname | rolconnlimit
---------+--------------
 beta    |            2
 alpha   |           20

psql: error: connection to server at "127.0.0.1", port 5432 failed: FATAL:  too many connections for role "beta"
```

On the cluster (expected (not run)):

```powershell
& $P db orders-api                               # default limit 20
kubectl -n platform-data exec sts/postgres -- psql -U postgres -c "SELECT rolname, rolconnlimit FROM pg_roles WHERE rolname='orders_api'"
```

---

## Exercise 3: prove one tenant can't read another's data

Two apps, `alpha` and `beta`, each with its role and database (`provision-db.ps1 alpha`, `... beta`).

**a) alpha cannot connect to beta** (real, local container):

```
psql: error: connection to server at "127.0.0.1", port 5432 failed: FATAL:  permission denied for database "beta"
DETAIL:  User does not have CONNECT privilege.
```

while `alpha` → `alpha` works. On the cluster:

```powershell
$pw = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n alpha get secret alpha-db -o jsonpath='{.data.PGPASSWORD}')))
kubectl -n platform-data exec sts/postgres -- env "PGPASSWORD=$pw" psql -h 127.0.0.1 -U alpha -d beta -c 'SELECT 1'
#  FATAL:  permission denied for database "beta"     (expected (not run))
```

(`-h 127.0.0.1` forces a TCP login with a password; over the pod's local socket the image may trust
any user. The password does show up in the pod's process list for the second this runs: acceptable
in a lab, not in production.)

**b) PUBLIC has no CONNECT** (real):

```
 datname  | public_connect
----------+----------------
 alpha    | f
 beta     | f
 postgres | t
```

from `SELECT datname, has_database_privilege('public', datname, 'CONNECT') FROM pg_database WHERE NOT datistemplate;`,
and `datacl` = `{beta=CTc/beta}` (no `=Tc/` entry, which would be PUBLIC). `postgres` still being `t`
is the default; it holds nothing of the apps', but a strict platform would revoke that too.

**Why it matters:** without the `REVOKE`, every app role could connect to every other app's database
(it couldn't read tables owned by others, but it could create objects in their `public` schema on
older Postgres, list them, and use up their connections).

---

## Exercise 4: one page, shared vs dedicated vs managed Postgres for a compliance-heavy app

*Written as an ADR, ready for `docs\adr\0002-database-for-payments-ledger.md`.*

**Context.** A new app stores payment/ledger data. Requirements: audit trail of data access,
encryption at rest, point-in-time recovery, documented backups with tested restores, a separate
blast radius from other teams, evidence for auditors (who has access, when patched).

**Options.**

| | Shared platform Postgres | Dedicated in-cluster Postgres (CloudNativePG) | Managed (RDS / Cloud SQL / Azure DB) |
|---|---|---|---|
| Data isolation | roles + `REVOKE` (logical) | own instance | own instance |
| Resource isolation | none (noisy neighbour, Ex 5) | own pods/limits | own instance class |
| Superusers who can read it | every platform admin | platform admins | provider + our IAM-restricted admins |
| Encryption at rest, PITR, backups | not in the lab setup (one replica, no backups) | operator: WAL archiving to S3, PITR | built in, toggles |
| Audit (pgaudit, access logs) | would apply to all tenants | per instance | parameter group / built-in |
| Patching | ours, all at once | ours, per instance | provider (maintenance window) |
| Evidence for auditors | hard: shared with others | ours to produce | provider's compliance reports (SOC 2, ISO, PCI) |
| Cost | lowest | medium (+ our time) | highest money, lowest time |

**Decision.** **Managed Postgres**, in its own instance, private network only, IAM/least-privilege
roles, encryption at rest with a customer-managed key, PITR on, pgaudit (or equivalent) on, restore
tested quarterly. Fallback where no cloud is allowed: dedicated CloudNativePG cluster with WAL
archiving, pgaudit and its own namespace/node pool. **Not** the shared server: its isolation is
logical only, and an auditor asking "who can read card data?" would get "every platform admin and
anyone who compromises any tenant's superuser path".

**Consequences.** Higher cost; the app is off the paved road for its database, so the template
still provides everything else and `provision-db` is replaced by a Terraform module that outputs the
same Secret keys (`PGHOST`...`PGPASSWORD`), so the app code doesn't change. Shared Postgres stays
the default for everything without such requirements.

---

## Exercise 5: noisy neighbour

**Test (real, 2026-12-11, local container `postgres:17-alpine` with `--memory 256m --cpus 1`):**
databases `alpha` and `beta` from `provision-db.ps1`; `pgbench -i -s 2 beta`; then

1. **Quiet:** `pgbench -S -c 2 -T 10 beta` (read-only, 2 clients, 10 s).
2. **Noisy:** in `alpha`, two sessions run
   `SET statement_timeout='40s'; SELECT count(*) FROM generate_series(1,40000) a, generate_series(1,40000) b;`
   (a 1.6-billion-row cross join: pure CPU); during that, the same pgbench against `beta`.

| | tps | average latency |
|---|---|---|
| quiet | 1267.58 | 1.578 ms |
| alpha busy | 430.87 | 4.642 ms |

beta got **about one third** of its throughput, although alpha never touched beta's data. With one
CPU the effect is exaggerated; on a bigger server it's smaller but the same in kind.

**What helps (cheapest first):**

- `ALTER ROLE alpha SET statement_timeout = '5s'` (kills runaway queries; my test used 40 s on purpose);
- `CONNECTION LIMIT` (Ex 2) caps how many such queries run at once;
- `idle_in_transaction_session_timeout`, `work_mem` per role (memory hogs);
- monitoring: `pg_stat_statements` + per-role dashboards, so you know **who** is noisy;
- Postgres has no per-role CPU quota: real resource isolation means a separate instance (Ex 4).

**On the cluster** (expected (not run)): same commands through
`kubectl -n platform-data exec sts/postgres -- pgbench ...`; the pod's limits (512 Mi, CPU
unlimited in the manifest) decide how bad it gets.

---

## Exercise 6: five Appwrite settings to change for production

I did **not** fetch the chart's security/production guide in this session, so the list below is
from Appwrite's documented environment variables and general hardening; **check each against the
chart's README / `values.yaml` for version 2.1.0 and cite the page and date** in your answer.

| # | Setting | Lab value | Production | Why |
|---|---|---|---|---|
| 1 | `forceHttps` + real TLS on the ingress (cert-manager) | `false` | `true` | sessions and API keys travel over HTTP otherwise |
| 2 | `_APP_OPENSSL_KEY_V1` (encryption key) | chart-generated / default | long random value from a Secret, backed up | encrypts stored secrets; losing it = losing data, a default = no protection |
| 3 | `_APP_CONSOLE_WHITELIST_EMAILS` / `_APP_CONSOLE_WHITELIST_ROOT` | open sign-up | restricted | otherwise anyone reaching the URL can create a console account |
| 4 | `_APP_OPTIONS_ABUSE` (rate limits) and `_APP_OPTIONS_ROUTER_PROTECTION` | may be disabled for dev | enabled | brute-force and host-header protection |
| 5 | bundled database/Redis → external managed ones, with backups; plus resource requests/limits and `_APP_COMPUTE_*` per function | in-chart, no backups | managed + backups | the chart's single-pod DB is the same "no backups" problem as the lab Postgres |

Also worth naming: SMTP for real mail, `_APP_ENV=production`, pinned image versions.

---

## Exercise 7: review an AI-built dashboard (lesson step 15)

The lesson text for step 15 wasn't available to me, so I can't name the dashboard's specific bugs.
The method, as a checklist to run against it, and the two fixes I'd expect to make:

**Checklist**

1. **Does each number answer a question someone asks?** A panel without a decision behind it is noise.
2. **Units and time ranges:** bytes vs MiB, per-second vs total, `rate()` window ≥ 4× scrape interval.
3. **Correct queries:** `rate()` on counters (never on gauges), `sum by (...)` not averages of
   averages, percentiles from histograms (`histogram_quantile` over `sum by (le)`).
4. **Labels:** does it filter by the right namespace/app, or silently sum all tenants?
5. **Empty vs zero:** "No data" must not look like "all good".
6. **Thresholds and colours** match the SLO (Day 21), not arbitrary 80 %.
7. **Secrets/PII:** no connection strings, tokens or user e-mails in panel titles or tables.
8. **Load:** high-cardinality queries or 1 s refresh hammering Prometheus/Postgres.
9. **Provenance:** dashboard JSON in git, reviewed like code; datasource referenced by UID, not a
   hard-coded URL.

**Typical fixes** (apply the two that the dashboard actually has): replace `avg(rate(x[1m]))` with
`sum by (app) (rate(x[5m]))` / total; replace an average latency panel with
`histogram_quantile(0.95, sum by (le, app) (rate(..._bucket[5m])))`; set the unit; scope queries to
`namespace=~"$namespace"` with a dashboard variable. Record what you changed and why in the PR, since
"the AI wrote it" is not a review.
