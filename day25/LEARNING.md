# Day 25: what I learned (internal platform)

Notes for future me. Tutorial: [`TUTORIAL.md`](TUTORIAL.md). Homework: [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).

## The mental model

```
 developer ── platform.ps1 new APP ──► repo: app + tests + CI + Dockerfile + k8s/ + docs/ADRs
     │                                   (restricted ns, non-root, probes, NetworkPolicy, Gatus check)
     └────── platform.ps1 db APP ─────► shared Postgres (platform-data): DB + role + CONNECT only for it
                                         └─► Secret APP/APP-db (PGHOST..PGPASSWORD) → envFrom → app
 ns label platform/uses-data=true ──► NetworkPolicy in platform-data lets the app in (5432/8333/4222)
```

- A **paved road** is a default that's easier than doing it yourself, not a rule. If the template is
  worse than what a team would write, they go off-road and the platform loses.
- The template is where earlier days pay off: Day 24 (restricted PSA, non-root, read-only FS),
  Day 21 (probes, Gatus), Day 22 (canary), Day 23 (Renovate), docs + ADRs.
- **Shared infrastructure isolates data, not resources.** Roles and `REVOKE CONNECT` stop one
  tenant reading another's data; they don't stop one tenant eating the CPU (my pgbench test: ~3×
  slower) or all the connections (hence `CONNECTION LIMIT`).

## Tools and files

| Thing | What it is |
|---|---|
| `app-template/` (course) | golden path, placeholder `__APP__` |
| `platform` (course, Bash) → my `platform.ps1` | `new` / `db` / `inventory`; plus `-Lang go`, `-Canary` |
| `provision-db.sh` → my `provision-db.ps1` | idempotent DB + role + Secret, `-ConnectionLimit` (default 20), `-DryRun` |
| `template-extras\lang-go\` | Go variant: `main.go`, `main_test.go` (httptest), distroless `Dockerfile`, CI |
| `template-extras\canary\` | Flagger `Canary` + `TraefikService` IngressRoute (Service removed: Flagger owns it) |
| `shared-services/` | Postgres 17, SeaweedFS (S3), NATS (JetStream) in `platform-data` |
| `consolidation/` | three `team-*` Postgres servers with `password`: the "before" picture |
| Appwrite chart | self-hosted backend-as-a-service; heavy |

## Commands worth remembering

```powershell
& $P new orders-api -Dir $APPS -Database        # & = call the script in $P
& $P db orders-api -DryRun                       # show the SQL first
kubectl apply -k DIR                             # kustomize build + apply
$tpl.Replace('__TEAM__', $team) | kubectl apply -f -     # sed replacement in one line
kubectl -n platform-data exec -it sts/postgres -- psql -U postgres -c '\l'
```

SQL I'll reuse:

```sql
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'role', :'pw')
 WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role') \gexec   -- idempotent, injection-safe
REVOKE ALL ON DATABASE x FROM PUBLIC;           -- by default EVERY role can connect to EVERY database
ALTER ROLE x CONNECTION LIMIT 20;
SELECT datname, datacl FROM pg_database;        -- {x=CTc/x}: no "=Tc/" entry means PUBLIC is gone
SELECT has_database_privilege('public', 'x', 'CONNECT');
```

## Gotchas (all hit or checked on 2026-12-11)

- **`-Db` is not a usable parameter name** in a PowerShell script: *conflicts with the parameter
  alias of the same name for parameter 'Debug'*. Same for `-ea`, `-ev`, `-ov`, `-vb`, `-wa`... (the
  common parameters' aliases). Renamed to `-Database`.
- `-match` ignores case; for "lowercase only" names use `-cmatch`.
- `Copy-Item dir\*` skips dot-files (`.gitignore`, `.forgejo`): copy `.*` too.
- `.Replace()` on a string is literal; `-replace` is regex. For placeholders, `.Replace()`.
- Write files with `[IO.File]::WriteAllText` (no BOM) when tools other than PowerShell read them.
- Passwords to `psql` through **stdin**, not arguments.
- Don't pipe `pg_dump` output through PowerShell 5.1 from one `kubectl exec` to another: it re-encodes
  text and breaks non-ASCII characters. Run dump | restore inside one pod's `sh -c`.
- Never recreate `postgres-admin`: the password stored in the data directory won't change.
- The template's Deployment doesn't load the DB Secret: add `envFrom`.
- `pytest` from a parent folder with several `tests/test_main.py` → *errors during collection*; run per folder.
- `consolidation` template contains the Namespace: deleting with it deletes the namespace.

## Results (fill in mine)

| Check | Value |
|---|---|
| `platform.ps1 new`, leftover `__APP__` | 0 (tested) |
| `provision-db.ps1` against local Postgres: `datacl` | `{alpha=CTc/alpha}` (tested) |
| alpha → beta | `FATAL: permission denied for database "beta"` (tested) |
| 3rd session with limit 2 | `FATAL: too many connections for role "beta"` (tested) |
| pgbench read-only, quiet / noisy | 1267.58 tps, 1.578 ms / 430.87 tps, 4.642 ms (tested, local container) |
| same on the cluster | ... |
| inventory memory before / after consolidation (MiB) | ... / ... |
| Appwrite installed? memory used | ... |
