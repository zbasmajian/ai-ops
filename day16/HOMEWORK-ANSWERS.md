# Day 16 homework: answers, in detail

Assignments: `day-16-secrets-management-openbao/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md) (Steps 1–8 must be done first). All files mentioned are in
`heyjobs-labs/day16/`.

**Status, 2026-12-11: nothing here was run.** Every exercise changes the shared kind cluster, and
other work was using it that day. The files are written and syntax-checked (`.ps1` parsed by
PowerShell, YAML follows the course's own manifests), and the commands are converted to PowerShell.
All outputs below are ***expected (not run)***: what these tools normally print, so you know what
to look for. Record your real results in your own files.

Commands use the `bao` helper from tutorial Part A:

```powershell
function bao { kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao @args }
```

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Least privilege | policy + role + proof | ✅ [`policy-other-team.hcl`](policy-other-team.hcl), [`other-team.yaml`](other-team.yaml); proof is yours |
| 2 | Rotation timeline | timestamps | ✅ [`watch-apps.ps1`](watch-apps.ps1), [`rotate-db-password.ps1`](rotate-db-password.ps1); timeline is yours |
| 3 | Shorten the window | comparison + why not 1 s | ✅ [`refresh-10s.yaml`](refresh-10s.yaml); model answer below |
| 4 | Make the env app recover | YAML + justification | ✅ [`hello-py-env-file.yaml`](hello-py-env-file.yaml) (my pick), [`hello-py-env-reloader.yaml`](hello-py-env-reloader.yaml) |
| 5 | Dynamic credentials (optional) | `\du` output | ✅ [`creation.sql`](creation.sql); commands below |

---

## Exercise 1: Least privilege

> Write a second policy that can read `secret/data/other-team/*` only, and a role that binds it to
> a ServiceAccount `other` in a namespace `other`. Prove with a SecretStore in `other` that it
> **cannot** read `hello-app/db`.

### Solution

The policy, [`policy-other-team.hcl`](policy-other-team.hcl):

```hcl
path "secret/data/other-team/*" {
  capabilities = ["read"]
}

path "secret/metadata/other-team/*" {
  capabilities = ["read", "list"]
}
```

Upload it, bind it, and give the other team one secret of its own (so you can also prove what it
*can* read):

```powershell
cd C:\Workspace\aiops-training
Get-Content -Raw heyjobs-labs\day16\policy-other-team.hcl | bao policy write other-team -
bao write auth/kubernetes/role/other bound_service_account_names=other bound_service_account_namespaces=other policies=other-team ttl=1h
$b = New-Object byte[] 16; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
bao kv put secret/other-team/api "token=$([Convert]::ToBase64String($b))" | Out-Null
kubectl apply -f heyjobs-labs\day16\other-team.yaml
```

[`other-team.yaml`](other-team.yaml) creates the namespace `other`, the ServiceAccount `other`, a
SecretStore that logs in with role `other`, and two ExternalSecrets: **`steal-hello-db`** (tries
`hello-app/db`) and **`own-secret`** (reads `other-team/api`).

### Proof: what to run and expect (not run)

```powershell
kubectl -n other get secretstore,externalsecret
#  secretstore.external-secrets.io/openbao   Valid   ReadWrite   True       ← the LOGIN works
#  externalsecret.../own-secret       30s   SecretSynced        True       ← its own path: allowed
#  externalsecret.../steal-hello-db   30s   SecretSyncedError   False      ← hello-app/db: denied
kubectl -n other describe externalsecret steal-hello-db | Select-String -Pattern 'permission denied|403'
#  ... Code: 403. Errors: * 1 error occurred: * permission denied
kubectl -n other get secret stolen-db-credentials
#  Error from server (NotFound): secrets "stolen-db-credentials" not found
```

A second, independent proof straight in OpenBao: make a token with only that policy and try both
paths:

```powershell
$t = bao token create -policy=other-team -ttl=5m -field=token
kubectl -n openbao exec openbao-0 -- env "BAO_TOKEN=$t" BAO_ADDR=http://127.0.0.1:8200 bao kv get secret/hello-app/db
#  Error reading secret/data/hello-app/db: Error making API request. ... Code: 403. Errors: * permission denied
kubectl -n openbao exec openbao-0 -- env "BAO_TOKEN=$t" BAO_ADDR=http://127.0.0.1:8200 bao kv get -field=token secret/other-team/api
#  (the value: allowed)
Remove-Variable t
```

### Things to notice

- **Login and authorization are separate.** The SecretStore is `Valid` (the role exists and the
  ServiceAccount matches), and *still* the read is refused: the role only grants `other-team`.
- The role binds **name + namespace**. A ServiceAccount called `other` in another namespace, or
  `hello-app` in `other`, gets nothing.
- Deny is the default: the policy doesn't need a "deny hello-app" line.
- Also check the reverse: `hello-app`'s policy can't read `other-team/*` either.

---

## Exercise 2: Rotation timeline

> Run the rotation script while `curl` runs every 2 seconds against both apps. Record when each
> app's first `200` returns.

### Solution

Window 2 (the watcher prints one line every 2 s and marks every change):

```powershell
cd C:\Workspace\aiops-training
.\heyjobs-labs\day16\watch-apps.ps1 | Tee-Object -FilePath $HOME\day16-ex2.txt
```

Window 1:

```powershell
.\heyjobs-labs\day16\rotate-db-password.ps1
# wait ~3 minutes, then fix the env app by hand and note the time:
Get-Date -Format HH:mm:ss; kubectl -n apps rollout restart deploy/hello-py-env
```

Stop the watcher with Ctrl+C, then pull out the changes:

```powershell
Select-String -Path $HOME\day16-ex2.txt -Pattern 'changed'
```

What `watch-apps.ps1` does: `curl.exe -s -o NUL -m 5 -w '%{http_code}' URL` per app (status code
only, 5 s timeout), prints `HH:mm:ss  secrets(file)=200   env=200`, adds `<- changed` when a code
differs from the previous line. `Tee-Object` shows the lines *and* writes them to the file.

### What to record (expected shape, not run)

| Event | Time | Seconds after rotation |
|---|---|---|
| rotation printed `rotated at ...Z` | ... | 0 |
| both apps → 500 | ... | ~0–2 |
| file app → first 200 again | ... | expect **~30–90 s** (ESO refresh ≤ 30 s + kubelet file sync) |
| env app → first 200 again | ... | **never** until the restart; then ~10–20 s after `rollout restart` |

### Things to notice

- Convert the rotation time: the script prints **UTC** (`Z`), the watcher prints **local** time
  (`Get-Date`). Germany in December is UTC+1.
- To see which part of the wait is ESO and which is the kubelet:
  `kubectl -n apps get externalsecret db-credentials -o jsonpath='{.status.refreshTime}'` shows
  when ESO last synced; the rest is the kubelet updating the mounted file.
- The window between "Postgres changed" and "the app has the new value" is a **real outage**. The
  course mentions the fixes: two alternating users (rotate the idle one, then switch), or dynamic
  credentials (Exercise 5).

---

## Exercise 3: Shorten the window

> Change `refreshInterval` to `10s`, repeat, and compare. Then write down why you would not set it
> to `1s` against a real secret store.

### Solution

```powershell
kubectl -n apps patch externalsecret db-credentials --type merge --patch-file heyjobs-labs\day16\refresh-10s.yaml
kubectl -n apps get externalsecret db-credentials          # REFRESH INTERVAL 10s
```

A file, not `-p '{"spec":{"refreshInterval":"10s"}}'`: Windows PowerShell 5.1 strips the inner
double quotes and kubectl gets invalid JSON. (`kubectl edit` works too, but isn't repeatable.)
Then repeat Exercise 2.

Expected (not run): the file app's outage shrinks by up to ~20 s (ESO's share goes from ≤ 30 s to
≤ 10 s), but **not** to 10 s: the kubelet's update of the mounted file (often up to a minute)
doesn't change. Measure both and write the two numbers side by side.

### Why not `1s` (model answer)

- **Load:** every ExternalSecret polls on its own. 1,000 services × 3 secrets × 1 request/s =
  3,000 reads/s, around the clock, for values that change maybe once a month. The secret store
  becomes your busiest service, and every read also writes an **audit log** entry.
- **Rate limits and cost:** cloud secret managers bill per API call and throttle (AWS Secrets
  Manager and GCP Secret Manager both have per-second quotas, and charge per 10,000 calls). At 1 s
  you hit the limit, ESO starts failing, and you pay for the privilege.
- **Little gain:** the kubelet still updates the file on its own schedule, so the end-to-end window
  barely shrinks below a minute.
- **Better tools:** keep a calm interval (minutes to an hour), and make rotation *not need* a fast
  sync: overlap old and new credentials (two users, or a grace period), or trigger a refresh on
  rotation (ESO can be forced with the annotation `force-sync=<timestamp>`), or use dynamic
  credentials with leases.

---

## Exercise 4: Make the env-var app recover

> Make `hello-py-env` pick up the new password without manual commands. Options: the Reloader
> annotation, or switch it to a file. Pick one and justify it.

### My pick: switch to a file

[`hello-py-env-file.yaml`](hello-py-env-file.yaml): same Deployment name, `PGPASSWORD` from
`secretKeyRef` replaced by `PGPASSWORD_FILE=/etc/db/password` plus the `db-credentials` volume.

```powershell
kubectl apply -f heyjobs-labs\day16\hello-py-env-file.yaml
kubectl -n apps rollout status deploy/hello-py-env
# then Exercise 2 again: both apps should now recover by themselves, at about the same time
```

**Justification:**

- The app **already supports it** (`api.py` re-reads `PGPASSWORD_FILE` on every new connection),
  so it's a manifest change only.
- **No restart:** no new pods, no dropped in-flight requests, no cold start, no rollout to
  watch. The password just changes under the running process.
- **No extra component:** Reloader is one more controller to install, upgrade and secure (it needs
  cluster-wide permissions to patch Deployments).
- **Less exposure:** env vars show up in `kubectl describe pod` (for literal values), in
  `/proc/<pid>/environ`, in crash dumps and child processes; a read-only file mount is narrower.

### The other option, and when I'd use it

[`hello-py-env-reloader.yaml`](hello-py-env-reloader.yaml): keep the env var, add
`secret.reloader.stakater.com/reload: "db-credentials"` and install Reloader. When ESO updates the
Secret, Reloader triggers a **rolling restart**, and new pods read the new value at start. Use it for
apps you **can't change** (third-party images that only read env vars), or when you *want* a fresh
start on a new secret. Cost: a restart per rotation, and the app is broken from "Postgres changed"
until the new pods are ready (still ESO's refresh + the rollout).

### Things to notice

- **Never mount a Secret with `subPath`**: such files are *not* updated by the kubelet. My YAML
  mounts the whole Secret as a directory.
- Either option still has the ESO-refresh outage. Only overlapping credentials remove it.

---

## Exercise 5: Dynamic credentials (optional)

> Follow the OpenBao database secrets engine docs: create a role for Postgres with a 5-minute
> lease, request credentials twice, and list the users in Postgres (`\du`).

### Solution (not run)

OpenBao itself creates a **new, short-lived database user per request** and drops it when the lease
ends. Nothing long-lived to rotate.

1. A database login for OpenBao to manage users with (learning only: a superuser; in production a
   role with `CREATEROLE` and just enough grants):

   ```powershell
   $a='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'; $b=New-Object byte[] 24
   [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b); $mgr = -join ($b | ForEach-Object { $a[$_ % 62] })
   kubectl -n data exec postgres-0 -- psql -U app -d app -v ON_ERROR_STOP=1 -c "CREATE ROLE bao_admin WITH LOGIN SUPERUSER PASSWORD '$mgr';"
   ```

   A separate user, not `app`, so the Step 8 rotation script doesn't break OpenBao's connection.

2. Enable the engine and tell it how to reach Postgres:

   ```powershell
   bao secrets enable database
   bao write database/config/hello-postgres plugin_name=postgresql-database-plugin allowed_roles=readonly `
     'connection_url=postgresql://{{username}}:{{password}}@postgres.data:5432/app?sslmode=disable' `
     username=bao_admin "password=$mgr"
   Remove-Variable mgr
   bao write -force database/rotate-root/hello-postgres      # optional: now only OpenBao knows bao_admin's password
   ```

   `{{username}}`/`{{password}}` are **OpenBao's** placeholders, filled from `username=`/`password=`.
   The single quotes keep PowerShell from touching them (no `"` inside, so nothing to strip).

3. The role: what SQL creates a user, and the 5-minute lease. The SQL needs `"` around the
   generated name (it contains `-`), so it goes in a **file**, [`creation.sql`](creation.sql), piped
   into the pod:

   ```sql
   CREATE ROLE "{{name}}" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}';
   GRANT SELECT ON ALL TABLES IN SCHEMA public TO "{{name}}";
   ```

   ```powershell
   Get-Content -Raw heyjobs-labs\day16\creation.sql | kubectl -n openbao exec -i openbao-0 -- sh -c 'cat > /tmp/creation.sql'
   bao write database/roles/readonly db_name=hello-postgres creation_statements=@/tmp/creation.sql default_ttl=5m max_ttl=5m
   ```

   `creation_statements=@/tmp/creation.sql`: the `@` means "read the value from this file" (inside
   the pod, where `bao` runs).

4. Request credentials twice, then look in Postgres:

   ```powershell
   bao read database/creds/readonly
   bao read database/creds/readonly
   kubectl -n data exec postgres-0 -- psql -U app -d app -c '\du'
   ```

### Expected (not run)

```
Key                Value
---                -----
lease_id           database/creds/readonly/AbC123...
lease_duration     5m
lease_renewable    true
password           (random)
username           v-root-readonly-x7Kq2...-1765...

                                   List of roles
 Role name                          |                         Attributes
------------------------------------+------------------------------------------------------------
 app                                | Superuser, Create role, Create DB, Replication, Bypass RLS
 bao_admin                          | Superuser
 v-root-readonly-x7Kq2...-1765...   | Password valid until 2026-12-12 10:05:00+00
 v-root-readonly-P9mZt...-1765...   | Password valid until 2026-12-12 10:05:03+00
```

Two requests → **two different users**, each valid for 5 minutes. Run `\du` again after 5 minutes:
both are gone (OpenBao revokes the lease and runs its default revocation, dropping the role).
`bao lease revoke -prefix database/creds/readonly` ends them early.

### Things to notice

- `v-root-...`: the name includes the *display name of the token* that asked (here the root
  token). With ESO or an app logging in via Kubernetes auth, you'd see the role/SA instead: the audit
  trail is in the username.
- To use this from an app, ESO has a generator for it (`VaultDynamicSecret`), or the app reads
  `database/creds/readonly` itself and renews the lease.
- No more "rotation window": every app instance has its own credentials, and a leaked one expires
  in minutes.
