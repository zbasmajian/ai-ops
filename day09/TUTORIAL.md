# Day 9 tutorial: build tools, tests and the reports CI reads

## Purpose

Understand what build tools do and the reports a CI pipeline reads: Maven and Gradle for Java, pytest for Python, `go test` for Go, with unit tests and coverage. Every pipeline in the following days runs these commands and decides pass/fail from these reports.

**By the end of this day you can:**

- follow Maven's lifecycle phase by phase, and see dependencies and the local cache
- run JUnit tests with JaCoCo coverage, and make untestable code testable (a seam)
- build the same code with Gradle and compare it with Maven
- produce JUnit XML and coverage XML from Java, Python and Go, and know which CI tools read them

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3. **All commands are for Windows
PowerShell 5.1** (the `PS C:\...>` prompt); they were converted from Git Bash and re-tested in
PowerShell on 2026-12-10. Run them from the repo root (`C:\Workspace\aiops-training`) unless a step
says `cd` somewhere else. Builds run in containers
(`maven:3.9-eclipse-temurin-21`, `python:3.12-slim`, `golang:1.23`), so you don't need a local
JDK, Maven, Python or Go. The Maven coverage, pytest and go test outputs below were captured today;
the lifecycle, dependency and Gradle outputs are from my first pass. Timings will differ.

