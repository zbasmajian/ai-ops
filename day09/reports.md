# Day 9 · Exercise 4 — The three reports

Collect the standard test and coverage reports across the three languages and say which
tool, **in a CI pipeline**, reads each one.

## What was generated (all real, from this run)

| Language | Command | Files produced |
|---|---|---|
| **Java** | `mvn test` | `target/surefire-reports/TEST-*.xml`, `target/site/jacoco/jacoco.xml` |
| **Python** | `pytest --junitxml=junit.xml --cov=. --cov-report=xml:coverage.xml` | `junit.xml`, `coverage.xml` |
| **Go** | `go test -coverprofile=cover.out ./...` | `cover.out` (67.9% of statements) |

## Which pipeline tool reads each

| File | Format | Who reads it in a pipeline |
|---|---|---|
| `TEST-*.xml` (Java) | **JUnit XML** | CI **test reporters**: Jenkins JUnit plugin, GitLab `artifacts:reports:junit`, GitHub Actions (dorny/test-reporter), Azure DevOps "Publish Test Results". Renders pass/fail, durations, failure messages. |
| `junit.xml` (Python) | **JUnit XML** (same schema!) | **The exact same test reporters** as the Java file — that's the whole point: pytest emits the JUnit schema so language doesn't matter to the pipeline. |
| `jacoco.xml` (Java) | JaCoCo XML | **Coverage services**: SonarQube, Codecov, Coveralls, Jenkins JaCoCo plugin. Gates the build on a coverage threshold and annotates PRs. |
| `coverage.xml` (Python) | **Cobertura XML** | Coverage services again: Codecov, Coveralls, SonarQube, GitLab coverage visualization (Cobertura). Same consumers as JaCoCo, different schema. |
| `cover.out` (Go) | Go native coverage profile (`mode: set`) | `go tool cover` locally (`-func`, `-html`). For CI it's usually **converted** first — `gocover-cobertura` → Cobertura XML for GitLab/Sonar, or Codecov's uploader ingests `cover.out` directly. |

## The pattern that matters

Underneath the five files there are really **two jobs and two winning formats**:

1. **Test results → JUnit XML.** Java's `TEST-*.xml` and Python's `junit.xml` are the
   *same schema*. The ecosystem standardized on it, so one CI test-reporter step ingests
   results from any language that can emit it. (Go is the odd one out — `go test` has no
   native JUnit output; teams pipe it through `gotestsum` or `go-junit-report` to get there.)
2. **Coverage → Cobertura / JaCoCo XML.** `jacoco.xml` (Java) and `coverage.xml` (Cobertura,
   Python) feed the same coverage services. Go's `cover.out` is a native profile that gets
   **converted** to Cobertura for the same pipelines.

So a polyglot pipeline doesn't learn five formats — it collects **JUnit XML for tests** and
**Cobertura/JaCoCo XML for coverage**, and each language's tooling is responsible for
emitting (or being converted into) those two.

## Takeaways

- **JUnit XML is the lingua franca for test results** — Java surefire and pytest produce
  the identical schema, so CI reporting is language-agnostic.
- **Coverage standardized on Cobertura/JaCoCo XML**; Go's `cover.out` is the exception and
  is converted on the way into CI.
- A build tool's job isn't just to compile — it's to emit these machine-readable reports so
  the pipeline can **gate** (fail on test failures or a coverage drop) and **display**
  (annotate the PR) without parsing raw logs.
