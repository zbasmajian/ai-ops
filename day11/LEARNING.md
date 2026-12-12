# LEARNING — First CI pipeline, and how kubectl really works (Day 11)

A reference for Day 11: a **CI workflow** (test → coverage → scan → build → scan → push → reports)
running on the Day 10 Forgejo runner, deploying the CI-built image **by commit SHA** with kubectl,
**imperative vs declarative** kubectl (and the drift between them), and reading the **HTTP requests**
behind kubectl with `-v`. Companion to `day09/LEARNING.md` (the reports) and `day10` (the platform).
Written for future me. All commands are Windows PowerShell 5.1.

---

## 0. The moving parts

| Thing | Where | Job |
|---|---|---|
| Workflow file | `hello-apps/.forgejo/workflows/python-ci.yaml` | the pipeline, as code in the repo |
| Forgejo | `forgejo.localhost:8080` | sees the push, matches `on:`/`paths:`, queues a job |
| Runner pod | `platform/forgejo-runner` (runner + dind) | polls for jobs, starts a `node:20-bookworm` job container |
| dind sidecar | `tcp://127.0.0.1:2375` in the runner pod | the Docker daemon the job's `docker build/push` use |
| Nexus | inside `nexus.platform.svc.cluster.local:5000`, outside `localhost:30500` | stores the image tagged with the SHA |
| Repo secrets | Forgejo → repo Settings → Actions → Secrets | `NEXUS_USER`, `NEXUS_PASSWORD`; masked as `***` in logs |
| kind node's containerd | pulls `localhost:30500/...` for pods | needs a pull secret: Nexus has `forceBasicAuth` on |

---

## 1. Reading a workflow

```yaml
on: {push: {paths: ["python-hello/**", ".forgejo/workflows/python-ci.yaml"]}}   # when
env: {REGISTRY: ..., DOCKER_HOST: tcp://127.0.0.1:2375}                          # for every step
jobs:
  build:
    runs-on: docker                  # runner LABEL, not an OS
    steps:
      - uses: actions/checkout@v4    # an action (code fetched from data.forgejo.org)
      - name: ...
        working-directory: python-hello
        run: |                       # bash -e: first failing command fails the step, later steps skip
          ...
      - uses: actions/upload-artifact@v3     # v3 on Forgejo
        if: always()                 # run even when an earlier step failed
```

- `${{ github.sha }}`, `${{ secrets.X }}` = **expressions**, filled in by Forgejo *before* bash
  runs. `$REGISTRY` = a normal env var, expanded by bash.
- Pass secrets through `env:` and `printf '%s' "$PW" | docker login ... --password-stdin`. Pasting
  `${{ secrets.X }}` into the script text breaks on `"` or `$` in the password.
- A `paths:` filter means **an empty commit doesn't trigger the workflow** (no changed files match).
  To re-run: touch a file in the folder, add `workflow_dispatch:`, or re-run from the UI.
- Order = policy: cheap checks first, **push last**, so a failing test/scan means nothing is
  published.

## 2. Where the time goes

The lesson's run: install tools 58 s, tests 31 s, source scan 19 s, build 44 s, image scan 27 s,
push 6 s. Most of it is **downloading the same things every run** (apt packages, Trivy + its DB,
pip packages, base image) into a container that's thrown away. Fixes: caches (Day 12), a baked
builder image (Day 13).

My own timing table (Homework 2):

| Step | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| Set up job | ... | ... | ... |
| Install tools | ... | ... | ... |
| Unit tests and coverage | ... | ... | ... |
| Scan the source tree | ... | ... | ... |
| Build image | ... | ... | ... |
| Scan the image | ... | ... | ... |
| Push image to Nexus | ... | ... | ... |
| Total | ... | ... | ... |

---

## 3. Deploy by SHA

```powershell
$SHA = git -C heyjobs-labs\hello-labs rev-parse HEAD
kubectl apply -f day-11-first-ci-and-kubectl\ci\hello-py-ci.yaml
kubectl -n apps set image deploy/hello-py-ci "hello-py=localhost:30500/hello-py-app:$SHA"
kubectl -n apps rollout status deploy/hello-py-ci
kubectl -n apps get deploy hello-py-ci -o jsonpath='{.spec.template.spec.containers[0].image}'
```

- `set image deploy/D CONTAINER=IMAGE`: the left side is the **container name** (`hello-py`), not
  the Deployment name.
- The node pulls via `localhost:30500` (NodePort on the node; containerd allows plain HTTP for
  localhost). Pods can't use that; the node can't use `*.svc.cluster.local`.
- Nexus `docker-hosted` has `forceBasicAuth: true` → `ErrImagePull 401` without a pull secret:
  `kubectl -n apps create secret docker-registry nexus-pull --docker-server=localhost:30500 ...`
  + `imagePullSecrets` in the pod template (patch with `--patch-file`, see §6).

