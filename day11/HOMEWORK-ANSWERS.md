# Day 11 homework: answers, in detail

Assignments: `day-11-first-ci-and-kubectl/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day11/`. All commands are
Windows PowerShell 5.1, run from `C:\Workspace\aiops-training` unless they `cd`.

What I could check on 2026-12-11: the download URLs used by the Exercise 3 workflows, the kubectl requests of Exercise 4 (with `--dry-run=server`, which changes nothing), and
that the download URLs in the Exercise 3 workflows answer. I did **not** push anything to Forgejo
or run the pipelines (Nexus was scaled to 0 with its EULA not accepted, and other work was using
the cluster), so the pipeline results below are **expected, not captured**. Fill in your own.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Review Claude's workflow | `review.md` | ❌ yours to write. Model answer below |
| 2 | Timing table | `timing.md` | ❌ needs three real runs. Template below |
| 3 | Go and Java pipelines | `go-ci.yaml`, `java-ci.yaml` | ✅ written (URLs checked; not run) |
| 4 | kubectl detective | `kubectl-internals.md` | ❌ yours to write. Real `-v=8` output below |
| 5 | Make it fail safely | notes | ❌ needs a pipeline run. Steps below |

---

## Exercise 1: Review Claude's workflow

> Ask Claude Code for a workflow for the **Go** app (`go-api`), then review it with the checklist.
> Record, in `review.md`, three things you changed or rejected and why.

### Solution

1. Put the Go app into your repo (Exercise 3 needs it too):

   ```powershell
   cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
   Copy-Item -Recurse C:\Workspace\aiops-training\day-07-traefik-ingress\go-api .\go-api
   Get-ChildItem .\go-api -Name          # Dockerfile  go.mod  main.go  main_test.go
   ```

2. In that folder, ask Claude Code something like: *"Write a Forgejo Actions workflow
   `.forgejo/workflows/go-ci.yaml` for the Go app in `go-api/`: tests with coverage, build the image,
   scan it with Trivy, push it to Nexus."* Don't give it the platform details on purpose: the review
   is about what it **assumes**.
3. Review it line by line with the checklist (TUTORIAL Step 9) and write `review.md`.

### What a first draft typically looks like

This is the kind of answer you get without platform context (my own example, written while
preparing these notes; yours will differ in the details):

```yaml
name: Go CI
on: [push, pull_request]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with: {go-version: '1.22'}
      - run: go test ./...
        working-directory: go-api
      - uses: docker/setup-buildx-action@v3
      - uses: docker/login-action@v3
        with:
          registry: ${{ secrets.REGISTRY }}
          username: ${{ secrets.REGISTRY_USER }}
          password: ${{ secrets.REGISTRY_PASSWORD }}
      - uses: docker/build-push-action@v6
        with:
          context: go-api
          push: true
          tags: ${{ secrets.REGISTRY }}/go-api:latest
      - uses: aquasecurity/trivy-action@master
        with: {image-ref: '${{ secrets.REGISTRY }}/go-api:latest'}
```

### Model `review.md` (three changes, with reasons)

1. **`runs-on: ubuntu-latest` → `runs-on: docker`.** Our runner only has the labels `docker` and
   `ubuntu-latest`, and both mean `node:20-bookworm` (Day 10 runner.yaml). It happens to work here,
   but it hides that the job does **not** run on a GitHub Ubuntu VM with Docker, Go and buildx
   preinstalled. I use the label that says what it is. (Checklist 1 and 7.)
2. **Rejected: push before scan, and tag `latest`.** The draft builds and pushes in one action, then
   scans what's already in the registry: a vulnerable image is published before anyone looks at it.
   And `latest` can't be traced to a commit. Changed to: `docker build` → `trivy image` → `docker push`,
   tag `${{ github.sha }}`. (Checklist 5 and 6.)
