# Day 11 tutorial: your first CI pipeline, and how kubectl really works

## Purpose

Today you stop building and pushing images by hand. You put a **CI pipeline** (a workflow file in
the repo) in front of the Day 10 platform: every push to the Python app runs its tests, measures
coverage, scans the code and the image for known vulnerabilities, builds the image and pushes it to
Nexus, and keeps the reports. Then you deploy that exact image with `kubectl` and look under the
hood: every `kubectl` command is just an HTTPS request to the Kubernetes API, and you'll read those
requests yourself. In a real company this is the daily loop: nobody ships an image built on a
laptop, and "the pipeline is green" is the gate for everything after it. Afterwards you can read
and review a workflow file (also one an AI wrote for you), find out why a step is slow or failing,
deploy a CI-built image by its commit SHA, and explain what `apply`, `create`, `diff` and `scale`
send to the API server.

Learning objectives:

- read a Forgejo/GitHub Actions workflow line by line: triggers, `runs-on`, steps, `env`, secrets, artifacts;
- run a test → scan → build → scan → push pipeline and read its per-step timings;
- review an AI-written workflow with a checklist, and change what's wrong;
- deploy an image by commit SHA with `kubectl apply` + `kubectl set image`, and verify it;
- tell imperative (`create`, `set image`, `scale`) from declarative (`apply`, `diff`) kubectl, and why mixing them causes drift;
- use `kubectl -v=6/-v=8` to see the exact HTTP method and URL behind a command.

