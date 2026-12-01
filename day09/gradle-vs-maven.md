# Day 9 · Exercise 5 — Gradle versus Maven

Build the **same Java sources** two ways — Maven (`mvn clean test`) and Gradle
(`gradle clean test jacocoTestReport`, the `gradle-demo/` project points its source dirs
at the same `day-04/java-app` code) — and note what differed.

## Five lines

1. **Output folder:** Maven writes everything under **`target/`**; Gradle writes under
   **`build/`**. Same artifacts, different roots.
2. **Files:** both emit the *same report formats* — JUnit `TEST-*.xml` and a JaCoCo XML —
   but at different paths: Maven `target/surefire-reports/TEST-*.xml` +
   `target/site/jacoco/jacoco.xml`; Gradle `build/test-results/test/TEST-*.xml` +
   `build/reports/jacoco/test/jacocoTestReport.xml`.
3. **Time (warm cache):** Maven **23.5 s**, Gradle **116.9 s** — but see the caveat below;
   this comparison is rigged against Gradle.
4. **Console output:** Maven prints a **linear `[INFO]` log of lifecycle phases/plugin
   goals**; Gradle prints a **task list** (`> Task :compileJava`, `:test`,
   `:jacocoTestReport`) with `UP-TO-DATE` markers and a terse `BUILD SUCCESSFUL in 2m 12s`.
5. **Build model:** Maven is a **fixed lifecycle** driven by a declarative **XML POM**;
   Gradle is a **task graph (DAG)** driven by a **Groovy/Kotlin script** where you name the
   tasks you want (`test jacocoTestReport`) and it figures out the order + what to skip.

## The timing caveat (important, and honest)

Gradle looking 5× slower is an artifact of how it was run, not a real verdict:

- I ran Gradle with **`--no-daemon`** (matching the lesson's Docker command). That forks a
  **fresh JVM every build** and re-runs Java-toolchain detection — Gradle even warns
  *"a single-use Daemon process will be forked."* Maven also pays full JVM startup each run,
  but it's a lighter process.
- Gradle's actual speed story is the **persistent daemon + build cache + incremental tasks**
  (the `UP-TO-DATE` markers). With a warm daemon and unchanged inputs, Gradle skips work and
  typically *beats* Maven on re-builds. `--no-daemon` deliberately turns all of that off.

So the fair takeaway isn't "Maven is faster" — it's "**Gradle's performance depends on
machinery that `--no-daemon` disables**," which is exactly why CI setups that use Gradle
keep the daemon (or the build cache) warm.

## Takeaways

- Both tools do the same job (resolve deps → compile → test → report) and emit the same
  **portable report formats** — only the paths and the ergonomics differ.
- **Maven = convention + XML + a fixed lifecycle**: predictable, verbose, easy to read, hard
  to customize. **Gradle = a programmable task graph + a DSL**: flexible, incremental,
  faster when warm, but more moving parts (daemon, cache) to understand.
- Benchmark builds the way CI actually runs them. A one-shot `--no-daemon` number misrepresents
  Gradle; measure the warm, incremental path you'll really use.
