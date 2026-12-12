# LEARNING — CI at scale with a central build.sh (Day 13)

A reference for Day 13: move pipeline logic out of per-repo YAML into **one tested script**
(`tools/build.sh`), bake every tool into **one builder image**, and build images with **BuildKit**
instead of privileged Docker-in-Docker. Companion to `day11/LEARNING.md` (the slow per-repo
pipeline) and `day12/LEARNING.md` (why baking helps). Written for future me. PowerShell 5.1.

---

## 0. The pieces

| Piece | File | Job |
|---|---|---|
| Central script | `tools/build.sh` | detect stack, run `build` / `test` / `secure` (+ `measure`, `deploy`, `docs` later) |
| Builder image | `day-13.../ci/builder/Dockerfile` → `builder:1` | JDK 21, Maven, Python, Node, Go, git, jq, trivy, gitleaks, kubectl, buildctl, opa, build.sh |
| BuildKit daemon | `day-13.../ci/buildkit.yaml` | rootless `buildkitd` in `platform`, TCP 1234, plain-HTTP Nexus allowed |
| Per-repo workflow | `day-13.../ci/central-ci.yaml` (23 lines) | run in `builder:1`, call `build.sh build test secure`, upload `reports/` |

## 1. build.sh in one screen

```
build.sh [steps...] [--java|--gradle|--python|--node|--go|--dotnet] [--dir DIR] [--dry-run]
  no steps        → build test secure
  stack detection → pom.xml > build.gradle(.kts) > requirements.txt/pyproject.toml > go.mod > package.json > *.csproj
  image           → $REGISTRY/$(basename dir):$TAG   (TAG = $TAG | short git SHA | dev)
  image build     → buildctl if $BUILDKIT_HOST and buildctl exist (push if PUSH=true), else docker build
  exit codes      → 0 ok, 1 step failed, 2 usage / no stack      (gap: a missing command gives 127)
```

- `run()` echoes `+ cmd` and executes unless `--dry-run`: dry runs are trustworthy because they use
  the same code path.
- `usage()` = `sed -n '2,9p'` of the file itself: editing the header changes the help text; adding
  lines needs the range changed.
- `secure` = `gitleaks detect` (files **and history**, needs `fetch-depth: 0`) + `trivy fs
  --exit-code 1` → `reports/gitleaks.json`, `reports/trivy-fs.json`.

## 2. Running Bash from PowerShell (the gotchas I hit)

```powershell
function BuildSh { docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash tools/build.sh @args }
BuildSh --dir day-02-docker-basics/python-hello --dry-run build test
BuildSh --dir day-03-kind-kubernetes/k8s; $LASTEXITCODE        # 2
```

- `bash` in PowerShell = WSL, not Git Bash. Always a container.
- `docker run ... bash -c 'echo "x"'` → PowerShell 5.1 strips the `"`. My whole output was `==`.
  Put multi-command checks in a `.sh` file and run the file.
- `.sh` files need LF: `[IO.File]::WriteAllText(p, $s.Replace("`r`n","`n"))`.
- `$?` = True/False; the number is `$LASTEXITCODE`.
- Transcripts: `... 2>&1 | % { "$_" } | Tee-Object -Variable t; $t | Set-Content -Encoding utf8 f.txt`
  (Tee-Object's file is UTF-16 in 5.1).

## 3. The builder image

- Build from a **small context**: the repo root has no `.dockerignore` (≈205 MB `docs\`, ≈52 MB
  `day-02...` venv); copy `tools\build.sh` + `tools\check-docs-touched.sh` to `$env:TEMP\builder-ctx\tools\`.
- Tag immutably (`builder:1`, `builder:2`...), never overwrite a tag jobs use.
- Expected issue: Ubuntu's `golang-go` is 1.22, `go-api` wants 1.23 → install Go from go.dev, or
  `GOTOOLCHAIN=auto`.
- It has no docker CLI on purpose: image builds go to BuildKit.
- Trivy's DB isn't baked: every `secure` still downloads it.

## 4. BuildKit vs DinD

| | DinD | BuildKit (rootless) |
|---|---|---|
| Privileges | privileged container | UID 1000, user namespaces |
| Client | `DOCKER_HOST=tcp://127.0.0.1:2375`, `docker build` | `BUILDKIT_HOST=tcp://buildkitd...:1234`, `buildctl build` |
| Cache | per runner pod, lost on restart | shared by all jobs; can be exported to the registry |
| Blast radius | one runner | everyone (shared service: replicas, limits, alerts) |
| Kind on Docker Desktop | works | rootless "may or may not" (user namespaces) |

Local BuildKit for testing:
`docker network create d13; docker run -d --name buildkitd --network d13 --privileged moby/buildkit:v0.18.2 --addr tcp://0.0.0.0:1234`
then `-e BUILDKIT_HOST=tcp://buildkitd:1234 --network d13` on the builder.

## 5. central-ci.yaml: what it still needs (expected, not run)

- `container.credentials` (Nexus refuses anonymous pulls of `builder:1`).
- a `~/.docker/config.json` for `buildctl`'s push.
- `actions/checkout` with `fetch-depth: 0` for gitleaks history.
- `--dir <app>` if the repo isn't one app at its root (`hello-apps` isn't).

## 6. Results (fill in)

| | Result |
|---|---|
| test-build-sh.sh | 4/4 passed on original and my Rust copy (2026-12-11) ✅ |
| Builder image size | ... GB |
| Builder build time | ... |
| Cold / cached pull on the runner | ... s / ... s |
| python.txt / java.txt / go.txt exit codes | ... / ... / ... |
| buildkitd rootless on kind | worked? ... (error if not: ...) |

What broke for me and how I fixed it:

- PowerShell mangled `bash -c '... "..."'` → script file. (2026-12-11)
- ...