3. **Rejected: `docker/setup-buildx-action`, `docker/login-action`, `docker/build-push-action`,
   `aquasecurity/trivy-action@master`.** Four third-party actions for what four shell lines do; they
   assume a local Docker socket (we have dind on `tcp://127.0.0.1:2375`), and `@master` runs whatever
   that branch contains today. Replaced with plain `docker build/login/push` and Trivy pinned to
   `v0.58.1`. (Checklist 3 and 7.)

Also worth writing down if you saw them: `go-version: '1.22'` while `go.mod` says `go 1.23`
(the build would download a newer toolchain, or fail); no coverage (`-coverprofile`); the registry
host in a **secret** (it isn't secret, and it makes logs unreadable: `***/go-api`); no
`upload-artifact`; `on: [push, pull_request]` runs twice for a PR branch.

My corrected version is Exercise 3's [`go-ci.yaml`](go-ci.yaml).

### Things to notice

- A generated workflow is usually **valid** and **plausible**; the problems are assumptions about
  the platform (labels, registry, Docker socket, which actions exist on your Forgejo's mirror).
- The question that finds most issues: "*what would happen if this step failed / were compromised?*"

---

## Exercise 2: Timing table

> Run the Python pipeline three times (push an empty commit with `git commit --allow-empty`). Record
> per-step times in `timing.md`.

### The catch: an empty commit may not start `python-ci`

`python-ci.yaml` triggers on `push` **with a `paths:` filter**. An empty commit changes no files,
so nothing matches `python-hello/**`, and as far as I can tell from how Forgejo matches path filters
(an empty list of changed files never matches), **no `python-ci` run starts** (only Day 10's
`hello.yaml`, which has no filter). Try it once and see. If no run appears, use one of these:

| Option | How | Note |
|---|---|---|
| a. Touch a file in the folder | `Add-Content python-hello\.ci-runs (Get-Date -Format o)`, commit, push | simplest; each run is a real change |
| b. Re-run from the UI | run page → **Re-run all jobs** | same commit, new job container |
| c. Add `workflow_dispatch:` under `on:` | then the Actions page shows **Run workflow** | push this change once (it touches the workflow file, which is in `paths:`) |

With option a:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
foreach ($i in 1..3) {
  Add-Content python-hello\.ci-runs "run $i $(Get-Date -Format o)"
  git add python-hello\.ci-runs
  git commit -m "CI timing run $i"
  git push forgejo main
  Read-Host "Wait until run $i finished in the Actions page, then press Enter"
}
```

- `foreach ($i in 1..3) { ... }`: three times (`1..3` = 1, 2, 3).
- `Add-Content FILE TEXT`: append a line (Bash: `echo ... >> FILE`).
- `Read-Host` pauses, so the three runs don't queue behind each other and disturb the timings.
  (Here `Read-Host` is fine: it's not a password.)

### Where the times are

On each run's page every step shows its duration on the right. Write them into `timing.md`:

```markdown
| Step                          | Run 1 | Run 2 | Run 3 |
|-------------------------------|------:|------:|------:|
| Set up job                    |       |       |       |
| Install tools                 |       |       |       |
| Unit tests and coverage       |       |       |       |
| Scan the source tree          |       |       |       |
| Build image                   |       |       |       |
| Scan the image                |       |       |       |
| Push image to Nexus           |       |       |       |
| Collect reports + upload      |       |       |       |
| **Total**                     |       |       |       |
```

### What to expect (not measured by me)

The lesson's single run: 12 + 58 + 31 + 19 + 44 + 27 + 6 + 1 + 2 s ≈ **3.3 minutes**. On yours:

- Run 1 is the slowest if the runner pod is new: "Set up job" includes pulling `node:20-bookworm`
  (~400 MB) into dind (Day 10 measured 4 min vs 26 s).
- Runs 2 and 3: **Install tools, Unit tests (pip), both scans (Trivy DB) stay about the same**,
  because the job container is new every time and downloads everything again.
- "Build image" gets faster from run 2: dind keeps its layer cache (`python:3.12-slim` and the pip
  layer are reused when `requirements.txt` didn't change). That's the one cache this pipeline has,
  and it disappears when the runner pod restarts (`emptyDir`).
- "Push" is fast after the first run: Nexus already has the base layers.

Write one conclusion line under the table, e.g. "~70 % of each run is downloading tools and
dependencies; only the tests and the build are about our code".

---

## Exercise 3: Go and Java pipelines

> Write `go-ci.yaml` and `java-ci.yaml` (tests, coverage, image build, push). For Java use
> `mvn -B verify` and archive the surefire and JaCoCo reports.

### Solution

Both files are in this folder: [`go-ci.yaml`](go-ci.yaml) and [`java-ci.yaml`](java-ci.yaml). They
follow `python-ci.yaml` step by step and fix the review findings (secrets via `env:`, installer
pinned to the tag, `if: always()` on the reports, `timeout-minutes`, `workflow_dispatch:`).

Put the apps and the workflows into the repo:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
Copy-Item -Recurse C:\Workspace\aiops-training\day-07-traefik-ingress\go-api .\go-api   # if not done in Ex. 1
Copy-Item -Recurse C:\Workspace\aiops-training\day-04-data-services-and-appwrite\java-app .\java-app
Remove-Item -Recurse -Force .\java-app\target -ErrorAction SilentlyContinue     # build output: never commit it
Add-Content .gitignore 'target/'
Copy-Item ..\day11\go-ci.yaml, ..\day11\java-ci.yaml .forgejo\workflows\
git add .gitignore go-api java-app .forgejo\workflows
git commit -m "Add Go and Java CI"
git push forgejo main
```

### The interesting decisions

| Problem | Go | Java |
|---|---|---|
| The job container is `node:20-bookworm` (`actions/checkout` needs Node, so you can't just use `golang:1.23` / `maven:3.9-...` as the job image) | download Go 1.23.4 from go.dev into `/usr/local/go` | Debian 12 only packages **JDK 17**, the pom says `release 21`: download Temurin 21 from Adoptium + Maven 3.9.9 from archive.apache.org |
| Make the tools visible to later steps | `echo "/usr/local/go/bin" >> "$GITHUB_PATH"` | same for `/opt/jdk/bin` and Maven's `bin`, plus `JAVA_HOME` in `env:` |
| Tests + coverage | `go vet`, `go test -cover -coverprofile=cover.out`, `go tool cover -func` | `mvn -B verify`: compile, surefire tests, JaCoCo report (bound to `test` in this pom, Day 9), shaded jar |
| Reports archived | `cover.out` | `target/surefire-reports/` → `reports/surefire`, `target/site/jacoco/` → `reports/jacoco` |
| Image | `docker build go-api` (multi-stage, `FROM scratch`, ~8 MB) | `docker build java-app` (its Dockerfile runs Maven **again** inside the build: wasted minutes; Day 13's build.sh/BuildKit approach fixes it) |

### Check the test commands locally first (not captured by me)

My run of these was stopped (the machine ran out of memory), so here are the commands and what
Day 9 measured for the same code:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs\go-api
docker run --rm -v "${PWD}:/src" -w /src golang:1.23 sh -c "go vet ./... && go test -cover -coverprofile=cover.out ./... && go tool cover -func=cover.out"
#  expected (Day 9): ok  example.com/goapi  coverage: 67.9% of statements; newHandler 100%, main 0%
cd ..\java-app
docker run --rm -v "${PWD}:/src" -v maven-repo:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 mvn -B verify
#  expected (Day 9): Tests run: 9, Failures: 0 ... BUILD SUCCESS;
#  target\surefire-reports\TEST-*.xml and target\site\jacoco\jacoco.xml exist
```

The first Go run in a fresh container is slow (it compiles the standard library for `go vet`).

Also checked: the four download URLs in the workflows (`go.dev/dl/go1.23.4...`, Adoptium's latest
JDK 21, Maven 3.9.9, Trivy's `v0.58.1/contrib/install.sh`) all answered `200`. The whole workflows
were **not** run.

> **Update 2026-12-14:** the installer script still answers 200, but the Trivy **binary** v0.58.1
> is gone: the installer's download now gets **404** (every version before 0.69.3 was removed).
> My `go-ci.yaml` and `java-ci.yaml` now pin `v0.77.0`; see Day 11 Step 2.

### Things to notice

- `GITHUB_PATH` / `GITHUB_ENV` work in Forgejo too: a step writes to the file, the **next** steps
  see the new PATH. Within the same step, call `/usr/local/go/bin/go` directly if needed.
- Each workflow has its own `paths:`, so a Go change doesn't rebuild Java. In a monorepo that
  matters; with 1000 repos (Day 13), copy-pasting three of these per repo doesn't scale.
- Trivy on a `FROM scratch` Go image finds no OS packages, but it still reads the Go binary's
  build info: findings there are **Go standard library** CVEs, fixed by building with a newer Go
  patch release.

---

## Exercise 4: kubectl detective

> With `-v=8`, find the exact URL and HTTP method kubectl uses for `kubectl -n apps delete pod <name>`
> and for `kubectl -n apps scale deploy hello-py-ci --replicas=1`. Put both in `kubectl-internals.md`.

### Solution

```powershell
$pod = kubectl -n apps get pods -l app=hello-py-ci -o jsonpath='{.items[0].metadata.name}'
kubectl -n apps delete pod $pod -v=8 2>&1 | ForEach-Object { "$_" } |
  Select-String 'Request Body|"Request"|"Response"' -Context 0,1
kubectl -n apps scale deploy hello-py-ci --replicas=1 -v=8 2>&1 | ForEach-Object { "$_" } |
  Select-String 'Request Body|"Request"|"Response"|Content-Type'
```

(Deleting one pod of `hello-py-ci` is safe: the ReplicaSet creates a new one. Add
`--dry-run=server` if you only want to look.) `-v=8` logs go to stderr, hence `2>&1`, and
`ForEach-Object { "$_" }` turns PowerShell 5.1's red error records into plain lines.

### Proof (real output, 2026-12-11)

I ran both with `--dry-run=server` against my Day 7 `hello-py` (my cluster had no `hello-py-ci`,
and other work was using it). The only differences from a real run are the `dryRun` markers.

```
"Request Body" body={"propagationPolicy":"Background","dryRun":["All"]}
"Request" verb="DELETE" url="https://127.0.0.1:59789/api/v1/namespaces/apps/pods/hello-py-765d6b84bf-lzqsc"
"Response" status="200 OK"
pod "hello-py-765d6b84bf-lzqsc" deleted from apps namespace (server dry run)

"Request" verb="GET" url="https://127.0.0.1:59789/apis/apps/v1/namespaces/apps/deployments/hello-py"
"Response" status="200 OK"
"Request Body" body="{\"spec\":{\"replicas\":1}}"
"Request" verb="PATCH" url="https://127.0.0.1:59789/apis/apps/v1/namespaces/apps/deployments/hello-py/scale?dryRun=All"
    Content-Type: application/merge-patch+json
"Response" status="200 OK"
deployment.apps/hello-py scaled (server dry run)
```

### Model `kubectl-internals.md`

| Command | Method | URL (path) | Body |
|---|---|---|---|
| `kubectl -n apps delete pod <name>` | `DELETE` | `/api/v1/namespaces/apps/pods/<name>` | `{"propagationPolicy":"Background"}` |
| `kubectl -n apps scale deploy hello-py-ci --replicas=1` | `GET`, then `PATCH` | `/apis/apps/v1/namespaces/apps/deployments/hello-py-ci`, then `.../deployments/hello-py-ci/scale` | `{"spec":{"replicas":1}}`, `Content-Type: application/merge-patch+json` |

Host: `https://127.0.0.1:<port>` = the kind API server as published on my laptop (port from
`kubectl config view --minify`).

### Things to notice

- **`/api/v1` vs `/apis/apps/v1`**: Pods are in the original "core" group; Deployments are in the
  `apps` group. The URL tells you the API group and version of every kind.
- **A real delete does more:** without `--dry-run`, kubectl waits for the pod to disappear (default
  `--wait=true`), so you also see a `GET .../pods?fieldSelector=metadata.name%3D<name>&watch=true`.
  Then the ReplicaSet controller (not kubectl) creates a replacement pod: kubectl only changed the
  stored state.
- **scale uses the `/scale` subresource** with a small merge patch, not a PATCH of the whole
  Deployment. RBAC can grant `deployments/scale` separately, and the HPA uses the same endpoint.
- Nothing kubectl does is magic: with the URL, the method and your client certificate you could
  do the same with `curl.exe`. `-v=9` prints exactly that `curl` command.

---

## Exercise 5: Make it fail safely

> Add `--exit-code 1 --severity CRITICAL` to the image scan, push the **vulnerable** image from
> Day 8 as a test, confirm the pipeline stops before the push step, then revert.

### Solution

Do it on a **branch**, so `main` never contains the vulnerable test:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
git checkout -b failsafe-test
Copy-Item -Recurse C:\Workspace\aiops-training\day-08-security-and-supply-chain\security\vulnerable .\python-hello\vulnerable
```

Edit `.forgejo\workflows\python-ci.yaml` (in VS Code: `code .forgejo\workflows\python-ci.yaml`),
two steps:

```yaml
      - name: Build image                    # TEST ONLY: build Day 8's vulnerable app instead
        run: docker build -f python-hello/vulnerable/Dockerfile -t "$REGISTRY/$IMAGE:${{ github.sha }}" python-hello/vulnerable

      - name: Scan the image
        run: |
          mkdir -p reports
          trivy image --timeout 20m --exit-code 1 --severity CRITICAL --format json --output reports/trivy-image.json "$REGISTRY/$IMAGE:${{ github.sha }}"
          jq '[.Results[]?.Vulnerabilities[]?] | length' reports/trivy-image.json
```

Optional but useful: add `if: always()` to "Collect reports" and `upload-artifact`, so you can
download the scan report of the failed run.

```powershell
git add python-hello\vulnerable .forgejo\workflows\python-ci.yaml
git commit -m "TEST: CI must refuse a vulnerable image"
git push forgejo failsafe-test
```

### What you should see (expected, not run)

```
✓ Install tools
✓ Unit tests and coverage
✓ Scan the source tree             (still --exit-code 0: report only)
✓ Build image                      (python:3.8-slim-buster, flask 1.1.2, pyyaml 5.3 ...)
✗ Scan the image                   trivy exits 1: CRITICAL findings exist
⊘ Push image to Nexus              skipped
⊘ Collect reports / upload         skipped (unless you added if: always())
```

Confirm nothing was pushed (in Nexus there's no `hello-py-app` version with this commit's SHA):

```powershell
$SHA = git rev-parse HEAD
(Invoke-RestMethod "$NX/components?repository=docker-hosted" -Headers $NX_AUTH).items |
  Where-Object { $_.version -eq $SHA }             # prints nothing = not pushed ✅
```

(`$NX`, `$NX_AUTH` as in TUTORIAL Step 5.)

### Revert

```powershell
git checkout main
git branch -D failsafe-test                      # delete the local test branch
git push forgejo --delete failsafe-test          # and the one on Forgejo
```

Decide consciously whether `main` keeps the gate. If yes, change **only** the scan line on `main`
(not the build line), and consider `--ignore-unfixed`: a CRITICAL that has no fix yet would
otherwise block every build until the distro ships one.

### Things to notice

- **Order is the safety mechanism.** The gate works because "Scan the image" comes before "Push":
  bash `-e` fails the step, the job stops, later steps are skipped. A scan placed after the push
  would only tell you *after* publishing.
- `--exit-code 1` decides "fail or not"; `--severity CRITICAL` decides "on what". The JSON report
  still lists what it found, which is why uploading reports with `if: always()` matters.
- `--exit-code 0` in "Scan the source tree" still means "report only". A real policy decides per
  scan what blocks (Day 15: guard rails and OPA).
- Don't just delete the gate when it fires. Read the finding: fixable → bump the base or the
  package; not fixable → a time-limited, written exception (`.trivyignore` with a comment and a
  date), never a silent `|| true`.
