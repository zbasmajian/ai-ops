# LEARNING — A local platform: Forgejo, a CI runner, Nexus (Day 10)

A reference for Day 10: **Git server → CI runner → artifact registry**, all on the kind cluster in
namespace `platform`. Companion to `TUTORIAL.md` (the walkthrough) and `HOMEWORK-ANSWERS.md`.
Written for future me, in PowerShell.

---

## 0. What I actually have running after Day 10

| Thing | Outside (my laptop) | Inside (pods) |
|---|---|---|
| Forgejo (Git, issues, PRs, Actions) | http://forgejo.localhost:8080 | `http://forgejo.platform.svc.cluster.local:3000` |
| Forgejo Runner (+ DinD sidecar) | — | polls Forgejo; labels `docker`, `ubuntu-latest` |
| Nexus UI / API | http://localhost:30081 | `nexus.platform.svc.cluster.local:8081` |
| Nexus Docker registry | `localhost:30500` | `nexus.platform.svc.cluster.local:5000` |
| My practice repo | `heyjobs-labs\hello-labs` → remote `forgejo` = `labadmin/hello-apps` | cloned by jobs from the inside name |

Later days need: Forgejo + runner (Days 11–13, 22, 27…) and Nexus (from Day 11).

---

## 1. How `forgejo.localhost:8080` reaches Forgejo's port 3000

```
browser → forgejo.localhost:8080
  → 127.0.0.1:8080 on my PC
  → Docker: host 8080 → kind node port 80          (kind config: extraPortMappings)
  → Traefik holds node port 80                     (Traefik values: ports.web.hostPort: 80)
  → Traefik reads the Host header "forgejo.localhost" and finds the Ingress rule
  → Service forgejo:3000 → pod containerPort 3000  (forgejo.yaml)
```

- One port (8080) serves many apps; Traefik tells them apart by **hostname** (the `Host` header).
- Traefik also has an internal port called 8080 (its API/dashboard): unrelated coincidence.
- `curl.exe -H "Host: nothing.localhost" http://127.0.0.1:8080/` → 404: no Ingress claims that name.

## 2. `*.localhost` names: who resolves them

| Who | `forgejo.localhost` works? |
|---|---|
| browsers, `curl.exe`, git (uses curl) | ✅ they map `*.localhost` to 127.0.0.1 themselves |
| Windows' own resolver → PowerShell `Invoke-RestMethod`, Git Credential Manager | ❌ "The remote name could not be resolved" |

Fix for PowerShell: call the IP and send the hostname myself, exactly like a browser does:

```powershell
$FJ   = 'http://127.0.0.1:8080/api/v1'
$FJ_H = @{ Host = 'forgejo.localhost'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("labadmin:$FJ_PW")) }
Invoke-RestMethod "$FJ/repos/labadmin/hello-apps/actions/tasks" -Headers $FJ_H
```

Git Credential Manager's `failed to probe 'http://forgejo.localhost:8080/'` warnings are the same
cause (harmless). Silenced with:

```powershell
git config --global credential.http://forgejo.localhost:8080.provider generic
```

## 3. Things that broke for me, and why

| What I saw | Why | Fix |
|---|---|---|
| `RUNNER_TOKEN=$(...)` "is not recognized" | Bash syntax in PowerShell | `$RUNNER_TOKEN = kubectl ...` |
| `remote: Push to create is not enabled for users` + 403 | the repo didn't exist yet; Forgejo doesn't create repos on push (off by default, like most company Git servers) | create it in the UI or with the API, then push |
| `git push forgejo main` → "Everything up-to-date", and the workflow never ran | `hello-labs` wasn't its own repo: git walked up to `heyjobs-labs`, so my remote, commit and push all happened in the wrong repo (and the workflow was in a subfolder, where Forgejo doesn't look) | `git init -b main` inside `hello-labs`; workflows must be at `<repo root>\.forgejo\workflows\` |
| Empty table from `Invoke-RestMethod ... \| Where-Object` | Windows PowerShell 5.1 sends a JSON array down the pipe as ONE object | wrap it: `(Invoke-RestMethod ...) \| Where-Object ...` |
| jq `hosted/0 is not defined` | PowerShell 5.1 strips `"` inside arguments to native programs | filter with `Where-Object`; send JSON with `Invoke-RestMethod -Body` |

**Check which repo I'm in before any git command:** `git rev-parse --show-toplevel`.

## 4. The runner: how CI work is found

- The runner **pulls** work: it polls Forgejo for jobs whose `runs-on` matches its labels.
- No matching runner online → the run sits in **Waiting** forever (no failure, no timeout).
- Registration needs a one-time token, kept in a Secret:

  ```powershell
  $RUNNER_TOKEN = kubectl -n platform exec deploy/forgejo -- forgejo forgejo-cli actions generate-runner-token
  kubectl -n platform create secret generic runner-token --from-literal=token="$RUNNER_TOKEN"
  ```
- Jobs run in a `node:20-bookworm` container inside the DinD sidecar; the first run pulls that
  image (~5 min), later runs reuse it until the runner pod restarts (`emptyDir`).
- Jobs clone from the **inside** name, which is why Forgejo's `ROOT_URL` is the in-cluster URL.
- First run of my workflow: `run 1 success main 6429db6`.

## 5. Nexus

- Big Java app: 2–5 min to become ready, 1.5–3 GB of memory. Scale to 0 when not needed:
  `kubectl -n platform scale deploy/nexus --replicas=0` (data stays on the PVC).
- First start writes a one-time admin password: `kubectl -n platform exec deploy/nexus -- cat /nexus-data/admin.password`.
- Repos: `docker-hosted` (port 5000 → NodePort 30500), `maven-releases` (exists by default → HTTP 400 is fine), `pypi-hosted`.
  Created with `heyjobs-labs\day10\nexus-repos.ps1` (PowerShell version of the course's Bash script:
  in PowerShell `bash` starts WSL, not Git Bash).
- Docker login needs the **DockerToken realm** and the **EULA accepted** (Nexus CE refuses all
  uploads until then, with a 403).
- My state: repos + realm done; new admin password + EULA: ... (I do this in the onboarding wizard).

## 6. What has to be backed up (Step 9)

PVCs use reclaim policy **Delete**: deleting the namespace or the cluster deletes the data.

| Forgejo `/var/lib/gitea` | Nexus `/nexus-data` |
|---|---|
| `data/gitea.db` (users, issues, PRs, CI history) | `db/` (config, users, metadata) |
| `git/repositories/` (bare repos) | `blobs/` (the artifacts) |
| `actions_log/`, `actions_artifacts/` | `etc/`, `keystores/` |

## 7. My notes

- What surprised me: ...
- What I'd do differently in a real company: ...