A step-by-step walkthrough you can do from zero. Every file is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).
The Exercise 3 workflows are in this folder: [`go-ci.yaml`](go-ci.yaml), [`java-ci.yaml`](java-ci.yaml).

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8 GB, 4 CPUs), kind `kind-ai-ops-training`
(Kubernetes v1.37.0, kubectl v1.37.2), with the Day 10 platform running (Forgejo + runner up,
**Nexus scaled to 0, EULA not yet accepted**). What I really ran, with real output below:
the PowerShell versions of the lesson's kubectl commands that **don't change the cluster**
(`kubectl diff`, `kubectl apply --dry-run=server`, `kubectl delete/scale ... --dry-run=server -v=8`,
`-o jsonpath`, a patch with `--dry-run=server`), and `curl.exe` against the existing Day 7 `hello-py`.
I started the pipeline's test commands (Python, Go) in containers on copies, but the machine ran
out of memory (the cluster was busy) and they were stopped before finishing, so **no test output
here is captured**. What I did **not** run: pushing to Forgejo, the pipeline itself, the
Nexus push, and the real `kubectl apply` / `set image` / `create` of `hello-py-ci` (other work was
using the same cluster, and Nexus needs your EULA acceptance first). Outputs of those are marked
**"lesson's output"** or **"expected (not run)"**. Your times, SHAs and pod names will differ.

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). Run them from the repo
root (`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 2.5 hours, much of it waiting for the slow pipeline. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Put the Python app into hello-apps](#step-1-put-the-python-app-into-hello-apps)
  - [Step 2. The pipeline file, line by line](#step-2-the-pipeline-file-line-by-line)
  - [Step 3. Give the pipeline its Nexus secrets](#step-3-give-the-pipeline-its-nexus-secrets)
  - [Step 4. Push and watch the run](#step-4-push-and-watch-the-run)
  - [Step 5. What the run produced](#step-5-what-the-run-produced)
  - [Step 6. Deploy the CI-built image with kubectl](#step-6-deploy-the-ci-built-image-with-kubectl)
  - [Step 7. Imperative versus declarative](#step-7-imperative-versus-declarative)
  - [Step 8. Look inside kubectl](#step-8-look-inside-kubectl)
  - [Step 9. Review a workflow someone else wrote](#step-9-review-a-workflow-someone-else-wrote)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

You need the Day 10 platform, **with Nexus working**:

```powershell
kubectl config current-context                       # kind-ai-ops-training
kubectl -n platform get deploy
#  NAME             READY   UP-TO-DATE   AVAILABLE
#  forgejo          1/1     1            1
#  forgejo-runner   1/1     1            1
#  nexus            0/0     0            0          ← mine on 2026-12-11: scaled to 0
```

If Nexus shows `0/0`, start it and finish the Day 10 Nexus setup (TUTORIAL Day 10, Step 7):

```powershell
kubectl -n platform scale deploy/nexus --replicas=1
kubectl -n platform rollout status deploy/nexus --timeout=600s     # 2–5 minutes
```

Then, in the Nexus UI (<http://localhost:30081>, user `admin`): **accept the EULA** (onboarding
wizard), check that the `docker-hosted` repository exists (`.\heyjobs-labs\day10\nexus-repos.ps1`
creates it) and that the **Docker Bearer Token realm** is active. Without these three, the pipeline's
push step fails with `403` or `unauthorized`.

Also needed:

- the practice repo `C:\Workspace\aiops-training\heyjobs-labs\hello-labs` (branch `main`, remote
  `forgejo` → `http://forgejo.localhost:8080/labadmin/hello-apps.git`), from Day 10;
- the Day 10 helper variables for the Forgejo API, in each new PowerShell window:

  ```powershell
  $FJ_PW = [Net.NetworkCredential]::new('', (Read-Host "Forgejo labadmin password" -AsSecureString)).Password
  $FJ    = 'http://127.0.0.1:8080/api/v1'
  $FJ_H  = @{
    Host          = 'forgejo.localhost'
    Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("labadmin:$FJ_PW"))
  }
  ```

## A1. PowerShell rules for today

The lesson's commands are Bash. These are the differences you'll meet today; every command below
already follows them.

| # | Rule | Why |
|---|---|---|
| 1 | Variables: `$SHA = git rev-parse HEAD` | Bash `SHA=$(git rev-parse HEAD)` gives *"The term 'SHA=...' is not recognized"* |
| 2 | No `&&`: write `A; if ($?) { B }`, or separate lines | Windows PowerShell 5.1 has no `&&` / `\|\|` (PowerShell 7 does) |
| 3 | `curl.exe`, never `curl` | `curl` is an alias for `Invoke-WebRequest` in Windows PowerShell |
| 4 | API calls: `http://127.0.0.1:8080` + `-Headers @{ Host = 'forgejo.localhost' }` | PowerShell cmdlets can't resolve `*.localhost`; `curl.exe`, git and browsers can |
| 5 | No JSON or jq filters containing `"` passed to programs | Windows PowerShell 5.1 strips the inner `"`. Use `Invoke-RestMethod -Body` and `ConvertFrom-Json` |
| 6 | `sed 's/a/b/' f > g` becomes `(Get-Content f) -replace 'a','b' \| Set-Content g` | no `sed` in PowerShell; `-replace` uses regular expressions too |
| 7 | `/tmp/x` becomes `$env:TEMP\x`; `/dev/null` becomes `NUL` | Windows paths |
| 8 | `2>&1 \| head -3` becomes `2>&1 \| Select-Object -First 3` | no `head`. In 5.1, `2>&1` on a program turns its error lines into red "error records"; `\| ForEach-Object { "$_" }` turns them back into plain text |
| 9 | Line continuation: backtick `` ` `` at the very end | Bash uses `\` |

Inside the workflow file nothing changes: the job runs in a **Linux container**, so its `run:`
scripts are Bash and stay Bash.

---

# Part B: The ideas

## B1. What a CI pipeline is

```
 git push ──▶ Forgejo sees .forgejo/workflows/*.yaml ──▶ queues a job ──▶ runner takes it
                                                                         │
     ┌───────────────────────────────────────────────────────────────────┘
     ▼  one job = one fresh container, steps run in order, the first failing step stops the job
 checkout → install tools → unit tests + coverage → scan source → build image → scan image → push → collect reports
                                                                                               │
                                       Nexus (the image, tagged with the commit SHA)  ◀────────┘
                                       Forgejo (the run log + a "reports" artifact)
```

**CI** (continuous integration) = every push is built and tested the same way, by a machine, and
the result is visible to everyone. The pipeline is **code in the repo** (`.forgejo/workflows/`),
so it's reviewed and versioned like the app.

Why the order matters: cheap checks first (tests take seconds), expensive ones later (building an
image), and **the push is last**: nothing reaches the registry unless every check before it passed.
Exercise 5 uses that.

## B2. Where the job runs (Day 10's runner)

```
 runner pod (namespace platform)
 ├─ runner container ── polls Forgejo, gets the job, asks Docker to start a job container
 └─ dind container  ── a Docker daemon on tcp://127.0.0.1:2375
        └─ job container: node:20-bookworm, network: host
              steps run here; "docker build/push" talk to tcp://127.0.0.1:2375 = the dind daemon
```

- The job container is **thrown away** after the job: everything installed in it (apt packages,
  Trivy, its vulnerability DB, pip packages) is downloaded again on the next run. That's why the
  lesson calls this pipeline "slow on purpose". Day 12 (caches) and Day 13 (a baked builder image)
  fix it.
- `network: host` means the job container shares the runner pod's network, so `127.0.0.1:2375` is
  the dind sidecar and `nexus.platform.svc.cluster.local` resolves (the **inside** name, Day 10 B2).

## B3. Secrets

A workflow must log in to Nexus, but the password must never be in the repo. Forgejo stores
**repository secrets** (Settings → Actions → Secrets); a workflow reads them as
`${{ secrets.NAME }}`. Forgejo replaces the value with `***` in the logs. Anyone who can push a
workflow to that repo can use the secret, though: secrets protect against *reading the repo*, not
against *writing workflows*.

## B4. How kubectl really works

```
 kubectl ──(HTTPS + your client cert from ~/.kube/config)──▶ API server ──▶ etcd (the stored objects)
                                                              ▲
             controllers (Deployment → ReplicaSet → Pods), the scheduler, kubelets
             all WATCH the API server and make reality match the stored objects
```

`kubectl` is a REST client. Every command becomes one or more HTTP requests:

| kubectl | HTTP | Path (namespaced) |
|---|---|---|
| `get deploy x` | `GET` | `/apis/apps/v1/namespaces/NS/deployments/x` |
| `create -f` | `POST` | `/apis/apps/v1/namespaces/NS/deployments` |
| `apply -f` (object exists) | `GET`, then `PATCH` | `.../deployments/x` |
| `delete pod x` | `DELETE` | `/api/v1/namespaces/NS/pods/x` (core group: `/api/v1`, others: `/apis/GROUP/VERSION`) |
| `scale deploy x` | `GET`, then `PATCH` | `.../deployments/x/scale` (the **scale subresource**) |
| `set image` | `GET`, then `PATCH` | `.../deployments/x` |

Two styles:

- **Imperative**: "do this now" (`create`, `scale`, `set image`, `delete`). Quick, but the file in
  git no longer describes what runs.
- **Declarative**: "make it look like this file" (`apply`, `diff`). `apply` stores the file it
  applied in the annotation `kubectl.kubernetes.io/last-applied-configuration` and next time
  computes what changed. Fields you set in the file are owned by the file: an imperative change to
  them is **undone by the next `apply`** (Step 7 shows this with the image tag).

---

# Part C: The walkthrough

## Step 1. Put the Python app into hello-apps

The pipeline expects the app in a `python-hello/` folder at the root of the repo (its `paths:`
filter and every `working-directory` say so). Your `hello-labs` repo has only `greeter.py` and
`tests/` so far. Copy the Day 2 app in, without the generated junk:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
Copy-Item -Recurse C:\Workspace\aiops-training\day-02-docker-basics\python-hello .\python-hello
Remove-Item -Recurse -Force .\python-hello\.venv, .\python-hello\.pytest_cache, .\python-hello\.coverage `
  -ErrorAction SilentlyContinue
Get-ChildItem .\python-hello -Recurse -Directory -Filter __pycache__ | Remove-Item -Recurse -Force
Get-ChildItem .\python-hello -Recurse -Name
#  tests
#  api.py  appwrite_hello.py  Dockerfile  Dockerfile.app  greeter.py  hello.py  hello_db.py
#  pytest.ini  requirements-dev.txt  requirements.txt
#  tests\test_api.py  tests\test_greeter.py
```

| Line | What it does |
|---|---|
| `Copy-Item -Recurse SRC .\python-hello` | copy the whole folder (Bash: `cp -r`) |
| `Remove-Item -Recurse -Force A, B, C -ErrorAction SilentlyContinue` | delete the local virtualenv, pytest cache and coverage data file if they exist (Bash: `rm -rf`); no red error for ones that don't |
| `Get-ChildItem ... -Directory -Filter __pycache__ \| Remove-Item ...` | find every `__pycache__` folder below and delete it (Bash: `find -name __pycache__ -exec rm -rf`) |

Add a `.gitignore` so generated files never get committed (this also hides the two `__pycache__`
folders `git status` already shows):

```powershell
@'
__pycache__/
.pytest_cache/
.venv/
.coverage
coverage.xml
junit.xml
htmlcov/
reports/
'@ | Set-Content -Encoding ascii .gitignore
git status --short
#  ?? .gitignore
#  ?? python-hello/
```

`@' ... '@` is a here-string (several lines, taken literally; the closing `'@` must start its
line). `Set-Content -Encoding ascii` writes it as plain ASCII (no byte-order mark).

Check the tests pass **before** CI runs them; it's the same command the pipeline uses, in the same
kind of Linux container:

```powershell
cd python-hello
docker run --rm -v "${PWD}:/src" -w /src python:3.12-slim sh -c `
  "pip install -q -r requirements-dev.txt && pytest -q --cov=. --cov-report=term"
cd ..
```

Expected output (not captured today; the numbers are from my Day 9 run of the same tests, whose
report format differs slightly):

```
.............                                                            [100%]
---------- coverage: platform linux, python 3.12 ----------
Name                    Stmts   Miss  Cover
-------------------------------------------
api.py                     79     26    67%
...
TOTAL                     204     99    51%
13 passed in ...s
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/src"` | mount this folder at `/src`. Braces required: `"$PWD:/src"` is a parse error in PowerShell |
| `sh -c "... && ..."` | the `&&` is fine: it runs in the container's Linux shell, not in PowerShell |
| `--cov=. --cov-report=term` | coverage of this folder, as a table in the terminal (the pipeline adds `--cov-report=xml` and `--junitxml`) |

(This run leaves `.coverage` in the folder; `.gitignore` keeps it out of git.)

## Step 2. The pipeline file, line by line

File: `day-11-first-ci-and-kubectl/ci/python-ci.yaml`. Copy it into the repo, and make two
changes while copying: a newer Trivy version, and a longer Trivy time limit:

```powershell
New-Item -ItemType Directory -Force .forgejo\workflows | Out-Null
$wf = (Get-Content -Raw C:\Workspace\aiops-training\day-11-first-ci-and-kubectl\ci\python-ci.yaml) `
        -replace 'v0\.58\.1', 'v0.77.0' `
        -replace 'trivy (fs|image) ', 'trivy $1 --timeout 20m '
[IO.File]::WriteAllText("$PWD\.forgejo\workflows\python-ci.yaml", $wf)
Select-String -Path .forgejo\workflows\python-ci.yaml -Pattern 'v0.77.0|--timeout'   # 3 lines
```

> **Why not copy the course file as is?** It pins Trivy **v0.58.1**, and that version can't be
> downloaded any more. Trivy's download server (`get.trivy.dev`) and the GitHub release page both
> answer **404** for every version older than 0.69.3 (checked 2026-12-14). With the course file
> unchanged, the `Install tools` step fails right after `found version: 0.58.1`.
> v0.77.0 was the newest release then. If it 404s too one day, take the newest tag from
> https://github.com/aquasecurity/trivy/releases.
>
> **Why `--timeout 20m`?** Trivy's default time limit is **5 minutes**, and the clock includes
> downloading its vulnerability database (about 150 MB) on the first scan. Inside the kind cluster
> that download took **6 minutes** on my machine, so the scan step died with
> `context deadline exceeded` before scanning anything. 20 minutes leaves room; Day 13 removes the
> download from every run.

| Piece | Meaning |
|---|---|
| `Get-Content -Raw FILE` | the whole file as one string (not a list of lines) |
| `-replace 'v0\.58\.1', 'v0.77.0'` | swap the version text; the first part is a regex, so `\.` means a literal dot |
| `-replace 'trivy (fs\|image) ', 'trivy $1 --timeout 20m '` | add the flag to both scans; `(fs\|image)` captures the word, `$1` puts it back (single quotes, so PowerShell leaves `$1` for the regex) |
| `` ` `` at the end of a line | continue the command on the next line |
| `[IO.File]::WriteAllText(...)` | write the text without the byte-order mark (BOM) that Windows PowerShell 5.1's `Set-Content -Encoding utf8` adds |

```yaml
name: python-ci                          # the name in the Actions list
on:
  push:                                  # run on pushes...
    paths:                               # ...but only if one of these changed:
      - "python-hello/**"                #    anything in the app folder
      - ".forgejo/workflows/python-ci.yaml"   #    or this file itself
env:                                     # environment variables for every step
  REGISTRY: nexus.platform.svc.cluster.local:5000    # Nexus' Docker port, INSIDE name (Day 10 B2)
  IMAGE: hello-py-app
  DOCKER_HOST: tcp://127.0.0.1:2375      # docker CLI → the runner pod's dind sidecar
jobs:
  build:                                 # one job, called "build"
    runs-on: docker                      # a runner LABEL: Day 10's runner registered "docker"
    steps:
      - uses: actions/checkout@v4        # clone the repo at the pushed commit into the job container

      - name: "Install tools (slow, repeated on every run)"
        run: |                           # "|" = a multi-line Bash script follows
          apt-get update -qq             # refresh Debian's package lists (-qq: quiet)
          apt-get install -y -qq python3-venv python3-pip docker.io curl jq > /dev/null
                                         # Python 3.11 (Debian 12), the docker CLI, curl, jq
          curl -sfL https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh | sh -s -- -b /usr/local/bin v0.77.0
                                         # download Trivy's installer from GitHub and run it:
                                         # trivy v0.77.0 into /usr/local/bin (course file: v0.58.1, now 404)
          trivy --version

      - name: Unit tests and coverage
        working-directory: python-hello  # run this step inside python-hello/
        run: |
          python3 -m venv /tmp/venv      # a virtualenv outside the repo
          /tmp/venv/bin/pip install -q -r requirements-dev.txt
          /tmp/venv/bin/pytest --cov=. --cov-report=term --cov-report=xml --junitxml=junit.xml
                                         # tests + coverage table + coverage.xml + junit.xml (Day 9)

      - name: Scan the source tree (dependencies and secrets)
        run: trivy fs --timeout 20m --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 0 python-hello
                                         # --timeout 20m: added by the copy command (default 5m is too short here)
                                         # known-vulnerable packages in requirements*.txt + leaked secrets.
                                         # --exit-code 0: REPORT only, never fail the job (Exercise 5 changes this idea)

      - name: Build image
        run: docker build -f python-hello/Dockerfile.app -t "$REGISTRY/$IMAGE:${{ github.sha }}" python-hello
                                         # tag = the full commit SHA: every image traces back to one commit

      - name: Scan the image
        run: |
          mkdir -p reports
          trivy image --timeout 20m --severity HIGH,CRITICAL --format json --output reports/trivy-image.json "$REGISTRY/$IMAGE:${{ github.sha }}"
                                         # scan OS + Python packages in the image, save as JSON
          jq '[.Results[]?.Vulnerabilities[]?] | length' reports/trivy-image.json
                                         # print how many HIGH/CRITICAL findings (no exit code: report only)

      - name: Push image to Nexus
        run: |
          echo "${{ secrets.NEXUS_PASSWORD }}" | docker login "$REGISTRY" -u "${{ secrets.NEXUS_USER }}" --password-stdin
          docker push "$REGISTRY/$IMAGE:${{ github.sha }}"
                                         # only reached if every step above succeeded

      - name: Collect reports
        run: cp python-hello/junit.xml python-hello/coverage.xml reports/

      - uses: actions/upload-artifact@v3 # attach reports/ to the run as a downloadable zip
        with:
          name: reports
          path: reports/
```

Things worth noticing (they come back in the review checklist, Step 9):

- `${{ ... }}` is an **expression** Forgejo fills in **before** Bash sees the script.
  `${{ github.sha }}` = the commit being built. `$REGISTRY` (no braces) is a normal environment
  variable that Bash expands.
- `echo "${{ secrets.NEXUS_PASSWORD }}"` pastes the secret into the script text itself. It works
  and is masked in the log, but a password containing `"` or `$` would break the script. The safer
  pattern is to pass it as an environment variable (`env: NEXUS_PASSWORD: ${{ secrets.NEXUS_PASSWORD }}`
  and `printf '%s' "$NEXUS_PASSWORD" | docker login ...`). My Exercise 3 workflows do that.
- `curl ... trivy/main/contrib/install.sh | sh`: runs a script from the **main branch** of someone
  else's repo, as root, on every build. The binary version is pinned (`v0.77.0`), the installer
  isn't. Pin it to the tag (`.../trivy/v0.77.0/contrib/install.sh`) or, better, bake it into an
  image (Day 13).
- A pinned version can **disappear**: that's what happened to the course's `v0.58.1`. Downloading a
  tool from the internet on every run means every run depends on that download still existing.
  Baking it into an image (Day 13) or mirroring it in Nexus protects you.
- `actions/upload-artifact@v3`: the course pins v3. Artifact actions v4 use a newer protocol that
  only recent Forgejo versions implement, so don't blindly "upgrade" to `@v4` from a GitHub example;
  if you do, check that the upload step really works on your Forgejo.
- Run steps use `bash -e` by default: the first failing command fails the step, the step fails the
  job, and the later steps are **skipped** (unless they say `if: always()`).

## Step 3. Give the pipeline its Nexus secrets

In the UI: <http://forgejo.localhost:8080/labadmin/hello-apps/settings/actions/secrets> →
**Add secret** twice:

| Name | Value |
|---|---|
| `NEXUS_USER` | `admin` (or a dedicated CI user, better) |
| `NEXUS_PASSWORD` | the Nexus password from Day 10 |

Or with the API (not run by me; the endpoint is Forgejo's `PUT /repos/{owner}/{repo}/actions/secrets/{name}`):

```powershell
$NX_PW = [Net.NetworkCredential]::new('', (Read-Host "Nexus admin password" -AsSecureString)).Password
foreach ($s in @{ NEXUS_USER = 'admin'; NEXUS_PASSWORD = $NX_PW }.GetEnumerator()) {
  $body = @{ data = $s.Value } | ConvertTo-Json            # {"data": "..."} built by PowerShell
  Invoke-RestMethod -Method Put "$FJ/repos/labadmin/hello-apps/actions/secrets/$($s.Key)" `
    -Headers $FJ_H -ContentType application/json -Body $body
  "set $($s.Key)"
}
```

| Piece | Meaning |
|---|---|
| `@{ A = 1; B = 2 }.GetEnumerator()` | walk through a hashtable's name/value pairs (`$s.Key`, `$s.Value`) |
| `@{ data = $s.Value } \| ConvertTo-Json` | build the JSON body as an object: no quote-stripping problems (rule 5) |
| `-Method Put` | create or replace the secret; no output on success |

You can't read a secret back, through the UI or the API. That's by design.

## Step 4. Push and watch the run

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
git add .gitignore python-hello .forgejo\workflows\python-ci.yaml
git commit -m "Add Python CI: test, scan, build and push"
git push forgejo main
```

(Three separate lines instead of the lesson's `git add ... && git commit ... && git push`: rule 2.
If one fails, don't run the next.)

The push matches both workflows: `hello.yaml` (`on: [push]`, from Day 10) and `python-ci.yaml`
(files under `python-hello/` changed). The runner has `capacity: 1`, so one waits for the other.

Watch it at <http://forgejo.localhost:8080/labadmin/hello-apps/actions>, or:

```powershell
(Invoke-RestMethod "$FJ/repos/labadmin/hello-apps/actions/tasks" -Headers $FJ_H).workflow_runs |
  ForEach-Object { "run {0}  {1,-10} {2,-9} {3}" -f $_.run_number, $_.name, $_.status, $_.head_sha.Substring(0,7) }
#  expected (not run): one line per job, e.g. "run 4  build      running   3f2a9c1"
```

`"{0} {1,-10}" -f a, b` fills numbered slots; `,-10` pads to 10 characters (left-aligned). A run
still **waiting** for the runner isn't in this list (Day 10 Step 6): use the web page.

The lesson's output (per-step times on its machine; the first run on yours will be slower because
the runner also pulls `node:20-bookworm` and the job installs everything):

```
python-ci / build
  ✓ Set up job                              12s
  ✓ Install tools (slow, repeated on every run)   58s
  ✓ Unit tests and coverage                 31s
  ✓ Scan the source tree                    19s
  ✓ Build image                             44s
  ✓ Scan the image                          27s
  ✓ Push image to Nexus                      6s
  ✓ Collect reports                          1s
  ✓ upload-artifact                          2s
```

Read it like a profiler: **tool installation and downloads** (apt, Trivy, Trivy's vulnerability
database, pip, the base image) are most of the time, and none of it is your code. That's the
problem Days 12 and 13 solve.

## Step 5. What the run produced

**1. The log.** Click the run, then each step. In the "Scan the image" step the last line is the
number of HIGH/CRITICAL findings; in "Unit tests and coverage" the coverage table.

**2. The artifact.** On the run page, **Artifacts → reports** downloads a zip with `junit.xml`,
`coverage.xml` and `trivy-image.json`. Inspect the scan without jq quote problems:

```powershell
Expand-Archive $HOME\Downloads\reports.zip $env:TEMP\reports -Force
$scan = Get-Content -Raw $env:TEMP\reports\trivy-image.json | ConvertFrom-Json
$vulns = @($scan.Results | ForEach-Object { $_.Vulnerabilities } | Where-Object { $_ })
$vulns.Count                                              # = the number the jq line printed
$vulns | Group-Object Severity | Select-Object Name, Count
$vulns | Where-Object Severity -eq CRITICAL | Select-Object PkgName, InstalledVersion, FixedVersion, VulnerabilityID
```

| Piece | Meaning |
|---|---|
| `Expand-Archive ZIP DEST -Force` | unzip (Bash: `unzip`) |
| `Get-Content -Raw F \| ConvertFrom-Json` | read the whole file as one string and turn the JSON into objects (instead of `jq`) |
| `ForEach-Object { $_.Vulnerabilities } \| Where-Object { $_ }` | flatten every result's vulnerability list into one list, dropping empty ones: the PowerShell version of jq's `[.Results[]?.Vulnerabilities[]?]` |
| `Group-Object Severity` | count per severity |

**3. The image in Nexus**, tagged with the commit SHA:

```powershell
$NX = 'http://localhost:30081/service/rest/v1'
$NX_AUTH = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:$NX_PW")) }
(Invoke-RestMethod "$NX/components?repository=docker-hosted" -Headers $NX_AUTH).items | Format-Table name, version
#  expected (not run):
#  name          version
#  ----          -------
#  hello-py-app  3f2a9c1d4e...        ← the full commit SHA
```

## Step 6. Deploy the CI-built image with kubectl

File: `day-11-first-ci-and-kubectl/ci/hello-py-ci.yaml`, three objects:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata: {name: hello-py-ci, namespace: apps, labels: {app: hello-py-ci}}
spec:
  replicas: 2
  selector: {matchLabels: {app: hello-py-ci}}         # which pods belong to this Deployment
  template:
    metadata: {labels: {app: hello-py-ci}}
    spec:
      containers:
        - name: hello-py                              # the CONTAINER name: `set image` uses it
          image: localhost:30500/hello-py-app:REPLACE_ME   # placeholder tag, replaced in a moment
          ports: [{containerPort: 8080}]
          readinessProbe: {httpGet: {path: /healthz, port: 8080}, periodSeconds: 5}
                                                      # no traffic until /healthz answers
---
apiVersion: v1
kind: Service                                         # stable name hello-py-ci.apps → the pods' 8080
metadata: {name: hello-py-ci, namespace: apps}
spec:
  selector: {app: hello-py-ci}
  ports: [{name: http, port: 80, targetPort: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress                                         # outside name, through Traefik (Day 7)
metadata: {name: hello-py-ci, namespace: apps}
spec:
  ingressClassName: traefik
  rules:
    - host: hello-py-ci.localhost                     # http://hello-py-ci.localhost:8080
      http:
        paths:
          - path: /
            pathType: Prefix
            backend: {service: {name: hello-py-ci, port: {number: 80}}}
```

Why `localhost:30500` and not the inside name? The image is pulled by **containerd on the kind
node**, not by a pod. On the node, `localhost:30500` is the Nexus NodePort, and containerd allows
plain HTTP for `localhost` registries. The node can't use the cluster DNS name
`nexus.platform.svc.cluster.local`.

**Nexus refuses anonymous pulls** (`nexus-repos.ps1` created `docker-hosted` with
`forceBasicAuth = true`), so the node needs credentials: a **pull secret**. (The lesson may handle
this differently; if your pods show `ErrImagePull ... 401 Unauthorized`, this is the fix.)

```powershell
if (-not $NX_PW) {                   # set in Step 3; a new window doesn't have it: ask again
  $NX_PW = [Net.NetworkCredential]::new('', (Read-Host "Nexus admin password" -AsSecureString)).Password
}
kubectl -n apps create secret docker-registry nexus-pull `
  --docker-server=localhost:30500 --docker-username=admin --docker-password=$NX_PW
kubectl -n apps get secret nexus-pull           # must exist before the deploy below
```

> Check that the last command lists `nexus-pull`. Without it, the deploy below can't pull. The pods
> show `ImagePullBackOff`, `kubectl get events` says `FailedToRetrieveImagePullSecret ... (nexus-pull)`
> and `no basic auth credentials`, and `rollout status` ends with `exceeded its progress deadline`.

Now deploy. `$SHA` must be the commit whose pipeline pushed the image:

```powershell
cd C:\Workspace\aiops-training
$SHA = git -C heyjobs-labs\hello-labs rev-parse HEAD        # full 40-character SHA = ${{ github.sha }}
kubectl apply -f day-11-first-ci-and-kubectl\ci\hello-py-ci.yaml
@'
spec:
  template:
    spec:
      imagePullSecrets:
        - name: nexus-pull
'@ | Set-Content -Encoding ascii $env:TEMP\pull-secret-patch.yaml
kubectl -n apps patch deploy hello-py-ci --type merge --patch-file $env:TEMP\pull-secret-patch.yaml
kubectl -n apps set image deploy/hello-py-ci "hello-py=localhost:30500/hello-py-app:$SHA"
kubectl -n apps rollout status deploy/hello-py-ci
curl.exe -s http://hello-py-ci.localhost:8080/hello; ""
kubectl -n apps get deploy hello-py-ci -o jsonpath='{.spec.template.spec.containers[0].image}'; ""
```

| Line | What it does |
|---|---|
| `$SHA = git -C DIR rev-parse HEAD` | the commit ID of the repo in `DIR` (`-C` = "run as if in DIR") |
| `kubectl apply -f FILE` | create the three objects. The pods start with tag `REPLACE_ME`, which doesn't exist: they sit in `ErrImagePull` for a moment. Harmless |
| `@' ... '@ \| Set-Content ...` + `kubectl patch --type merge --patch-file` | add `imagePullSecrets` to the pod template. A **file** in YAML, because `-p '{"spec":...}'` would lose its quotes in PowerShell 5.1 (rule 5) |
| `kubectl set image deploy/D CONTAINER=IMAGE` | change one container's image: an imperative PATCH. In quotes so PowerShell inserts `$SHA` |
| `rollout status` | wait until the new pods are ready |
| `curl.exe -s URL; ""` | call the app; `""` prints an empty line (the lesson's `; echo`) |
| `-o jsonpath='{...}'` | print one field of the object. Single quotes: PowerShell passes `{}` and `[0]` through unchanged |

I verified the patch file with a **server-side dry run** against the existing `hello-py`
Deployment (it changes nothing):

```powershell
kubectl -n apps patch deploy hello-py --type merge --patch-file $env:TEMP\pull-secret-patch.yaml `
  --dry-run=server -o jsonpath='{.spec.template.spec.imagePullSecrets}'
#  [{"name":"nexus-pull"}]                                  ← real output, 2026-12-11
```

(and that the inline form fails: `kubectl patch ... -p '{spec: {template: ...}}'` gave
`Error from server (BadRequest): invalid JSON patch`.)

The lesson's output for the deploy:

```
deployment "hello-py-ci" successfully rolled out
{"message":"Hello, world!","pod":"hello-py-ci-...","served_by":"python"}
localhost:30500/hello-py-app:3f2a9c1d4e...
```

The same commands against my Day 7 `hello-py` (real output, so you know the shape):

```powershell
curl.exe -s http://hello-py.localhost:8080/hello; ""
#  {"message":"Hello, world!","pod":"hello-py-765d6b84bf-lzqsc","served_by":"python"}
kubectl -n apps get deploy hello-py -o jsonpath='{.spec.template.spec.containers[0].image}'; ""
#  hello-py-app:1.1
```

**Why deploy by SHA, not `:latest`:** the jsonpath line proves exactly which commit runs. With
`latest` you can't tell, and two nodes may even run different images.

## Step 7. Imperative versus declarative

Make a changed copy of the manifest (3 replicas):

```powershell
(Get-Content day-11-first-ci-and-kubectl\ci\hello-py-ci.yaml) -replace 'replicas: 2', 'replicas: 3' |
  Set-Content $env:TEMP\hello-py-ci.yaml
Select-String -Path $env:TEMP\hello-py-ci.yaml -Pattern 'replicas'
#  C:\Users\...\Temp\hello-py-ci.yaml:6:  replicas: 3          ← real output
```

`(Get-Content F)` reads the file as lines; `-replace 'a', 'b'` changes every match (Bash: `sed
's/a/b/'`); `Set-Content` writes the result. `Select-String` = `grep`.

**1. `create` is not idempotent:**

```powershell
kubectl create -f $env:TEMP\hello-py-ci.yaml 2>&1 | ForEach-Object { "$_" } | Select-Object -First 3
#  expected (not run):
#  Error from server (AlreadyExists): error when creating "...hello-py-ci.yaml": deployments.apps "hello-py-ci" already exists
#  Error from server (AlreadyExists): error when creating "...": services "hello-py-ci" already exists
#  Error from server (AlreadyExists): error when creating "...": ingresses.networking.k8s.io "hello-py-ci" already exists
```

`create` = POST = "make a new one". It refuses if the name exists. (`2>&1 | ForEach-Object { "$_" }`
turns kubectl's error lines into plain text in PowerShell 5.1; rule 8.)

**2. `diff` shows what `apply` would change, without changing it:**

```powershell
kubectl diff -f $env:TEMP\hello-py-ci.yaml
```

Expected after Step 6 (not run), and **this is the interesting part**:

```diff
-  replicas: 2
+  replicas: 3
...
-        image: localhost:30500/hello-py-app:3f2a9c1d4e...
+        image: localhost:30500/hello-py-app:REPLACE_ME
```

The file still says `REPLACE_ME`; the live object has the SHA from `set image`. `apply` would put
`REPLACE_ME` back and break the rollout. That's **drift**: an imperative change the file doesn't
know about. Fix the copy too, then the diff is only the replicas:

```powershell
(Get-Content $env:TEMP\hello-py-ci.yaml) -replace 'REPLACE_ME', $SHA | Set-Content $env:TEMP\hello-py-ci.yaml
kubectl diff -f $env:TEMP\hello-py-ci.yaml
```

What `kubectl diff` really printed for me (2026-12-11; `hello-py-ci` didn't exist in my cluster,
so it shows the whole Deployment as new, `+` lines only):

```
diff -u -N C:\Users\...\Temp\LIVE-628687690/apps.v1.Deployment.apps.hello-py-ci C:\Users\...\Temp\MERGED-1637363331/apps.v1.Deployment.apps.hello-py-ci
--- C:\Users\...\LIVE-628687690/apps.v1.Deployment.apps.hello-py-ci	2026-12-11 00:21:42 -0800
+++ C:\Users\...\MERGED-1637363331/apps.v1.Deployment.apps.hello-py-ci	2026-12-11 00:21:43 -0800
@@ -0,0 +1,52 @@
+apiVersion: apps/v1
+kind: Deployment
...
+  replicas: 3
```

- `kubectl diff` asks the API server for a **server-side dry run** of the apply, writes "live" and
  "merged" into two temp folders and runs an external `diff` program on them.
- **Exit code 1 means "there are differences"**, not an error (`$LASTEXITCODE` was 1, so `$?` is
  `False` in PowerShell). 0 = no differences, >1 = a real error.
- On Windows it needs a `diff.exe` on PATH. Mine came from `C:\RubyDevKitx64\bin`; Git for Windows
  has one in `C:\Program Files\Git\usr\bin` (not on PATH by default). Without one you get
  `executable file not found in %PATH%`. PowerShell's own `diff` is an alias for `Compare-Object`,
  which kubectl can't use. Fix: `$env:PATH += ';C:\Program Files\Git\usr\bin'` for this window.

**3. `apply --dry-run=server` validates against the real API server:**

```powershell
kubectl apply --dry-run=server -f $env:TEMP\hello-py-ci.yaml
#  deployment.apps/hello-py-ci created (server dry run)      ← real output (mine didn't exist yet;
#  service/hello-py-ci created (server dry run)                 after Step 6 yours says "configured")
#  ingress.networking.k8s.io/hello-py-ci created (server dry run)
```

Server-side dry run goes through everything (authentication, schema validation, admission
webhooks) except saving. `--dry-run=client` only checks the YAML locally.

**4. Apply for real, then read what apply remembers:**

```powershell
kubectl apply -f $env:TEMP\hello-py-ci.yaml
#  deployment.apps/hello-py-ci configured                    (expected, not run)
$last = kubectl -n apps get deploy hello-py-ci -o jsonpath='{.metadata.annotations.kubectl\.kubernetes\.io/last-applied-configuration}'
($last | ConvertFrom-Json).spec.replicas
#  3
```

- `kubectl\.kubernetes\.io/last-applied-configuration`: the dots inside the annotation name are
  escaped with `\.`, otherwise jsonpath reads them as "go one level deeper". In single quotes
  PowerShell leaves the backslashes alone.
- The annotation is the **whole file as JSON**. `ConvertFrom-Json` replaces the lesson's
  `| jq -r '.spec.replicas'` (that jq filter has no `"`, so `| jq -r '.spec.replicas'` works in
  PowerShell too; I checked both on `hello-py`: both printed `1`).
- Next `apply` compares: last-applied (what the file said before) ↔ the new file ↔ the live object,
  and patches only the difference. Fields you never put in the file (e.g. `status`, defaults) are
  left alone.

Now the pull-secret patch from Step 6 isn't in the file either, but `apply` keeps it: apply only
removes fields that were in the **last-applied** file and are gone from the new one. The image
**was** in the file, which is why it gets reset.

## Step 8. Look inside kubectl

`-v` sets kubectl's log level: `-v=6` prints each request's method, URL and status; `-v=8` adds
headers and (truncated) bodies; `-v=9` prints everything, as `curl` commands.

To watch a **delete** and a **scale** without changing anything, add `--dry-run=server`: kubectl
sends the same request with "dry run" switched on, and the server doesn't persist it. Real output
(2026-12-11, against my Day 7 `hello-py`; the homework uses `hello-py-ci`, the shape is the same):

```powershell
$pod = kubectl -n apps get pods -l app=hello-py -o jsonpath='{.items[0].metadata.name}'
kubectl -n apps delete pod $pod --dry-run=server -v=8 2>&1 | ForEach-Object { "$_" } |
  Select-String 'Request Body|"Request"|"Response"' -Context 0,1
```

```
I1211 00:20:25.455750 helper.go:202] "Request Body" body=<
	{"propagationPolicy":"Background","dryRun":["All"]}
I1211 00:20:25.455750 round_trippers.go:527] "Request" verb="DELETE" url="https://127.0.0.1:59789/api/v1/namespaces/apps/pods/hello-py-765d6b84bf-lzqsc" headers=<
	Accept: application/json
I1211 00:20:27.125726 round_trippers.go:632] "Response" status="200 OK" headers=<
pod "hello-py-765d6b84bf-lzqsc" deleted from apps namespace (server dry run)
```

```powershell
kubectl -n apps scale deploy hello-py --replicas=1 --dry-run=server -v=8 2>&1 | ForEach-Object { "$_" } |
  Select-String 'Request Body|"Request"|"Response"|Content-Type' 
```

```
"Request Body" body=""
"Request" verb="GET" url="https://127.0.0.1:59789/apis/apps/v1/namespaces/apps/deployments/hello-py"
"Response" status="200 OK"
"Request Body" body="{\"spec\":{\"replicas\":1}}"
"Request" verb="PATCH" url="https://127.0.0.1:59789/apis/apps/v1/namespaces/apps/deployments/hello-py/scale?dryRun=All"
	Content-Type: application/merge-patch+json
"Response" status="200 OK"
deployment.apps/hello-py scaled (server dry run)
```

| Piece | Meaning |
|---|---|
| `-l app=hello-py -o jsonpath='{.items[0].metadata.name}'` | the name of the first pod with that label |
| `2>&1` | kubectl writes its log to **stderr**; merge it into the pipe |
| `ForEach-Object { "$_" }` | turn PowerShell 5.1's error records back into plain lines |
| `Select-String 'A\|B' -Context 0,1` | keep matching lines plus one line after each (Bash: `grep -A1 -E 'A\|B'`) |

What you just learned:

- **delete pod** = `DELETE /api/v1/namespaces/apps/pods/NAME`. Pods are in the **core** API group,
  so the path starts with `/api/v1`. The body carries options (`propagationPolicy`; `dryRun` only
  because of the flag). Without `--dry-run`, kubectl then **waits** for the pod to go away
  (`--wait=true` is the default): you'll see an extra `GET .../pods?fieldSelector=metadata.name%3DNAME&watch=true`.
- **scale** = a `GET` of the Deployment (kubectl checks it exists), then
  `PATCH /apis/apps/v1/namespaces/apps/deployments/NAME/scale` with the body `{"spec":{"replicas":1}}`
  as a **JSON merge patch**. Deployments are in the `apps` group: `/apis/apps/v1`. `/scale` is a
  **subresource**: RBAC can allow "scale" without allowing "edit the whole Deployment", and the
  Horizontal Pod Autoscaler uses the same endpoint.
- `127.0.0.1:59789` is the API server as seen from your laptop (kind publishes it on a random port;
  see `kubectl config view --minify`).

Try `-v=6` for a one-line-per-request summary, and `-v=9` to get a `curl` command you could replay.

## Step 9. Review a workflow someone else wrote

Homework Exercise 1 asks you to let Claude Code write a workflow for the Go app and review it. The
lesson's own checklist isn't in the course repo; this is mine, built from what this day showed.
Go through it line by line for any workflow, generated or not:

| # | Check | Why / what to look for |
|---|---|---|
| 1 | **Runs where you think** | `runs-on` is a label your runner has (`docker`), not GitHub's `ubuntu-latest` defaults you didn't check. A wrong label waits forever (Day 10 Step 6) |
| 2 | **Triggers** | `on:` and `paths:` match the folder; no `pull_request_target` or `workflow_run` you don't understand |
| 3 | **Versions pinned** | tool versions, base images, and actions (`@v4`, better a commit SHA); no `curl ... /main/... \| sh` |
| 4 | **Secrets handled safely** | only via `secrets.*`, passed in `env:`, never `echo`ed, never in `run:` text, never in artifacts |
| 5 | **Fails when it should** | tests and scans make the job fail (`--exit-code 1` on what you consider blocking); no `\|\| true` hiding errors; push last |
| 6 | **Image tag traceable** | tag = commit SHA (`github.sha`), never only `latest` |
| 7 | **Works on this platform** | `DOCKER_HOST` for dind, the inside Nexus name, `upload-artifact@v3`, no GitHub-only actions or features |
| 8 | **Reports kept** | test + coverage + scan reports uploaded, with `if: always()` so they exist when the job failed |
| 9 | **Cost/time** | timeout set (`timeout-minutes`), nothing downloaded that could be cached or baked |
| 10 | **You can explain every line** | if not, ask, or delete it |

My answers (with real Go test output) are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).

---

# Part D: Clean up

```powershell
kubectl delete -f day-11-first-ci-and-kubectl\ci\hello-py-ci.yaml       # Deployment, Service, Ingress
kubectl -n apps delete secret nexus-pull
Remove-Item $env:TEMP\hello-py-ci.yaml, $env:TEMP\pull-secret-patch.yaml -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force $env:TEMP\reports -ErrorAction SilentlyContinue
```

Keep the workflow and the secrets in `hello-apps`: Days 12 and 13 build on them. To stop the
pipeline running on every push for now, there's no "disable" switch in the file; disable the
workflow in the Actions page (**⋯ → Disable workflow**) or delete the file and push.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `The term 'SHA=...' is not recognized` | Bash variable syntax | `$SHA = git rev-parse HEAD` |
| `The token '&&' is not a valid statement separator` | Windows PowerShell 5.1 | separate lines, or `A; if ($?) { B }` |
| No `python-ci` run after a push | nothing under `python-hello/` (or the workflow file) changed: the `paths:` filter | change a file in `python-hello/`; an empty commit changes no files (see HOMEWORK Exercise 2) |
| Run stuck in **Waiting** | runner down, or busy with another job (`capacity: 1`) | `kubectl -n platform get pods`; wait for the other job |
| `apt-get` / `curl` step fails with a network error | the job container can't reach the internet, or a mirror is slow | re-run; check Docker Desktop's network |
| `Install tools` fails right after `found version: 0.58.1` (the debug log says `received HTTP status 404`) | that Trivy version was removed from the download server | use `v0.77.0` (Step 2) or the newest tag from the Trivy releases page; commit and push the workflow |
| `Install tools` takes minutes every time | the job container is new on every run | expected today; Days 12–13 |
| Scan step: `FATAL ... context deadline exceeded` (often naming a file such as `.coverage`) and `Provide a higher timeout value` | the 5-minute default ran out, mostly spent downloading the vulnerability DB | `--timeout 20m` on every `trivy fs` / `trivy image` (Step 2); commit and push |
| Trivy step: `failed to download vulnerability DB` / `TOOMANYREQUESTS` | Trivy's DB comes from `ghcr.io`, rate limited | re-run later; Day 13 bakes or mirrors it |
| `Cannot connect to the Docker daemon at tcp://127.0.0.1:2375` | `DOCKER_HOST` missing, or the dind sidecar restarted | keep the `env: DOCKER_HOST`; check `kubectl -n platform logs deploy/forgejo-runner -c dind` |
| Push: `denied` / `403 Forbidden` | Nexus EULA not accepted, or Docker Bearer Token realm off | Part A |
| Push: `unauthorized` | `NEXUS_USER` / `NEXUS_PASSWORD` secret missing or wrong | Step 3 (secrets are per repository) |
| Push: `http: server gave HTTP response to HTTPS client` | dind doesn't know Nexus is plain HTTP | the dind `--insecure-registry=nexus.platform.svc.cluster.local:5000` arg (Day 10 runner.yaml) |
| `upload-artifact`: errors about the artifact API | `@v4` used | use `actions/upload-artifact@v3` on Forgejo |
| Pods `ErrImagePull`, `401 Unauthorized` | Nexus refuses anonymous pulls | the `nexus-pull` secret + patch (Step 6) |
| `rollout status`: `exceeded its progress deadline`; events: `FailedToRetrieveImagePullSecret ... (nexus-pull)`, `no basic auth credentials` | the Deployment names `nexus-pull`, but the secret doesn't exist (e.g. Step 6 run in a new window, where `$NX_PW` from Step 3 is empty) | create it (Step 6), then `kubectl -n apps rollout restart deploy/hello-py-ci` |
| Push step: `login attempt ... failed with status: 403 Forbidden` | Nexus EULA not accepted (`curl.exe -s http://localhost:30500/v2/` says so) | accept it in the Nexus UI (Day 10 Step 7), then re-run the job |
| Pods `ErrImagePull`, `not found` | `$SHA` isn't a commit the pipeline pushed (e.g. a later local commit) | take the SHA from the run page or the Nexus listing |
| Pods `ErrImagePull` for `REPLACE_ME` right after `apply` | the placeholder tag | expected until `set image` |
| `apply` broke a running deployment | the file still had `REPLACE_ME`: apply undid `set image` | `kubectl diff` first; put the SHA in the file (Step 7) |
| `kubectl diff`: `executable file not found in %PATH%` | no `diff.exe` on Windows | `$env:PATH += ';C:\Program Files\Git\usr\bin'` |
| `kubectl diff` makes `$?` False | exit code 1 = "differences found" | normal; check `$LASTEXITCODE` (0 none, 1 diff, >1 error) |
| `kubectl patch -p '{"spec":...}'`: `invalid JSON patch` | PowerShell 5.1 stripped the quotes | `--patch-file` with a YAML file |
| `curl.exe http://hello-py-ci.localhost:8080` → 404 | Ingress not created, or the host name typo | `kubectl -n apps get ingress` |
| `Invoke-RestMethod http://...localhost:8080`: remote name could not be resolved | Windows can't resolve `*.localhost` | `http://127.0.0.1:8080` + `Host` header (A1 rule 4) |
| `-v=8` output is red and mixed in odd order | stderr records in PowerShell 5.1 | `2>&1 \| ForEach-Object { "$_" }` |

---

# Part F: Cheat sheet

```powershell
# the pipeline
$wf = (Get-Content -Raw C:\Workspace\aiops-training\day-11-first-ci-and-kubectl\ci\python-ci.yaml) -replace 'v0\.58\.1', 'v0.77.0' -replace 'trivy (fs|image) ', 'trivy $1 --timeout 20m '
[IO.File]::WriteAllText("$PWD\.forgejo\workflows\python-ci.yaml", $wf)     # v0.58.1 is gone (404); 5m default timeout too short
git add .forgejo python-hello; git commit -m "..."; git push forgejo main      # stop if one fails
git commit --allow-empty -m "re-run"      # NOT enough with a paths: filter; touch a file in python-hello/
(Invoke-RestMethod "$FJ/repos/labadmin/hello-apps/actions/tasks" -Headers $FJ_H).workflow_runs | Format-Table run_number, name, status

# deploy by SHA
$SHA = git -C heyjobs-labs\hello-labs rev-parse HEAD
kubectl apply -f day-11-first-ci-and-kubectl\ci\hello-py-ci.yaml
kubectl -n apps set image deploy/hello-py-ci "hello-py=localhost:30500/hello-py-app:$SHA"
kubectl -n apps rollout status deploy/hello-py-ci
kubectl -n apps get deploy hello-py-ci -o jsonpath='{.spec.template.spec.containers[0].image}'

# declarative
kubectl diff -f FILE                         # exit 1 = differences
kubectl apply --dry-run=server -f FILE       # full validation, nothing saved
kubectl apply -f FILE
kubectl get deploy X -o jsonpath='{.metadata.annotations.kubectl\.kubernetes\.io/last-applied-configuration}' | ConvertFrom-Json
kubectl patch deploy X --type merge --patch-file patch.yaml      # instead of -p '{"json"}'

# inside kubectl
kubectl ... -v=6                             # method + URL + status
kubectl ... -v=8 2>&1 | ForEach-Object { "$_" } | Select-String '"Request"|"Response"'
kubectl delete pod P --dry-run=server -v=8   # see the DELETE without deleting

# PowerShell ↔ Bash
#   (Get-Content f) -replace 'a','b' | Set-Content g   ↔  sed 's/a/b/' f > g
#   ... | Select-Object -First 3   ↔  | head -3          $env:TEMP  ↔  /tmp
#   Get-Content -Raw f | ConvertFrom-Json   ↔  jq
```
