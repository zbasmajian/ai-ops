# Day 9 · Exercise 2 — Dependencies

Produce the dependency tree, pick out a **transitive** dependency and find it in the
local repo (`~/.m2`), then add `commons-lang3` to the POM and see what new folders the
cache gains.

## The tree

```bash
mvn dependency:tree
```
```
com.example:hello-java-app:jar:1.0.0
+- org.postgresql:postgresql:jar:42.7.4:compile
|  \- org.checkerframework:checker-qual:jar:3.42.0:runtime
\- org.junit.jupiter:junit-jupiter:jar:5.11.3:test
   +- org.junit.jupiter:junit-jupiter-api:jar:5.11.3:test
   |  +- org.opentest4j:opentest4j:jar:1.3.0:test
   |  +- org.junit.platform:junit-platform-commons:jar:1.11.3:test
   |  \- org.apiguardian:apiguardian-api:jar:1.1.2:test
   +- org.junit.jupiter:junit-jupiter-params:jar:5.11.3:test
   \- org.junit.jupiter:junit-jupiter-engine:jar:5.11.3:test
      \- org.junit.platform:junit-platform-engine:jar:1.11.3:test
```

**Direct** dependencies are the two I declared in the POM (`postgresql`, `junit-jupiter`).
Everything indented under them is **transitive** — pulled in automatically because a
direct dependency needs it.

## A transitive dependency, found in `~/.m2`

I picked **`org.checkerframework:checker-qual:3.42.0`**. I never asked for it — it rides
in under `postgresql` (scope `runtime`). Maven cached it at a path built straight from its
coordinates (`groupId` dots become folders / `artifactId` / `version`):

```bash
ls ~/.m2/repository/org/checkerframework/checker-qual/3.42.0/
# checker-qual-3.42.0.jar   checker-qual-3.42.0.pom   *.sha1   _remote.repositories
```
That layout **is** the local repository: `groupId/artifactId/version/` holding the jar, its
POM, checksums, and a `_remote.repositories` marker noting which remote it came from.

## Adding `commons-lang3`

```xml
<dependency>
  <groupId>org.apache.commons</groupId>
  <artifactId>commons-lang3</artifactId>
  <version>3.17.0</version>
</dependency>
```
```bash
mvn test   # resolves + downloads the new dependency
# [INFO] Downloaded from central: .../commons-lang3/3.17.0/commons-lang3-3.17.0.jar (674 kB)
```

New folder in the cache:
```
~/.m2/repository/org/apache/commons/commons-lang3/3.17.0/
  commons-lang3-3.17.0.jar        commons-lang3-3.17.0.jar.sha1
  commons-lang3-3.17.0.pom        commons-lang3-3.17.0.pom.sha1
  _remote.repositories
```
`commons-lang3` has **no transitive dependencies of its own**, so that single
`.../3.17.0/` folder is the only one its own coordinates add.

> To make the download observable I first deleted `commons-lang3` from `~/.m2` (it was
> already cached from earlier projects). One extra thing reappeared alongside 3.17.0:
> **`commons-lang3/3.12.0/`** — because the `maven-shade-plugin` *itself* depends on
> commons-lang3 3.12.0. A good reminder that `~/.m2` is one shared cache for **both** your
> project's dependencies **and** Maven's own plugins.

## Takeaways

- `dependency:tree` is how you see the **transitive closure** — the deps you declared plus
  everything they drag in. Indentation = who pulled what.
- The local repo `~/.m2/repository` is a content cache keyed by `groupId/artifactId/version`.
  First build downloads from Maven Central into it; later builds resolve from disk (offline).
- A single added dependency can add one folder (like `commons-lang3`) or many (if it has
  its own transitive deps). The cache is shared across every project and plugin on the machine.
