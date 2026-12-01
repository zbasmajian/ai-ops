# Day 9 · Exercise 1 — Phase by phase

Run the Maven lifecycle phases one at a time against the Java app and record which
**new** files appear under `target/` at each phase. Phases are **cumulative** — the
default lifecycle is `validate → compile → test → package → verify → install → deploy`,
and asking for a phase runs everything up to and including it. So each command below
re-runs the earlier phases; the "new files" column is the delta that phase adds.

```bash
mvn clean        # wipe target/
mvn compile      # snapshot target/
mvn test         # snapshot target/
mvn package      # snapshot target/
mvn verify       # snapshot target/
```

| Phase | `target/` file count | New files it added |
|---|---:|---|
| `compile` | 5 | `classes/com/example/{Api,Greeter,HelloDb}.class` + `maven-status/.../compile/{createdFiles,inputFiles}.lst` |
| `test` | 46 | `jacoco.exec`; `surefire-reports/TEST-*.xml` (+ `.txt`); `test-classes/*.class`; the whole `site/jacoco/` report (`jacoco.xml`, `jacoco.csv`, `index.html`, …); testCompile status lists |
| `package` | 49 | `app.jar` (the shaded fat jar — `finalName` is `app`), `original-app.jar` (the pre-shade jar), `maven-archiver/pom.properties` |
| `verify` | 50 | `hello-java-app-1.0.0-shaded.jar` |

## What each phase is doing

- **`compile`** — `maven-compiler-plugin` compiles `src/main/java` into `target/classes/`.
  Nothing else exists yet: no tests, no jar.
- **`test`** — compiles `src/test/java` into `target/test-classes/`, then `surefire` runs
  the tests and writes **`surefire-reports/TEST-*.xml`** (the JUnit XML). Because this POM
  binds JaCoCo's `report` goal to the **`test`** phase, the coverage report
  (`target/site/jacoco/jacoco.xml` + html) also appears here — not later. `jacoco.exec` is
  the raw binary coverage data the agent recorded; `jacoco.xml` is the human/CI-readable
  report generated from it.
- **`package`** — bundles `target/classes` into a jar. The `maven-shade-plugin` (bound to
  `package`) builds the **fat jar** `app.jar` with all dependencies inside and a manifest
  `Main-Class: com.example.Api`, and keeps the thin original as `original-app.jar`.
- **`verify`** — runs any integration-test / verification plugins. This project has none of
  its own, so the only delta is an artifact from the shade plugin running a second time.

## One honest wrinkle (worth keeping)

I ran the phases **successively without `clean` between them**. On the `verify` run Maven
re-executed `package` → the shade plugin ran again over an already-shaded `target/` and
emitted an extra `hello-java-app-1.0.0-shaded.jar`. That's an artifact of rebuilding on a
dirty `target/`, not of the `verify` phase itself. A clean CI build (`mvn clean verify`)
produces just `app.jar` + `original-app.jar`. Lesson: for reproducible output, always
`clean` first.

## Takeaways

- Maven phases are **cumulative and ordered** — `mvn package` gives you compile + test +
  package, not just packaging. You rarely run `compile`/`test` alone except to iterate fast.
- **Where a report appears depends on which phase a plugin goal is bound to.** JaCoCo's
  report is bound to `test` here, so `jacoco.xml` shows up at `test`; the fat jar is bound
  to `package`. Read the POM's `<executions>` to know what happens when.
- `target/` is 100% generated output — it's `.gitignore`d and disposable; `mvn clean`
  deletes it wholesale.
