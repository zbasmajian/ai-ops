# Day 9 homework: answers, in detail

Assignments: `day-09-build-tools-and-tests/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day09/`. Builds run in
containers (tutorial Part A); `M` is the tutorial's Maven helper:

```bash
export MSYS_NO_PATHCONV=1
M() { docker run --rm -v "$PWD:/src" -v maven-repo:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 mvn -B "$@"; }
```

All five deliverables exist from my first pass. On 2026-12-08 I re-ran Exercise 3 (same 51.0%),
the pytest and go test parts of Exercise 4, the baseline test count, and the lesson's Gradle mount
(Exercise 5).

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Phase by phase | `lifecycle.md` | ✅ |
| 2 | Dependencies | `dependencies.md` | ✅ |
| 3 | Raise Java coverage | `coverage.md` + code | ✅ `coverage.md`, `ex3/ApiServerTest.java`, **`ex3/Api.java` (added now; the refactor was described but its file was missing)** |
| 4 | The three reports | `reports.md` + the files | ✅ `reports.md`; `reports/` has only `junit.xml` and `cover.out` (see Exercise 4) |
| 5 | Gradle versus Maven | `gradle-vs-maven.md` | ✅ |

---

## Exercise 1: Phase by phase

> Run `compile`, `test`, `package`, `verify` separately; for each, list in `lifecycle.md` which new
> files appeared under `target/`.

### Solution

Work on a copy, and snapshot `target/` after each phase so you can diff:

```bash
cp -r day-04-data-services-and-appwrite/java-app ~/heyjob-labs/day09/java-app && cd ~/heyjob-labs/day09/java-app
M -q clean
for p in compile test package verify; do
  M -q $p
  find target -type f | sort > /tmp/after-$p.txt
done
comm -13 /tmp/after-compile.txt /tmp/after-test.txt      # what "test" added
comm -13 /tmp/after-test.txt    /tmp/after-package.txt   # what "package" added
comm -13 /tmp/after-package.txt /tmp/after-verify.txt    # what "verify" added
```

`comm -13 A B` prints lines only in B (both files must be sorted).

### Proof (my `lifecycle.md`)

| Phase | Files | New |
|---|---:|---|
| `compile` | 5 | `classes/com/example/{Api,Greeter,HelloDb}.class`, `maven-status/.../compile/*.lst` |
| `test` | 46 | `test-classes/`, `surefire-reports/TEST-*.xml` + `.txt`, `jacoco.exec`, `site/jacoco/` (xml, csv, html) |
| `package` | 49 | `app.jar`, `original-app.jar`, `maven-archiver/pom.properties` |
| `verify` | 50 | `hello-java-app-1.0.0-shaded.jar` (an artifact of re-shading a dirty `target/`, see below) |

### Things to notice

- Phases are **cumulative**: `mvn verify` re-runs compile, test and package first.
- The JaCoCo report appears at **`test`**, not later, because this POM binds `report` to the
  `test` phase. *Which phase a plugin goal is bound to decides when its files appear.* Read the
  POM's `<executions>`.
- My `verify` delta was a leftover of running `package` twice without `clean`: shade ran over an
  already-shaded jar. `mvn clean verify` gives only `app.jar` + `original-app.jar`. Always `clean`
  in CI.

---

## Exercise 2: Dependencies

> Produce `dependency:tree`, find one transitive dependency and its folder in `~/.m2`. Add
> `commons-lang3`, re-run, note the new folders.

### Solution

```bash
M dependency:tree
# pick a line that is indented (transitive), e.g. org.checkerframework:checker-qual:3.42.0
ls ~/.m2/repository/org/checkerframework/checker-qual/3.42.0/
#   container: docker run --rm -v maven-repo:/m alpine ls /m/repository/org/checkerframework/checker-qual/3.42.0
```

Add to `<dependencies>` in the copy's `pom.xml`:

```xml
<dependency>
  <groupId>org.apache.commons</groupId>
  <artifactId>commons-lang3</artifactId>
  <version>3.17.0</version>
</dependency>
```

```bash
M test        # watch for "Downloaded from central: .../commons-lang3-3.17.0.jar"
M dependency:tree | grep commons-lang3
#  +- org.apache.commons:commons-lang3:jar:3.17.0:compile
```

### Proof (my `dependencies.md`)

```
+- org.postgresql:postgresql:jar:42.7.4:compile
|  \- org.checkerframework:checker-qual:jar:3.42.0:runtime        ← transitive
~/.m2/repository/org/checkerframework/checker-qual/3.42.0/
   checker-qual-3.42.0.jar  checker-qual-3.42.0.pom  *.sha1  _remote.repositories
After adding commons-lang3:
~/.m2/repository/org/apache/commons/commons-lang3/3.17.0/   (jar, pom, sha1s, _remote.repositories)
```