---

## 4. Imperative vs declarative

| | Imperative | Declarative |
|---|---|---|
| Commands | `create`, `set image`, `scale`, `delete`, `patch` | `apply`, `diff` |
| Says | "do this now" | "make it look like this file" |
| Repeatable | `create` fails the 2nd time (`AlreadyExists`) | `apply` is idempotent |
| Source of truth | the cluster | the file (in git) |

- `apply` saves the file in the annotation `kubectl.kubernetes.io/last-applied-configuration` and
  next time patches **live → new file** for every field the file sets; it deletes only fields that
  were in the last-applied file and are gone now.
- **Drift trap:** `set image` changed the image, the file still says `REPLACE_ME` → the next
  `apply` puts `REPLACE_ME` back. `kubectl diff` shows it before it happens. In CI/GitOps the fix is
  to change the tag **in the file** (Day 22: Flux), not with `set image`.
- `kubectl diff`: server-side dry run + an external `diff.exe`. **Exit 1 = differences** (not an
  error). Windows needs a `diff.exe` on PATH (mine: RubyDevKit; Git has one in
  `C:\Program Files\Git\usr\bin`). PowerShell's `diff` alias (= `Compare-Object`) doesn't count.
- `--dry-run=server` = everything but saving (auth, schema, admission). `--dry-run=client` = only a
  local check. Server dry-run is also how I **safely** watched delete/scale requests.

---

## 5. kubectl is a REST client

```
kubectl ──HTTPS (cert from ~/.kube/config)──▶ API server ──▶ etcd
controllers / scheduler / kubelets WATCH the API server and reconcile
```

| Command | Request(s) I saw with `-v=8` |
|---|---|
| `delete pod NAME` | `DELETE /api/v1/namespaces/apps/pods/NAME`, body `{"propagationPolicy":"Background"}` (+ a watch GET to wait, without dry-run) |
| `scale deploy NAME --replicas=1` | `GET /apis/apps/v1/namespaces/apps/deployments/NAME`, then `PATCH .../deployments/NAME/scale`, `Content-Type: application/merge-patch+json`, body `{"spec":{"replicas":1}}` |
| `create -f` | `POST /apis/apps/v1/namespaces/apps/deployments` |
| `apply -f` (exists) | `GET` then `PATCH .../deployments/NAME` |

- Core group (pods, services, secrets) = `/api/v1/...`; everything else = `/apis/GROUP/VERSION/...`.
- `/scale` is a **subresource**: own RBAC permission, used by the HPA too.
- `-v=6` one line per request; `-v=8` + headers and bodies; `-v=9` curl commands.
- In PowerShell 5.1 the log is on stderr: `2>&1 | ForEach-Object { "$_" } | Select-String '"Request"'`.

---

## 6. PowerShell gotchas of the day

- `sed 's/a/b/' f > g` → `(Get-Content f) -replace 'a','b' | Set-Content g`
- `kubectl patch -p '{"spec":...}'` → `invalid JSON patch` (quotes stripped). Use
  `--patch-file x.yaml` (YAML works). Inline YAML flow `-p '{spec: ...}'` also failed.
- `kubectl create ... 2>&1 | head -3` → `2>&1 | ForEach-Object { "$_" } | Select-Object -First 3`
- jsonpath in **single quotes**; escape dots in annotation names: `kubectl\.kubernetes\.io/...`
- jq without `"` inside works (`jq -r '.spec.replicas'`); otherwise `ConvertFrom-Json`.
- Trivy JSON without jq: `$v = @($scan.Results | % { $_.Vulnerabilities } | ? { $_ }); $v | Group-Object Severity`
- Secrets via API: build the body with `@{ data = $pw } | ConvertTo-Json`, `Invoke-RestMethod -Method Put`.

---

## 7. Reviewing a generated workflow (my checklist)

runs-on label exists · triggers/paths right · versions pinned (no `curl .../main/... | sh`) ·
secrets only via `env:` · fails on what should block (`--exit-code 1`), no `|| true` · push last ·
tag = SHA · works on *this* platform (dind `DOCKER_HOST`, inside Nexus name, `upload-artifact@v3`) ·
reports uploaded with `if: always()` · `timeout-minutes` · I can explain every line.

---

## 8. Results / what broke (fill in)

| | Result |
|---|---|
| First green `python-ci` run | run #..., total ..., slowest step ... |
| Image in Nexus | `hello-py-app:...` (SHA) |
| `hello-py-ci` answered | `...` |
| Ex 1 review: 3 changes | 1. ... 2. ... 3. ... |
| Ex 3 go-ci / java-ci | ... |
| Ex 5 fail-safe | scan exit code ..., push step skipped? ... |

What broke for me and how I fixed it:

- ...
- ...