**Time:** about 2.5 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The Maven project, file by file](#step-1-the-maven-project)
  - [Step 2. The lifecycle, phase by phase](#step-2-the-lifecycle)
  - [Step 3. Dependencies and `~/.m2`](#step-3-dependencies)
  - [Step 4. JUnit and JaCoCo](#step-4-junit-and-jacoco)
  - [Step 5. Making untestable code testable](#step-5-making-untestable-code-testable)
  - [Step 6. The same code with Gradle](#step-6-gradle)
  - [Step 7. Python: pytest + coverage](#step-7-python)
  - [Step 8. Go: go test + cover](#step-8-go)
  - [Step 9. The reports, and who reads them](#step-9-the-reports)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

Two ways to run the builds:

| | Local tools | Containers (used here) |
|---|---|---|
| Java | JDK 21 + Maven 3.9 (`winget install EclipseAdoptium.Temurin.21.JDK Apache.Maven`) | `maven:3.9-eclipse-temurin-21` |
| Python | Python 3.12 + venv | `python:3.12-slim` |
| Go | Go 1.23+ | `golang:1.23` |

> My machine has **Maven 3.3.9** on PATH, from 2015: too old for current plugins (most need ≥ 3.6).
> `mvn -v` first; if it's old, use the container or upgrade.

The container pattern, used throughout:

```powershell
docker run --rm -v "${PWD}:/src" -v maven-repo:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 mvn -B test
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/src" -w /src` | mount the current folder at `/src` in the container and work there; output (`target/`) lands in your folder |
| `-v maven-repo:/root/.m2` | a **named volume** for Maven's download cache, so dependencies are downloaded once, not every run |
| `--rm` | delete the container afterwards |

> **PowerShell detail: `${PWD}`, not `$PWD`.** `$PWD` is the current folder (e.g.
> `C:\Workspace\aiops-training\...`), and Docker Desktop accepts Windows paths like that. But in
> `"$PWD:/src"` PowerShell reads `$PWD:` as part of the variable name and fails with *"Variable
> reference is not valid"*. The braces in `${PWD}` mark where the name ends.

Work on a **copy** so the course folder stays clean:

```powershell
Copy-Item -Recurse day-04-data-services-and-appwrite\java-app $env:TEMP\java-app
```

(`Copy-Item -Recurse` = `cp -r`; `$env:TEMP` is your Windows temp folder, e.g.
`C:\Users\<you>\AppData\Local\Temp`.)

---

# Part B: The ideas

## B1. What a build tool does

```
 source + build file ──▶ resolve dependencies ──▶ compile ──▶ test ──▶ package ──▶ reports
 (pom.xml / build.gradle)   (download to a cache)    (.class)   (JUnit)  (.jar)    (XML for CI)
```

A build tool turns "these sources + these declared dependencies" into the same artifact on every
machine, and produces machine-readable test and coverage reports, so a pipeline can decide
pass/fail without reading logs.

| Language | Build/test tool | Dependency file | Cache |
|---|---|---|---|
| Java | Maven or Gradle | `pom.xml` / `build.gradle` | `~/.m2/repository` / `~/.gradle/caches` |
| Python | pip + pytest | `requirements*.txt` (or `pyproject.toml`) | pip cache, the venv |
| Go | the `go` command | `go.mod` (+ `go.sum`) | `~/go/pkg/mod` |

## B2. Unit tests and coverage

- A **unit test** calls a small piece of code and asserts on the result. Fast, no network, no
  database.
- **Coverage** = which lines/instructions the tests executed. It tells you what's *untested*;
  it doesn't tell you the tests are any good.
- Code that does **I/O** (opens sockets, talks to databases) in the same function as its
  **logic** is hard to test. The fix is a design change, not more test effort (Step 5).

---

# Part C: The walkthrough

## Step 1. The Maven project

```powershell
cd day-04-data-services-and-appwrite\java-app
Get-ChildItem src -Recurse -Name
#  main\java\com\example\Api.java
#  main\java\com\example\Greeter.java
#  main\java\com\example\HelloDb.java
#  test\java\com\example\ApiHelpersTest.java
#  test\java\com\example\GreeterTest.java
#  (plus a line for each folder)
```

`Get-ChildItem` (alias `ls`/`dir`) lists files; `-Recurse` goes into subfolders; `-Name` prints
just the relative paths.

Maven's **convention over configuration**: sources in `src/main/java`, tests in `src/test/java`,
output in `target/`. Follow the layout and the POM stays short.

`pom.xml`, the parts that matter:

```xml
<groupId>com.example</groupId>             <!-- coordinates: who -->
<artifactId>hello-java-app</artifactId>    <!--               what -->
<version>1.0.0</version>                   <!--               which -->
<properties>
  <maven.compiler.release>21</maven.compiler.release>     <!-- compile for Java 21 -->
</properties>
<dependencies>
  <dependency>                              <!-- needed at runtime: the Postgres JDBC driver -->
    <groupId>org.postgresql</groupId><artifactId>postgresql</artifactId><version>42.7.4</version>
  </dependency>
  <dependency>                              <!-- only for tests: <scope>test</scope> keeps it out of the jar -->
    <groupId>org.junit.jupiter</groupId><artifactId>junit-jupiter</artifactId><version>5.11.3</version>
    <scope>test</scope>
  </dependency>
</dependencies>
<build>
  <finalName>app</finalName>                <!-- the jar is target/app.jar -->
  <plugins>
    <!-- surefire: runs the tests in the "test" phase -->
    <!-- jacoco: "prepare-agent" records coverage while tests run; "report" (bound to the TEST phase here) writes it -->
    <!-- shade: in "package", builds a fat jar with the dependencies inside and Main-Class = com.example.Api -->
  </plugins>
</build>
```

The three classes: `Greeter` (pure logic: builds "Hello, X!"), `HelloDb` (JDBC: writes a row,
Day 4), `Api` (JDK HTTP server with `/`, `/healthz`, `/readyz`, `/version`, `/greetings`, Day 6).

## Step 2. The lifecycle

Maven's default **lifecycle** is a fixed sequence of **phases**:

```
validate → compile → test-compile → test → package → verify → install → deploy
```

Asking for a phase runs **every phase up to it**. `mvn package` = compile + test + package.
**Plugins** attach **goals** to phases (surefire's `test` goal to the `test` phase, shade's `shade`
goal to `package`...). That binding decides what happens when.

```powershell
function M { docker run --rm -v "${PWD}:/src" -v maven-repo:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 mvn -B -q @args }
M clean
M compile; if ($?) { (Get-ChildItem target -Recurse -File).Count }
M test;    if ($?) { (Get-ChildItem target -Recurse -File).Count }
M package; if ($?) { (Get-ChildItem target -Recurse -File).Count }
```

| Piece | Meaning |
|---|---|
| `function M { ... }` | a shortcut: typing `M test` runs the whole `docker run ... mvn` line. It lasts until you close the window, so paste it again in a new one |
| `@args` | "whatever came after `M`" (`test`, `clean test`, ...), passed on to `mvn` |
| `-B -q` | Maven batch mode (no colours/progress bars), quiet (only warnings and errors) |
| `; if ($?) { ... }` | run the count only if the build succeeded. (Windows PowerShell 5.1 has no `&&`; that's PowerShell 7) |
| `(Get-ChildItem target -Recurse -File).Count` | count the files under `target/` (Git Bash: `find target -type f \| wc -l`) |

What each phase added under `target/` (my `lifecycle.md`):

| Phase | Files | New |
|---|---:|---|
| `compile` | 5 | `classes/com/example/*.class` |
| `test` | 46 | `test-classes/`, `surefire-reports/TEST-*.xml`, `jacoco.exec`, `site/jacoco/` (jacoco.xml, html) |
| `package` | 49 | `app.jar` (fat), `original-app.jar` (thin), `maven-archiver/` |
| `verify` | 50 | nothing of its own here (no integration-test plugins) |

`mvn clean` deletes `target/`. CI always runs `mvn clean verify` (or `package`): a dirty `target/`
can produce leftovers that a clean build wouldn't.

## Step 3. Dependencies

```powershell
M dependency:tree
#  com.example:hello-java-app:jar:1.0.0
#  +- org.postgresql:postgresql:jar:42.7.4:compile
#  |  \- org.checkerframework:checker-qual:jar:3.42.0:runtime      ← transitive: postgresql needs it
#  \- org.junit.jupiter:junit-jupiter:jar:5.11.3:test
#     +- org.junit.jupiter:junit-jupiter-api:jar:5.11.3:test
#     ...
```

`dependency:tree` runs one **goal** directly (`plugin:goal`), not a lifecycle phase. Each line is
`group:artifact:type:version:scope`; indentation shows who pulled in what.

Every download lands in the **local repository**, at a path built from the coordinates:

```powershell
Get-ChildItem $HOME\.m2\repository\org\checkerframework\checker-qual\3.42.0 -Name
#  checker-qual-3.42.0.jar  checker-qual-3.42.0.pom  *.sha1  _remote.repositories
```

That's where a **local** Maven keeps it (`$HOME` = `C:\Users\<you>`). With the container, the
cache is in the `maven-repo` volume instead, so look inside it with a throwaway container:

```powershell
docker run --rm -v maven-repo:/m alpine ls /m/repository/org/checkerframework/checker-qual
```

(This one runs `ls` *inside* a Linux container, so it's the same in any shell.)

| Scope | On the compile classpath | In tests | In the packaged jar |
|---|---|---|---|
| `compile` (default) | ✅ | ✅ | ✅ |
| `runtime` | ❌ | ✅ | ✅ |
| `test` | ❌ (main code) | ✅ | ❌ |
| `provided` | ✅ | ✅ | ❌ (the server provides it) |

## Step 4. JUnit and JaCoCo

`src/test/java/com/example/GreeterTest.java`:

```java
class GreeterTest {
    @Test                                            // JUnit 5: a test method
    void greetsByName() {
        assertEquals("Hello, Ada!", Greeter.greeting("Ada"));     // expected, actual
    }
    @Test
    void defaultsToWorld() {
        assertEquals("Hello, world!", Greeter.greeting(null));
    }
}
```

```powershell
M clean test
#  Tests run: 9, Failures: 0, Errors: 0, Skipped: 0
Get-ChildItem target\surefire-reports -Name     # TEST-com.example.GreeterTest.xml  ... (JUnit XML)
Get-ChildItem target\site\jacoco -Name          # index.html  jacoco.xml  jacoco.csv
```

Read coverage per class from the CSV:

```powershell
@'
import csv, sys
for r in csv.DictReader(open(sys.argv[1])):
    m, c = int(r['INSTRUCTION_MISSED']), int(r['INSTRUCTION_COVERED'])
    print(f"{r['CLASS']:10} {100*c/(m+c):5.1f}%")
'@ | python - target\site\jacoco\jacoco.csv
#  Greeter    100.0%
#  Api          6.3%
#  HelloDb      8.2%            → total 9.5%
```

| Piece | Meaning |
|---|---|
| `@' ... '@` | a PowerShell **here-string**: several lines of text, taken literally. The closing `'@` must be at the very start of its line (no spaces before it) |
| `\| python - FILE` | send that text to Python as the script (`-` = "read the script from the pipe"), with the CSV path as `sys.argv[1]` |
| the script | for each row (class) of `jacoco.csv`: covered ÷ (covered + missed) instructions, as a percentage |

(Git Bash used `python - FILE <<'EOF' ... EOF` for the same thing. PowerShell has no `<<`.)

Open the HTML report in your browser: green/red per line.

```powershell
Start-Process target\site\jacoco\index.html      # opens it in the default browser
```

## Step 5. Making untestable code testable

Why is `Api` at 6%? All the request handlers are created **inside `main()`**, which also picks the
port and starts the server. A test can't call `main()` without binding port 8080 forever, so none
of the handlers ever run under test.

**The fix: a seam.** Split "build the server" (logic worth testing) from "start it on the
configured port" (I/O):

```java
static HttpServer buildServer(int port) throws IOException {       // NEW: builds, doesn't start
    String pod = host();
    HttpServer server = HttpServer.create(new InetSocketAddress(port), 0);
    server.createContext("/", ex -> { ... });                      // every handler, unchanged
    server.createContext("/healthz", ...);
    // ... /readyz, /version, /greetings
    return server;
}

public static void main(String[] args) throws Exception {
    int port = Integer.parseInt(HelloDb.env("PORT", "8080"));
    HttpServer server = buildServer(port);                         // main: read config, start
    server.start();
    System.out.println("Java API listening on port " + port);
}
```

The test starts the real server on **port 0** (the OS picks a free port, so tests never collide)
and calls it over HTTP:

```java
@BeforeEach
void start() throws Exception {
    server = Api.buildServer(0);
    server.start();
    base = "http://localhost:" + server.getAddress().getPort();     // the port the OS chose
    client = HttpClient.newHttpClient();
}
@AfterEach
void stop() { server.stop(0); }

@Test
void rootGreetsAndReportsPod() throws Exception {
    HttpResponse<String> r = get("/?name=Ada");
    assertEquals(200, r.statusCode());
    assertTrue(r.body().contains("\"message\":\"Hello, Ada!\""));
}
// + /healthz, /readyz (no DB → "not configured"), /version, GET /greetings (empty), POST /greetings (503)
```

Both files: [`ex3/Api.java`](ex3/Api.java) and [`ex3/ApiServerTest.java`](ex3/ApiServerTest.java).
Run on a copy. Start from the repo root (`C:\Workspace\aiops-training`):

```powershell
$repo = $PWD.Path                                       # remember the repo root before leaving it
Copy-Item -Recurse day-04-data-services-and-appwrite\java-app $env:TEMP\java-app-ex3
cd $env:TEMP\java-app-ex3
Copy-Item $repo\heyjobs-labs\day09\ex3\Api.java           src\main\java\com\example\
Copy-Item $repo\heyjobs-labs\day09\ex3\ApiServerTest.java src\test\java\com\example\
M clean test       # then the CSV script from Step 4 (M is the function from Step 2)
#  Greeter    100.0%
#  Api         59.8%        (was 6.3%)
#  HelloDb      8.2%
#  TOTAL       51.0%  (255/500 instructions)
```

- `$repo = $PWD.Path` saves the current folder in a variable, so after `cd` into the temp copy
  you can still reach the `ex3` files as `$repo\heyjobs-labs\...`.
- The `ApiServerTest` output includes lines like `GET /readyz from 127.0.0.1 -> 200`: that's the
  real server answering the tests on its random port.
- If `$env:TEMP\java-app-ex3` already exists from an earlier try, remove it first:
  `Remove-Item -Recurse -Force $env:TEMP\java-app-ex3`.

`HelloDb` stays low on purpose: it's almost all JDBC calls. Testing it needs a real database
(Testcontainers) or another seam (pass in a `Connection`). The lesson: **keep logic out of I/O
code**, and coverage follows.

## Step 6. Gradle

The same sources, built with Gradle. File: `day-09-build-tools-and-tests/gradle-demo/build.gradle`

```groovy
plugins {
    id 'java'                       // compile/test/jar tasks
    id 'application'                // "run" task; mainClass below
    id 'jacoco'                     // coverage
}
repositories { mavenCentral() }
java { toolchain { languageVersion = JavaLanguageVersion.of(21) } }
sourceSets {                        // not the default layout: point at Day 4's sources
    main.java.srcDirs = ['../../day-04-data-services-and-appwrite/java-app/src/main/java']
    test.java.srcDirs = ['../../day-04-data-services-and-appwrite/java-app/src/test/java']
}
dependencies {
    implementation 'org.postgresql:postgresql:42.7.4'          // = Maven "compile" scope
    testImplementation 'org.junit.jupiter:junit-jupiter:5.11.3' // = "test" scope
    testRuntimeOnly 'org.junit.platform:junit-platform-launcher'
}
application { mainClass = 'com.example.Api' }
test {
    useJUnitPlatform()              // JUnit 5
    finalizedBy jacocoTestReport    // always write the coverage report after tests
}
jacocoTestReport { reports { xml.required = true; html.required = true } }
```

Mount the **repo root**: the `sourceSets` go two folders up, to `day-04-...`:

```powershell
cd C:\Workspace\aiops-training
docker run --rm -v "${PWD}:/work" -v gradle-cache:/home/gradle/.gradle `
  -w /work/day-09-build-tools-and-tests/gradle-demo gradle:8.10-jdk21 `
  gradle --no-daemon test jacocoTestReport
#  > Task :compileJava
#  > Task :test
#  > Task :jacocoTestReport
#  BUILD SUCCESSFUL in 2m 12s
Get-ChildItem day-09-build-tools-and-tests\gradle-demo\build\test-results\test -Name     # TEST-*.xml
Get-ChildItem day-09-build-tools-and-tests\gradle-demo\build\reports\jacoco\test -Name   # jacocoTestReport.xml, html
```

> **Line continuation:** PowerShell continues a line with a **backtick** `` ` `` at the end
> (Git Bash uses `\`). The backtick must be the very last character: a space after it breaks the
> command. Or put the whole `docker run` on one line.
>
> Paths *inside* the container (`/work/day-09-...`) stay Linux-style with `/`; only paths on your
> machine use `\` (forward slashes also work in PowerShell).

> The lesson's command mounts only `day-09-build-tools-and-tests/` (`-v "$PWD/..":/work`). Then
> `../../day-04-...` points outside the container's files, Gradle finds no sources, and reports
> `NO-SOURCE` instead of failing. Mount the repo root as above.

| | Maven | Gradle |
|---|---|---|
| Build file | `pom.xml` (XML, declarative) | `build.gradle` (Groovy/Kotlin code) |
| Model | fixed lifecycle of phases | a graph of tasks; you name the tasks you want |
| Output | `target/` | `build/` |
| Test results | `target/surefire-reports/TEST-*.xml` | `build/test-results/test/TEST-*.xml` |
| Coverage | `target/site/jacoco/jacoco.xml` | `build/reports/jacoco/test/jacocoTestReport.xml` |
| Speed trick | none | daemon + build cache + `UP-TO-DATE` task skipping (all off with `--no-daemon` in a fresh container) |

## Step 7. Python

```powershell
cd day-02-docker-basics\python-hello
python -m venv .venv
.\.venv\Scripts\Activate.ps1               # prompt now starts with (.venv)
pip install -r requirements-dev.txt        # = requirements.txt + pytest + pytest-cov
pytest --cov=. --cov-report=term-missing --cov-report=xml --cov-report=html --junitxml=junit.xml
```

| Line | What it does |
|---|---|
| `python -m venv .venv` | create a **virtual environment**: a private Python + package folder for this project, in `.venv\` |
| `.\.venv\Scripts\Activate.ps1` | switch this window to that environment, so `pip` and `pytest` use it. (Git Bash: `source .venv/Scripts/activate`.) `deactivate` switches back |
| `pip install -r requirements-dev.txt` | install the app's packages plus the test tools into `.venv` |
| `pytest ...` | run the tests and write the reports (flags below) |

> If activating fails with *"running scripts is disabled on this system"*, allow local scripts
> once for your user, then retry:
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

(Or with no local Python:
`docker run --rm -v "${PWD}:/src" -w /src python:3.12-slim sh -c "pip install -q -r requirements-dev.txt && pytest --cov=. --cov-report=term-missing --junitxml=junit.xml"`.
The `&&` here is fine: it's inside `sh -c "..."`, so Linux's shell runs it, not PowerShell.)

| Flag | Writes |
|---|---|
| `--cov=.` | measure coverage of this folder |
| `--cov-report=term-missing` | a table in the terminal, with the **line numbers** not covered |
| `--cov-report=xml` | `coverage.xml` (Cobertura format) for CI |
| `--cov-report=html` | `htmlcov/index.html` |
| `--junitxml=junit.xml` | test results in JUnit XML: the same format as Maven's |

```
.............                                                            [100%]
Name                    Stmts   Miss  Cover   Missing
-----------------------------------------------------
api.py                     79     26    67%   34-35, 40, 74-78, 81, 97-107, 118-128, 136, 139, 143
appwrite_hello.py          51     51     0%   16-100
greeter.py                  3      0   100%
hello.py                   11     11     0%   1-15
hello_db.py                11     11     0%   6-34
tests/test_api.py          40      0   100%
tests/test_greeter.py       9      0   100%
-----------------------------------------------------
TOTAL                     204     99    51%
13 passed in 6.47s
```

The tests use Flask's **test client** (`app.test_client().get("/hello")`): requests go straight
into the app, no socket. That's the Python version of Step 5's seam. Note `tests/` counts towards
the total; `--cov=. --cov-config` with `omit = tests/*` gives an honest number for app code only.

## Step 8. Go

```powershell
cd day-07-traefik-ingress\go-api
docker run --rm -v "${PWD}:/src" -w /src golang:1.23 sh -c "go test -v -cover -coverprofile=cover.out ./... && go tool cover -func=cover.out"
#  === RUN   TestHealthz
#  --- PASS: TestHealthz (0.00s)
#  ... TestReadyz, TestVersion, TestEnvFallback
#  ok   example.com/goapi   0.054s   coverage: 67.9% of statements
#  example.com/goapi/main.go:10:   env           66.7%
#  example.com/goapi/main.go:17:   logRequests    0.0%
#  example.com/goapi/main.go:24:   newHandler   100.0%       ← the seam: routes built in a function
#  example.com/goapi/main.go:59:   main           0.0%       ← I/O only, untested on purpose
```

Go needs no extra tools: testing and coverage are built into `go test`. Test files end in
`_test.go`, test functions are `func TestX(t *testing.T)`, and `httptest.NewRecorder()` calls a
handler without a socket. The Go app was **written with the seam from the start**
(`newHandler()` returns the router, `main()` only listens), so it's 100% where it matters without
any refactoring. Compare with Step 5.

`go tool cover -html=cover.out` opens a coloured source view. That needs Go installed locally
(a container can't open your browser). With the container only, write the HTML to a file and
open it:

```powershell
docker run --rm -v "${PWD}:/src" -w /src golang:1.23 sh -c "go test -coverprofile=cover.out ./... && go tool cover -html=cover.out -o cover.html"
Start-Process cover.html
```

## Step 9. The reports

| File | Format | Made by | Read in CI by |
|---|---|---|---|
| `target/surefire-reports/TEST-*.xml` | JUnit XML | Maven surefire | test reporters: GitHub Actions (e.g. dorny/test-reporter), GitLab `artifacts:reports:junit`, Jenkins JUnit, Azure "Publish Test Results" |
| `junit.xml` | JUnit XML (same schema) | pytest | the same test reporters |
| `target/site/jacoco/jacoco.xml` | JaCoCo XML | JaCoCo | coverage services: SonarQube, Codecov, Coveralls; Jenkins JaCoCo |
| `coverage.xml` | Cobertura XML | pytest-cov | Codecov, SonarQube, GitLab coverage visualisation |
| `cover.out` | Go coverage profile | `go test` | `go tool cover`; converted with `gocover-cobertura` for GitLab/Sonar; Codecov reads it directly |

Two jobs, two winning formats: **JUnit XML for test results, Cobertura/JaCoCo XML for coverage.**
Go is the odd one out (use `gotestsum --junitfile` for JUnit XML). Day 11+ wires these into CI.

---

# Part D: Clean up

```powershell
# in each folder you built in (the copies, python-hello, go-api, gradle-demo):
Remove-Item -Recurse -Force target, build, .venv, htmlcov, .coverage, coverage.xml, junit.xml, cover.out, cover.html -ErrorAction SilentlyContinue

# the temp copies from Part A and Step 5:
Remove-Item -Recurse -Force $env:TEMP\java-app, $env:TEMP\java-app-ex3 -ErrorAction SilentlyContinue

docker volume rm maven-repo gradle-cache     # only if you want the download caches gone
```

`Remove-Item -Recurse -Force` = `rm -rf`. `-ErrorAction SilentlyContinue` skips the names that
don't exist in that folder instead of printing a red error for each. Run `deactivate` first if
the `.venv` is still active.

All of these are generated: they belong in `.gitignore`, never in git (except copies you
deliberately keep as evidence, like `reports/`).

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `mvn`: plugin requires Maven version 3.6.3 | old local Maven (3.3.9 here) | upgrade, or use the `maven:3.9-...` container |
| Every container build re-downloads the internet | no cache volume | `-v maven-repo:/root/.m2` / `-v gradle-cache:/home/gradle/.gradle` |
| `Variable reference is not valid. ':' was not followed by a valid variable name character` | `"$PWD:/src"` in PowerShell | write `"${PWD}:/src"` |
| `The token '&&' is not a valid statement separator` | `&&` doesn't exist in Windows PowerShell 5.1 | `A; if ($?) { B }` (inside `sh -c "..."` `&&` is fine) |
| `The term 'M' is not recognized` | the `function M` from Step 2 isn't defined in this window | paste the `function M { ... }` line again |
| Docker: `/src` becomes `C:/Program Files/Git/src` | Git Bash path conversion (only if you use Git Bash) | `export MSYS_NO_PATHCONV=1` |
| Gradle: `NO-SOURCE`, no test results | only `day-09` mounted; sources are in `day-04` | mount the repo root (Step 6) |
| Gradle very slow | `--no-daemon` in a fresh container: new JVM, no build cache | expected for one-off runs; CI keeps a cache |
| `ApiServerTest`: `cannot find symbol buildServer` | the test without the `Api` refactor | copy `ex3/Api.java` too |
| `Address already in use` in a server test | a fixed port | `buildServer(0)` |
| `jacoco.exec` exists but no `jacoco.xml` | report goal not run | here it's bound to `test`; elsewhere `mvn jacoco:report` |
| pytest: `ModuleNotFoundError: flask` | venv not activated, or deps not installed | `.\.venv\Scripts\Activate.ps1`; `pip install -r requirements-dev.txt` |
| `Activate.ps1 cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |

---

# Part F: Cheat sheet

```powershell
# Maven (container)
function M { docker run --rm -v "${PWD}:/src" -v maven-repo:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 mvn -B @args }
M clean verify                 # the CI build
M test '-Dtest=GreeterTest'    # one test class (quote -D... options in PowerShell)
M dependency:tree
# reports: target\surefire-reports\TEST-*.xml, target\site\jacoco\jacoco.xml

# Gradle (container, from the repo root)
docker run --rm -v "${PWD}:/work" -v gradle-cache:/home/gradle/.gradle -w /work/day-09-build-tools-and-tests/gradle-demo gradle:8.10-jdk21 gradle --no-daemon test jacocoTestReport
# reports: build\test-results\test\, build\reports\jacoco\test\

# Python (local venv)
python -m venv .venv; .\.venv\Scripts\Activate.ps1; pip install -r requirements-dev.txt
pytest --cov=. --cov-report=term-missing --cov-report=xml --junitxml=junit.xml

# Go (container)
docker run --rm -v "${PWD}:/src" -w /src golang:1.23 sh -c "go test -v -cover -coverprofile=cover.out ./... && go tool cover -func=cover.out"

# PowerShell ↔ Git Bash
#   ${PWD}  ↔ $PWD            A; if ($?) { B }  ↔ A && B        line end `  ↔ \
#   Copy-Item -Recurse ↔ cp -r    Remove-Item -Recurse -Force ↔ rm -rf
#   (Get-ChildItem DIR -Recurse -File).Count ↔ find DIR -type f | wc -l
```

> Why quote `'-Dtest=GreeterTest'`: Windows PowerShell can split unquoted `-Dname=value`
> arguments at a `.` (e.g. `-Dmaven.test.skip=true`). Quoting any `-D...` option avoids it.