### Things to notice

- Path = `groupId` with dots → folders / `artifactId` / `version`. That's the whole layout of a
  Maven repository, local or remote (Nexus on Day 10 looks the same).
- `commons-lang3` has no dependencies of its own, so it adds exactly one folder. If it was already
  cached, nothing is downloaded: delete its folder first to see the download.
- My extra finding: `commons-lang3/3.12.0/` also reappeared, because the **shade plugin** needs it.
  `~/.m2` caches plugins and project dependencies together.
- Scope `runtime` on checker-qual: needed when running, not when compiling against postgresql.

---

## Exercise 3: Raise Java coverage

> Raise Java coverage above 40%. `Api` starts a server; refactor so handlers can be called without
> a socket, or start the server on port 0 in a test. Keep logic out of I/O code.

### Solution

1. **Refactor `Api`**: move everything in `main()` except reading the port and `start()` into
   `static HttpServer buildServer(int port)` that returns the server unstarted. Full file:
   [`ex3/Api.java`](ex3/Api.java). The diff against the course version is only:

   ```diff
   -    public static void main(String[] args) throws Exception {
   -        int port = Integer.parseInt(HelloDb.env("PORT", "8080"));
   +    static HttpServer buildServer(int port) throws IOException {
            String pod = host();
            HttpServer server = HttpServer.create(new InetSocketAddress(port), 0);
            ... all createContext(...) calls unchanged ...
   -        server.start();
   -        System.out.println("Java API listening on port " + port);
   +        return server;
   +    }
   +
   +    public static void main(String[] args) throws Exception {
   +        int port = Integer.parseInt(HelloDb.env("PORT", "8080"));
   +        HttpServer server = buildServer(port);
   +        server.start();
   +        System.out.println("Java API listening on port " + port);
        }
   ```

2. **Test it on port 0**: [`ex3/ApiServerTest.java`](ex3/ApiServerTest.java). `@BeforeEach` calls
   `Api.buildServer(0)`, starts it, and reads the real port from `server.getAddress().getPort()`;
   `@AfterEach` stops it. Six tests drive every route with `java.net.http.HttpClient`: `/` with
   `?name=Ada`, `/healthz`, `/readyz` (no `PGHOST` → "not configured"), `/version`,
   `GET /greetings` (empty list), `POST /greetings` (503, "PGHOST is not set").

3. Run on a copy:

   ```bash
   cp -r day-04-data-services-and-appwrite/java-app /tmp/java-app && cd /tmp/java-app
   cp ~/heyjob-labs/day09/ex3/Api.java            src/main/java/com/example/
   cp ~/heyjob-labs/day09/ex3/ApiServerTest.java  src/test/java/com/example/
   M -q clean test
   ```

### Proof (re-run 2026-12-08)

```
                before        after
Greeter         100.0%       100.0%
Api               6.3%        59.8%
HelloDb           8.2%         8.2%
TOTAL             9.5%        51.0%  (255/500 instructions)     ✅ > 40%
Tests run         9            15
```

(Per-class numbers from `target/site/jacoco/jacoco.csv` with the script in tutorial Step 4.)

### Things to notice

- **No handler changed.** The only change is *where* the wiring lives. That's what "a seam" means:
  a place where a test can take over from the real I/O.
- **Port 0** = "OS, give me any free port". Tests never clash with each other or with a running
  app.
- `HelloDb` stays at 8%, deliberately: it's JDBC from top to bottom. The next seam would be
  passing a `Connection` (or a `DataSource`) in, and testing against Testcontainers Postgres.
- The other option the homework mentions, "call handlers without a socket", is how the Python and
  Go apps do it (Flask test client, `httptest.NewRecorder()`); in Java, a hand-written fake
  `HttpExchange` works too but is more code than port 0.
- Go was designed this way from the start: `newHandler()` 100%, `main()` 0% (Exercise 4).

---

## Exercise 4: The three reports

> Collect `TEST-*.xml` and `jacoco.xml` (Java), `junit.xml` and `coverage.xml` (Python), `cover.out`
> (Go). In `reports.md` explain which tool in a pipeline would read each.

### Solution

