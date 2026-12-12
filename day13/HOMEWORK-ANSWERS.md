# Day 13 homework: answers, in detail

Assignments: `day-13-ci-at-scale-build-sh/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All commands are Windows PowerShell 5.1, run from
`C:\Workspace\aiops-training` unless they `cd`.

**Status (2026-12-11):** Exercises 2 and 3 were run for real (in a `python:3.12-slim` container):
the outputs below are captured. Exercises 1 and 4 need the builder image, which I couldn't build
(the build was stopped when the machine ran out of memory) and Nexus (scaled to 0, EULA not
accepted): commands and expected results only. Exercise 5 is an essay: model answer.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Run build.sh on three apps | `python.txt`, `java.txt`, `go.txt` | ❌ yours to capture (commands below) |
| 2 | Add a stack | modified `build.sh` | ✅ [`build.sh`](build.sh) (Rust), dry runs verified |
| 3 | Exit codes | `test-build-sh.sh` | ✅ [`test-build-sh.sh`](test-build-sh.sh), 4/4 passed |
| 4 | Builder image in Nexus | size + cold/cached pull times | ❌ needs Nexus + the image |
| 5 | DinD versus BuildKit | half a page | ✅ model answer below |

---

## Exercise 1: Run `build.sh` on your three apps

> Run `build.sh build test` for Python, Java, and Go (using Docker only where tools are missing).
> Save the three transcripts.

### Solution

`build.sh` is Bash, so in PowerShell "Docker where tools are missing" means: always a container
(you have local Python, Go and Node, but no Bash to run the script with, and a too-old Maven). Use
the builder image, which has all toolchains, plus a local BuildKit daemon for the image builds
(TUTORIAL Steps 4–5):

```powershell
docker network create d13
docker run -d --name buildkitd --network d13 --privileged moby/buildkit:v0.18.2 --addr tcp://0.0.0.0:1234

$C = "$env:TEMP\day13"
New-Item -ItemType Directory -Force $C | Out-Null
Copy-Item -Recurse day-02-docker-basics\python-hello "$C\python-hello"
Remove-Item -Recurse -Force "$C\python-hello\.venv" -ErrorAction SilentlyContinue
Copy-Item -Recurse day-04-data-services-and-appwrite\java-app "$C\java-app"
Remove-Item -Recurse -Force "$C\java-app\target" -ErrorAction SilentlyContinue
Copy-Item -Recurse day-07-traefik-ingress\go-api "$C\go-api"

