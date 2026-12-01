# LEARNING — Build tools, tests, and coverage (Day 9)

A reference for Day 9: how source becomes an artifact (the **build lifecycle**), where
**dependencies** come from (direct, transitive, and the `~/.m2` cache), how to make I/O
code **testable** and raise **coverage**, the standard **test/coverage report formats** a
CI pipeline consumes, and **Maven vs Gradle** on the same sources. Companion to
`day06–08/LEARNING.md`. Written for future me.

---

## 0. Toolchain setup (Windows)

| Tool | How installed | Notes |
|---|---|---|
| **JDK 21** (Temurin) | `winget install EclipseAdoptium.Temurin.21.JDK` | gives `javac`; needed because the project targets `maven.compiler.release=21` |
| **Maven 3.9.9** | **not in winget** — downloaded the binary zip from `archive.apache.org`, extracted to `C:\Users\zbasm\tools\apache-maven-3.9.9` | the machine's old `mvn` 3.3.9 (2015) is too old for a modern JDK |
| **Gradle 8.10.2** | **not in winget** — downloaded from `services.gradle.org`, extracted to `C:\Users\zbasm\tools\gradle-8.10.2` | — |
| **Go 1.27** | `winget install GoLang.Go` | — |
| **pytest / pytest-cov / coverage** | `python -m pip install ...` (into the app's `.venv`) | — |

**`JAVA_HOME` trap:** the machine's PATH points `java` at an old Oracle JDK 8. Maven/Gradle
compile with whatever `JAVA_HOME` points at, so every build command sets
`JAVA_HOME=…\Eclipse Adoptium\jdk-21…` first. Confirm with `mvn -v` → "Java version: 21".

---

## 1. The Maven lifecycle

Default lifecycle order: `validate → compile → test → package → verify → install → deploy`.
Phases are **cumulative** — `mvn package` runs compile + test + package. What appears under
`target/` at each phase (this project):

| Phase | New under `target/` |
|---|---|
| `compile` | `classes/*.class` (main) |
| `test` | `test-classes/*.class`, `surefire-reports/TEST-*.xml`, `jacoco.exec` + `site/jacoco/jacoco.xml` (JaCoCo `report` is bound to `test` in this POM) |
| `package` | `app.jar` (shade fat jar), `original-app.jar` |
| `verify` | integration-verify artifacts (none here) |

- **Where a report lands = which phase a plugin goal is bound to.** Read the POM's
  `<executions>`. JaCoCo report → `test`; shade fat jar → `package`.
- `target/` is disposable; **always `mvn clean` first** for reproducible output (running
  phases on a dirty `target/` made shade emit a duplicate `-shaded.jar`).

---

## 2. Dependencies & the local repo

```bash
mvn dependency:tree         # direct deps + their transitive closure (indentation = who pulled what)
```
- **Direct** = declared in `<dependencies>`. **Transitive** = pulled in by a direct dep
  (e.g. `checker-qual` via `postgresql`; `opentest4j`/`apiguardian`/`junit-platform-*` via
  `junit-jupiter`).
- **`~/.m2/repository`** is a content cache keyed by `groupId/artifactId/version/`, holding
  the jar, its POM, `.sha1` checksums, and a `_remote.repositories` marker. First build
  downloads from Maven Central; later builds resolve from disk.
- Adding one dep adds its folder (and any of *its* transitive deps). The cache is **shared**
  across all projects *and* Maven's own plugins — e.g. the shade plugin itself depends on
  `commons-lang3:3.12.0`.

---

## 3. Testability & coverage

- Coverage follows design: **pure logic tests itself; I/O code resists.** `Greeter` (pure)
  was 100% from the start; `HelloDb` (JDBC) and `Api` (HTTP server) sat near 8%.
- To test I/O code, **put a seam between the wiring and the I/O**. Here: extract
  `static HttpServer buildServer(int port)` from `main()` so a test can **start the server
  on port 0** (OS picks a free port) and drive the handlers with `HttpClient` — no hard-coded
  port, no database. That took total coverage **9.5% → 51%** (Api 6.3% → 59.8%).
- Chase *meaningful* coverage, not a number. Leaving the JDBC code uncovered is a documented
  choice (it needs a real DB), not an oversight — "keep logic out of I/O code."

---

## 4. Test & coverage report formats (polyglot CI)

| File | Format | Pipeline consumer |
|---|---|---|
| Java `TEST-*.xml`, Python `junit.xml` | **JUnit XML** (same schema) | test reporters: Jenkins JUnit, GitLab `reports:junit`, GH Actions test-reporter |
| Java `jacoco.xml` | JaCoCo XML | SonarQube / Codecov / Coveralls |
| Python `coverage.xml` | **Cobertura XML** | SonarQube / Codecov / GitLab coverage |
| Go `cover.out` | Go native profile (`mode: set`) | `go tool cover`; **converted** to Cobertura for CI |

Two jobs, two winning formats: **tests → JUnit XML**, **coverage → Cobertura/JaCoCo XML**.
A polyglot pipeline collects those two and lets each language emit (or convert into) them.
Go is the odd one out for both — no native JUnit output (`gotestsum`/`go-junit-report`), and
`cover.out` needs conversion.

---

## 5. Maven vs Gradle (same sources)

| | Maven | Gradle |
|---|---|---|
| Output root | `target/` | `build/` |
| Build model | fixed lifecycle, declarative **XML** POM | **task graph (DAG)**, Groovy/Kotlin DSL |
| Console | linear `[INFO]` phase/goal log | task list (`> Task :test`) + `UP-TO-DATE` |
| Warm time here | **23.5 s** | **116.9 s** (`--no-daemon`) |
| Reports | `surefire-reports/`, `site/jacoco/` | `test-results/`, `reports/jacoco/` |

**Timing caveat:** Gradle was run `--no-daemon`, which forks a fresh JVM + re-detects the
toolchain every build — disabling the **daemon + build cache + incremental tasks** that are
its whole speed story. With a warm daemon Gradle typically *beats* Maven on rebuilds.
Benchmark the warm, incremental path CI actually uses, not a one-shot `--no-daemon` run.

---

## 6. Day 9 deliverables

`lifecycle.md` (Ex1) · `dependencies.md` (Ex2) · `coverage.md` (Ex3, with the `buildServer`
refactor + `ApiServerTest`) · `reports.md` (Ex4) · `gradle-vs-maven.md` (Ex5).
All Maven work was done on a **copy** of `day-04/java-app` so the course original stays
pristine; the copy's refactor + new test are reproduced in `coverage.md` / `ex3/`.