```bash
mkdir -p ~/heyjob-labs/day09/reports

# Java (in the copy from Exercise 3)
M -q clean test
cp target/surefire-reports/TEST-*.xml target/site/jacoco/jacoco.xml ~/heyjob-labs/day09/reports/

# Python
cd day-02-docker-basics/python-hello
docker run --rm -v "$PWD:/src" -w /src python:3.12-slim sh -c \
  "pip install -q -r requirements-dev.txt; pytest -q --cov=. --cov-report=xml --junitxml=junit.xml"
cp junit.xml coverage.xml ~/heyjob-labs/day09/reports/

# Go
cd day-07-traefik-ingress/go-api
docker run --rm -v "$PWD":/src -w /src golang:1.23 go test -cover -coverprofile=cover.out ./...
cp cover.out ~/heyjob-labs/day09/reports/
```

### Proof (re-run 2026-12-08)

```
Python: 13 passed in 6.47s, TOTAL 51%, Coverage XML written to file coverage.xml, junit.xml generated
Go:     ok  example.com/goapi  coverage: 67.9% of statements   (newHandler 100%, main 0%)
Java:   Tests run: 15 ... jacoco.xml 51.0%
```

### Who reads each: model answer (as in my `reports.md`)

| File | Format | Read in a pipeline by |
|---|---|---|
| `TEST-*.xml` | JUnit XML | CI test reporters: GitHub Actions test-reporter actions, GitLab `artifacts:reports:junit`, Jenkins JUnit, Azure "Publish Test Results" |
| `junit.xml` | JUnit XML (same schema) | the same test reporters |
| `jacoco.xml` | JaCoCo XML | SonarQube, Codecov, Coveralls, Jenkins JaCoCo: coverage gates and PR annotations |
| `coverage.xml` | Cobertura XML | Codecov, SonarQube, GitLab coverage visualisation |
| `cover.out` | Go coverage profile | `go tool cover`; Codecov directly; `gocover-cobertura` → Cobertura for GitLab/Sonar |

### Things to notice

- **My `reports/` folder only has `junit.xml` and `cover.out`.** The Java `TEST-*.xml`,
  `jacoco.xml` and Python `coverage.xml` weren't copied in. Re-run the Java and Python lines above
  to complete it.
- Two jobs, two formats: JUnit XML for test results, Cobertura/JaCoCo XML for coverage. Go has
  neither natively (`gotestsum --junitfile junit.xml` gives JUnit XML).
- These files are what let a pipeline *fail the build* (a test failed, coverage dropped) without
  reading logs.

---

## Exercise 5: Gradle versus Maven

> Run the Gradle build and write five lines on what differed (files, time, output folders, console
> output).

### Solution

**Mount the repo root**, because `build.gradle` points two folders up to the Day 4 sources:

```bash
cd ~/aiops-training
docker run --rm -v "$PWD:/work" -v gradle-cache:/home/gradle/.gradle \
  -w /work/day-09-build-tools-and-tests/gradle-demo gradle:8.10-jdk21 \
  gradle --no-daemon test jacocoTestReport
time M -q clean test         # in the java-app copy, for the Maven time
```

### Proof

Checked today: the **lesson's own command** (`-v "$PWD/..":/work` from `gradle-demo`, so only
`day-09-...` is mounted) "succeeds" but builds nothing. `build/` gets `classes`, `jacoco`,
`reports`, `tmp`, and **no `build/test-results/test/`**: the source folders `../../day-04-...`
don't exist inside the container, so the tasks are `NO-SOURCE`. With the repo root mounted
(my first pass): `BUILD SUCCESSFUL in 2m 12s`, `TEST-*.xml` under `build/test-results/test/`.

### Five lines: model answer (as in my `gradle-vs-maven.md`)

1. **Output folder:** Maven `target/`, Gradle `build/`.
2. **Report paths:** Maven `target/surefire-reports/` + `target/site/jacoco/jacoco.xml`; Gradle
   `build/test-results/test/` + `build/reports/jacoco/test/jacocoTestReport.xml`. Same formats.
3. **Time:** Maven 23.5 s, Gradle 116.9 s, but Gradle ran `--no-daemon` in a fresh container
   (new JVM, toolchain detection, no build cache), which turns off everything that makes Gradle
   fast. Unfair comparison.
4. **Console:** Maven prints a linear `[INFO]` log of phases and plugin goals; Gradle prints
   `> Task :compileJava` / `:test` / `:jacocoTestReport` lines, with `UP-TO-DATE` for skipped work.
5. **Model:** Maven = a fixed lifecycle in declarative XML; Gradle = a task graph in a Groovy/Kotlin
   script where you name the tasks and it works out the order and what to skip.

### Things to notice

- A build that says SUCCESS but ran zero tests is a classic CI trap. Check that the test report
  exists and the test count is > 0 (Day 11's pipelines do this).
- To compare times fairly, run each twice and compare the second (warm) runs, or keep a Gradle
  daemon and cache.
