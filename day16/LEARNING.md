# LEARNING: Secrets management with OpenBao and ESO (Day 16)

A reference for Day 16: where secrets live (**OpenBao**), how a workload proves who it is
(**Kubernetes auth**), how the value reaches a pod (**External Secrets Operator** → Kubernetes
Secret → **file** or **env var**), and what happens when the password is **rotated**. Follows
`day14/LEARNING.md` (keep secrets out of code). Written for future me. Walkthrough:
[`TUTORIAL.md`](TUTORIAL.md).

---

## 0. The pieces

| Piece | Version (pinned by the course) | Job |
|---|---|---|
| **OpenBao** | chart `openbao/openbao` 0.30.6 → `quay.io/openbao/openbao:2.7.2` | the secret store: KV secrets, policies, auth methods, audit, dynamic DB credentials |
| **External Secrets Operator** | chart `external-secrets/external-secrets` 2.14.0 (app v2.14.0) | copies store → Kubernetes Secret every `refreshInterval` |
| Postgres | Day 4 `postgres.yaml` (`postgres:16`) | the thing the password protects |
| `hello-py-app:1.2` | built from Day 2 `Dockerfile.app` | reads `PGPASSWORD_FILE` on every connection |

(Chart versions checked with `helm show chart` on 2026-12-11.)

```powershell
function bao { kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 bao @args }
```

---

## 1. Mental model

```
 OpenBao  ──(policy hello-app: read secret/data/hello-app/*)──▶  role hello-app ◀── SA apps/hello-app token
    │                                                                (Kubernetes auth: OpenBao asks the API server)
    │ ESO reads hello-app/db every 30 s
    ▼
 Secret apps/db-credentials ──▶ file /etc/db/password  (kubelet updates in place, ~1 min)  → survives rotation
                            └─▶ env PGPASSWORD          (copied at container start)       → needs a restart
```

- **Identity → role → policy → path.** Login proves *who*; the policy decides *what*. A valid login
  can still get `403 permission denied`.
- **Default deny**: anything not in a policy is forbidden.
- **KV v2**: CLI `secret/hello-app/db` = policy path `secret/data/hello-app/db` (+ `secret/metadata/...`).
- **Dev mode** = in memory, unsealed, root token `root`, no TLS. A pod restart wipes everything.
- **A Kubernetes Secret is base64, not encrypted.** RBAC + etcd encryption protect it; OpenBao adds
  per-secret policy, audit, versions.

---

## 2. Commands

```powershell
# install
helm upgrade --install openbao openbao/openbao --version 0.30.6 -n openbao --create-namespace -f day-16-secrets-management-openbao\openbao\values-openbao.yaml
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.14.0 -n external-secrets --create-namespace --wait

# OpenBao
Get-Content -Raw policy.hcl | bao policy write NAME -          # pipe instead of kubectl cp
bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443
bao write auth/kubernetes/role/ROLE bound_service_account_names=SA bound_service_account_namespaces=NS policies=NAME ttl=1h
bao kv put secret/hello-app/db username=app "password=$pw"
bao kv get -field=username secret/hello-app/db
bao token create -policy=NAME -ttl=5m -field=token             # test a policy in isolation

# ESO
kubectl -n apps get secretstore,externalsecret                  # Valid / SecretSynced
kubectl -n apps describe externalsecret db-credentials          # Events = the reason
kubectl -n apps patch externalsecret db-credentials --type merge --patch-file heyjobs-labs\day16\refresh-10s.yaml

# rotation
.\heyjobs-labs\day16\watch-apps.ps1 | Tee-Object -FilePath $HOME\timeline.txt
.\heyjobs-labs\day16\rotate-db-password.ps1
kubectl -n apps rollout restart deploy/hello-py-env
```

A secret I never see:

```powershell
$a='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'; $b=New-Object byte[] 24
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b); $pw = -join ($b | ForEach-Object { $a[$_ % 62] })
```

---

## 3. Gotchas (from preparing Day 16)

1. **The file guide skips steps**: install ESO; create namespace `data` (only `apps` is created, but
   `eso-stores.yaml` has objects in `data`); `bao kv put secret/hello-app/db ...` before ESO can sync;
   deploy Postgres *after* `postgres-credentials` exists.
2. **Postgres reads `POSTGRES_PASSWORD` only on an empty data dir.** An old PVC = old password =
   `password authentication failed`. Run the rotation script once to align both sides.
3. **Env vars are fixed at start**; files update (only if the app re-reads them, and never with
   `subPath`).
4. **PowerShell 5.1 strips `"` from arguments**: `kubectl patch -p '{...}'` breaks → `--patch-file`;
   SQL with quoted identifiers → a file piped into the pod (`creation.sql`).
5. `kubectl cp C:\...` → the `C:` looks like a pod; pipe the file into `kubectl exec -i` instead.
6. `bash rotate-db-password.sh` in PowerShell = WSL bash. Use the `.ps1`.
7. Two clocks: the rotation script prints UTC, my watcher prints local time.
8. ESO's `refreshInterval` is only part of the delay; the kubelet's file sync adds up to ~1 min.

---

## 4. Rotation, compared

| Approach | Outage on rotation | Moving parts |
|---|---|---|
| env var + manual restart | until someone notices | none (that's the problem) |
| env var + Reloader | ESO refresh + rolling restart | Reloader controller |
| **file, re-read per connection** | ESO refresh + kubelet sync (~30–90 s) | none extra |
| two alternating users | ~0 (switch after both sides have the new one) | rotation logic |
| **dynamic credentials** (DB engine, leases) | none: each instance has its own short-lived user | app/ESO must renew leases |

Why not `refreshInterval: 1s`: load and audit volume on the store, API rate limits and per-call cost
on cloud secret managers, and almost no gain because the kubelet sync dominates.

---

## 5. Day 16 results (fill in)

| Item | Result |
|---|---|
| OpenBao + ESO installed | ... (chart versions from `helm list -A`: ...) |
| Ex1 least privilege | `steal-hello-db` → ... ; `own-secret` → ... |
| Ex2 timeline (30 s) | rotated at ...Z; file app first 200 at ... (+... s); env app: ... |
| Ex3 timeline (10 s) | file app first 200 at ... (+... s) |
| Ex4 | switched hello-py-env to a file: recovered at ... without a restart |
| Ex5 dynamic creds | `\du` showed: ... |
| What broke for me | ... |