$OUT = 'C:\Workspace\aiops-training\heyjobs-labs\day13'
foreach ($app in @{ python = 'python-hello'; java = 'java-app'; go = 'go-api' }.GetEnumerator()) {
  docker run --rm --network d13 -e BUILDKIT_HOST=tcp://buildkitd:1234 -e TAG=local `
    -v "${C}:/work" -v maven-repo:/root/.m2 -w /work localhost:30500/builder:1 `
    build.sh --dir $app.Value build test 2>&1 | ForEach-Object { "$_" } | Tee-Object -Variable t
  $t + "exit code: $LASTEXITCODE" | Set-Content -Encoding utf8 "$OUT\$($app.Key).txt"
}
```

| Piece | Meaning |
|---|---|
| `@{ python = 'python-hello'; ... }.GetEnumerator()` | loop over name → folder pairs; `$app.Key` names the transcript, `$app.Value` is the folder |
| `2>&1 \| ForEach-Object { "$_" }` | include stderr (Maven/pip warnings, build.sh errors) as plain text |
| `Tee-Object -Variable t` | show the output **and** keep it in `$t` |
| `$t + "exit code: ..." \| Set-Content -Encoding utf8` | write the transcript as UTF-8 (Tee-Object's own file output is UTF-16 in 5.1) |

### What to expect (not run)

| App | Should show | Likely surprise |
|---|---|---|
| python | venv + pip install, `buildctl build ... Dockerfile.app`, pytest `13 passed`, coverage ~51 %, `reports/junit.xml` + `coverage.xml`, exit 0 | first run slow (pip + base image into BuildKit) |
| java | `mvn -B -DskipTests package`, `buildctl build` (the Dockerfile runs Maven **again** inside), `mvn -B test` (9 tests), copies of `surefire` + `jacoco.xml`, exit 0 | Ubuntu's Maven 3.8 in the builder; double Maven build |
| go | `go build ./...`, `buildctl build`, `go test -cover ...` `coverage: 67.9%` | **Go 1.22 in the builder vs `go 1.23` in go.mod**: probably `go: go.mod requires go >= 1.23` → rerun with `-e GOTOOLCHAIN=auto`, and write down that the builder needs a newer Go (TUTORIAL Step 4) |

If a run fails, the transcript is still the deliverable: the exit code line tells you whether it
was a step failure (1), a usage problem (2), or a missing command (127, e.g. `docker` when
`BUILDKIT_HOST` isn't set).

Clean up: `docker rm -f buildkitd; docker network rm d13; Remove-Item -Recurse -Force $env:TEMP\day13`.

---

## Exercise 2: Add a stack

> Teach `build.sh` about a new stack: detect `Cargo.toml` (Rust) or `composer.json` (PHP) and add
> build/test commands. Update `usage` text. Keep the other stacks working.

### Solution

My copy is [`build.sh`](build.sh) in this folder (the course's `tools/build.sh` stays untouched).
The whole change, 6 lines:

```diff
-#   build.sh [...] [--java|--gradle|--python|--node|--go|--dotnet] [--dir DIR] [--dry-run]
+#   build.sh [...] [--java|--gradle|--python|--node|--go|--rust|--dotnet] [--dir DIR] [--dry-run]
     --go) STACK="go" ;;
+    --rust) STACK="rust" ;;
   elif [ -f go.mod ]; then echo go
+  elif [ -f Cargo.toml ]; then echo rust
   elif [ -f package.json ]; then echo node
-... go.mod, package.json, *.csproj)"
+... go.mod, Cargo.toml, package.json, *.csproj)"
     go)   run go build ./... ;;
+    rust) run cargo build --release --locked ;;
     go)          run go test -cover -coverprofile="$REPORT_DIR/cover.out" ./... ;;
+    rust)        run cargo test --locked ;;
```

(See it yourself: `git diff --no-index tools/build.sh heyjobs-labs/day13/build.sh`.)

Decisions:

- **Detection order:** after `go.mod`, **before `package.json`**: a Rust project often has a
  `package.json` for a web frontend or wasm tooling, and should still count as Rust.
- **`--locked`**: fail if `Cargo.lock` doesn't match `Cargo.toml`, the Rust version of `npm ci`
  (Day 12). An application must commit its `Cargo.lock`.
- **Usage text:** `usage()` prints **lines 2–9 of the file** (`sed -n '2,9p'`). I changed line 4 in
  place; adding a new line to the header would push the exit-code line out of the help text unless
  you also change `2,9p`. A neat trap.
- The image build needs nothing new: any `Dockerfile` is built the same way.
- The builder image has no `cargo`: add `cargo` (Ubuntu's apt package) or `rustup` to the builder
  Dockerfile before real Rust repos use it. (PHP would be the same pattern: `composer.json` →
  `composer install --no-interaction` / `vendor/bin/phpunit`, and `php-cli` + `composer` in the builder.)

### Proof (real output, 2026-12-11)

A minimal Rust project (just a `Cargo.toml`), original script vs my copy:

```
== rust original
build.sh: could not detect the stack in /tmp/r (looked for pom.xml, build.gradle, requirements.txt, pyproject.toml, go.mod, package.json, *.csproj)
exit 2
== rust modified
build.sh: stack=rust steps=build test dir=/tmp/r image=localhost:30500/r:dev dry-run=1

==> build (rust)
+ cargo build --release --locked

==> test (rust)
+ cargo test --locked

==> done: build test succeeded
exit 0
```

`--help` of my copy shows `--rust` and still ends with the exit-code line, and `test-build-sh.sh`
passed 4/4 against it, including its python dry run (Exercise 3). I ran the four app dry runs
(TUTORIAL Step 3) only with the original; repeat them with the copy to finish the "keep the other
stacks working" part:
`foreach ($d in 'day-02-docker-basics/python-hello','day-04-data-services-and-appwrite/java-app','day-07-traefik-ingress/go-api','day-12-understanding-dependencies/deps/node-hello') { docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash heyjobs-labs/day13/build.sh --dir $d --dry-run build test | Select-Object -First 1 }`
(the diff only adds lines to `case` branches no other stack reaches, so the output should be identical). How I ran it: the checks are in a small
`.sh` file run in a container (`docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash FILE`),
because a `bash -c '...'` one-liner with `"` inside gets mangled by PowerShell 5.1.

---

## Exercise 3: Exit codes

> Write a tiny test script (`test-build-sh.sh`) that asserts: unknown flag exits 2, undetectable
> stack exits 2, `--help` exits 0, a dry run exits 0. Run it.

### Solution

[`test-build-sh.sh`](test-build-sh.sh) in this folder. The core is one helper:

```bash
expect() {                                  # expect CODE "description" ARGS...
  local want="$1" desc="$2"; shift 2
  bash "$BUILD_SH" "$@" > "$tmp/out.txt" 2>&1
  local got=$?
  if [ "$got" -eq "$want" ]; then echo "PASS  $desc (exit $got)"; pass=$((pass + 1))
  else echo "FAIL  $desc: expected exit $want, got $got. Output:"; sed 's/^/      /' "$tmp/out.txt"; fail=$((fail + 1)); fi
}
expect 2 "unknown flag"         --no-such-flag
expect 2 "undetectable stack"   --dir "$tmp/empty" build
expect 0 "--help"               --help
expect 0 "dry run"              --dir "$tmp/py" --dry-run build test
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]                           # the script's own exit code: 0 only if all passed
```

- `set -u` but **not** `set -e`: the script must survive build.sh's non-zero exits to compare them.
- It builds its own fixtures in a `mktemp -d` folder (an empty dir, and a dir with a one-line
  `requirements.txt`) and deletes them on exit (`trap ... EXIT`), so it doesn't depend on the
  course folders.
- On a failure it prints build.sh's output, indented: a failing test should say why.
- Its own exit code (0/1) makes it usable as a CI step.

Run it (the path to the build.sh under test is the argument):

```powershell
docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash heyjobs-labs/day13/test-build-sh.sh tools/build.sh
"exit code: $LASTEXITCODE"
docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash heyjobs-labs/day13/test-build-sh.sh heyjobs-labs/day13/build.sh
```

### Proof (real output, 2026-12-11, both scripts)

```
PASS  unknown flag (exit 2)
PASS  undetectable stack (exit 2)
PASS  --help (exit 0)
PASS  dry run (exit 0)
4 passed, 0 failed
exit 0
```

### Things to notice

- The contract has a gap: a missing tool gives **127** (`command not found`), not 1, because
  `set -e` exits with the failing command's code. A fifth test (`expect 1 ...` on a real failing
  step) would catch that; fixing it means wrapping steps (`step_$s || exit 1`).
- The file must have LF line endings (it does; written with `.Replace("`r`n","`n")`).
- Put this test into the CI of the repo that owns `build.sh`: every change to the central script
  affects 1,000 repos.

---

## Exercise 4: Builder image in Nexus

> Build, push, and pull the builder image through Nexus and write down its size and the time of a
> cold pull versus a cached pull on the runner.

### Solution

Build and push (TUTORIAL Step 4), then measure the pulls **in the runner's dind**, which is where
the CI jobs pull it:

```powershell
docker image inspect localhost:30500/builder:1 --format '{{.Size}}'      # bytes, uncompressed
docker images localhost:30500/builder                                    # the same, human-readable
$NX_PW | docker login localhost:30500 -u admin --password-stdin
docker push localhost:30500/builder:1

$R = 'nexus.platform.svc.cluster.local:5000/builder:1'                   # the inside name the runner uses
$NX_PW | kubectl -n platform exec -i deploy/forgejo-runner -c dind -- docker login nexus.platform.svc.cluster.local:5000 -u admin --password-stdin
kubectl -n platform exec deploy/forgejo-runner -c dind -- docker rmi $R          # make sure it's cold (error if absent: fine)
(Measure-Command { kubectl -n platform exec deploy/forgejo-runner -c dind -- docker pull $R | Out-Host }).TotalSeconds   # cold
(Measure-Command { kubectl -n platform exec deploy/forgejo-runner -c dind -- docker pull $R | Out-Host }).TotalSeconds   # cached
kubectl -n platform exec deploy/forgejo-runner -c dind -- docker images $R
```

| Piece | Meaning |
|---|---|
| `kubectl exec -i ... -c dind -- docker login ... --password-stdin` | log the dind daemon in to Nexus; `-i` connects your pipe (the password) to the command's stdin |
| `docker rmi $R` | delete the local copy so the next pull is cold |
| `Measure-Command { ... }` | time each pull |

Record in `builder.md`:

| | Value |
|---|---|
| Image size (local, uncompressed) | ... GB |
| Size in Nexus (compressed layers) | ... (Nexus UI → Browse → docker-hosted, or the components API) |
| Cold pull on the runner | ... s |
| Cached pull on the runner | ... s (`Image is up to date`) |

### What to expect (not run)

- A **multi-GB** image (JDK + Maven + Python + Node + Go + five tool binaries).
- Cold pull: tens of seconds to minutes (download + decompress, the latter dominates locally).
- Cached pull: about a second: Docker only compares the manifest digest.
- The catch: the runner's dind uses `emptyDir`, so **every runner restart = a cold pull** (Day 10
  measured the same effect for `node:20-bookworm`). At scale: pre-pull the builder on runner nodes,
  keep runner image caches on persistent disks, keep the builder small (split per language), and
  never change the tag's content (new tools = `builder:2`).

---

## Exercise 5: DinD versus BuildKit

> Write a half-page comparing DinD and BuildKit for a company with 1,000 repos: security, cache
> sharing, cost, failure modes, operations.

### Model answer

**Security.** DinD runs a full Docker daemon in a **privileged** container: anyone who can push a
workflow can, with little effort, become root on the node and read other jobs' secrets. With
1,000 repos that's 1,000 teams' worth of people with that power. Rootless BuildKit builds as an
unprivileged user in a user namespace, has no Docker API (no `docker run --privileged` for a job
to abuse), and only does builds. Its weak point is the endpoint: an unauthenticated TCP port like
our `tcp://...:1234` must be protected (mTLS, NetworkPolicy, one daemon per trust zone).

**Cache sharing.** DinD's layer cache lives in each runner pod (here an `emptyDir`): lost on every
restart and never shared, so 50 runners download the same base images 50 times. A shared BuildKit
daemon (or a fleet behind a consistent hash per repo) keeps one warm cache, and BuildKit can also
export/import cache to the registry (`--export-cache type=registry`), so even new daemons start
warm.

**Cost.** DinD = a Docker daemon and its disk per runner, sized for the biggest build, mostly idle.
BuildKit = a small pool of build daemons sized for the actual build load, plus cheap job
containers that only run tests. Better cache hits mean fewer CPU minutes and less egress.

**Failure modes.** DinD fails per runner (a full disk or a hung daemon kills that runner's jobs;
startup races like Day 10's). A shared BuildKit is a **shared dependency**: if it's down or
overloaded, every build in the company stops, and one huge build can starve others. That calls
for several replicas, resource limits, health checks and an alert on build queue time. Rootless
also depends on kernel user-namespace support (our kind node "may or may not" allow it).

**Operations.** DinD is simple to start with (it's just Docker) but every runner is a pet with its
own cache and Docker version. BuildKit is one more service to run, upgrade, monitor and secure,
but it's one place to manage, and it matches the central-`build.sh` idea: builds become a platform
service instead of something each job improvises. **For 1,000 repos: BuildKit (rootless, several
replicas, registry-backed cache), with DinD at most as a temporary fallback for a few special
cases.**
