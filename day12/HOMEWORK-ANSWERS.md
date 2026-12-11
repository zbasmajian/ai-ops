# Day 12 homework: answers, in detail

Assignments: `day-12-understanding-dependencies/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All commands are Windows PowerShell 5.1 and work on the copy
`$W = "$env:TEMP\day12"` from TUTORIAL Part A.

**Honest status (2026-12-11):** I measured only the manifest line counts and the "missing module"
errors. My install runs were stopped when the machine ran out of memory, so **every time, size and
count below is either a placeholder for you or marked "expected (not run)"**. The method, the
commands and the explanations are complete.

| # | Exercise | Deliverable | Status |
|---|---|---|---|
| 1 | Measure and record | the table | ❌ needs your measurements (commands below) |
| 2 | Break a lock file | notes | ❌ run it; expected errors below |
| 3 | Cache invalidation | times + CACHED layers | ❌ run it; expected pattern below |
| 4 | Biggest folder | top 5 + why | ❌ run it; expected names below |
| 5 | Why the lock isn't ignored | five sentences | ✅ model answer below |
| 6 | Slow, flaky, risky | three reasons + fixes | ✅ model answer; add your own timings |

Suggested files: `measure.md`, `lockfile.md`, `cache.md`, `biggest.md`, `why-lock.md`, `cold-ci.md`.

---

## Exercise 1: Measure and record

> Complete this table for all three projects: direct dependencies (count lines in the manifest),
> installed packages, size on disk, install time (cold), install time (warm cache).

### Solution

The commands are TUTORIAL Steps 3–5. In short, per project: an **empty cache** for the cold run,
the **same cache** with the installed folder deleted for the warm run.

```powershell
# Node
cd $W\node-hello
(Measure-Command { npm ci --no-audit --no-fund --cache $W\npm-cache | Out-Host }).TotalSeconds   # cold
(Measure-Command { npm ci --no-audit --no-fund --cache $W\npm-cache | Out-Host }).TotalSeconds   # warm
(npm ls --all --parseable | Measure-Object -Line).Lines - 1          # installed packages (minus the project itself)
"{0:N1} MB" -f ((Get-ChildItem node_modules -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB)

# Python
cd $W\python-hello
python -m venv .venv; $env:PIP_CACHE_DIR = "$W\pip-cache"
(Measure-Command { .\.venv\Scripts\pip install -r requirements.txt | Out-Host }).TotalSeconds   # cold
Remove-Item -Recurse -Force .venv; python -m venv .venv
(Measure-Command { .\.venv\Scripts\pip install -r requirements.txt | Out-Host }).TotalSeconds   # warm
(.\.venv\Scripts\pip list --format=freeze | Measure-Object -Line).Lines
"{0:N1} MB" -f ((Get-ChildItem .venv\Lib\site-packages -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB)
Remove-Item Env:\PIP_CACHE_DIR

# Java: TUTORIAL Step 5 (new volume m2-day12 = cold, second run = warm)
(Get-ChildItem $W\java-maven\target\lib -Filter *.jar).Count
```

"Direct dependencies (count lines in the manifest)": lines are a poor measure (`package.json` has 49
lines, the pom 84, real output). Count the **entries** and say so:

| | Node | Python | Java |
|---|---|---|---|
| Direct dependencies | **32** (20 runtime + 12 dev) | **11** | **13** (+ the Spring Boot parent) |
| Installed packages | ... | ... | ... jars |
| Size on disk | ... MB `node_modules` | ... MB `site-packages` | ... MB `target/lib` (+ ... MB `.m2`) |
| Install, cold | ... s | ... s | ... s |
| Install, warm | ... s | ... s | ... s |

### What to expect (not measured by me)

- Installed ≫ direct in all three: hundreds of npm packages from 32, dozens of Python packages
  from 11, dozens of jars from 13.
- Node is the largest by file **count**; Python is large by **bytes** (compiled numeric libraries).
- Warm is clearly faster for all three, but not zero: npm and pip still unpack and write every file
  (slow on Windows with Defender); Maven warm is the fastest because "install" is just copying jars.

---

## Exercise 2: Break a lock file

> Edit `package-lock.json` (change a version number by hand), run `npm ci`, and record the error.
> Then restore it. Repeat for `package.json` (change a version) and note the difference between
> `npm ci` and `npm install`.

The homework says "restore it with `git checkout package-lock.json`". The copy in `$W` isn't a git
repo, so restore by copying the original back. (In a git repo of your own, `git checkout -- FILE`
does the same.)

### Solution

```powershell
cd $W\node-hello
$ORIG = 'C:\Workspace\aiops-training\day-12-understanding-dependencies\deps\node-hello'

# 1. the lock says lodash 4.17.20, package.json still says 4.17.21
$lock = [IO.File]::ReadAllText("$PWD\package-lock.json")
$lock = $lock -replace '("node_modules/lodash": \{\s*"version": ")4\.17\.21', '${1}4.17.20'
[IO.File]::WriteAllText("$PWD\package-lock.json", $lock)            # no BOM: npm reads JSON
Select-String -Path package-lock.json -Pattern '"node_modules/lodash"' -Context 0,1
npm ci --no-audit --no-fund 2>&1 | ForEach-Object { "$_" } | Select-Object -First 8
Copy-Item "$ORIG\package-lock.json" . -Force                         # restore

# 2. package.json asks for 4.17.20, the lock still says 4.17.21
$pkg = [IO.File]::ReadAllText("$PWD\package.json") -replace '"lodash": "4\.17\.21"', '"lodash": "4.17.20"'
[IO.File]::WriteAllText("$PWD\package.json", $pkg)
npm ci --no-audit --no-fund 2>&1 | ForEach-Object { "$_" } | Select-Object -First 8
npm install --no-audit --no-fund
Select-String -Path package-lock.json -Pattern '"node_modules/lodash"' -Context 0,1      # now 4.17.20
Copy-Item "$ORIG\package.json", "$ORIG\package-lock.json" . -Force   # restore both
```

| Piece | Meaning |
|---|---|
| `[IO.File]::ReadAllText / WriteAllText` | read/write the file as one string, UTF-8 **without** a byte-order mark (`Set-Content` in 5.1 can add one or change the encoding) |
| `-replace '(...)4\.17\.21', '${1}4.17.20'` | regular expression: keep the matched prefix (`${1}`, single quotes so PowerShell doesn't expand it) and change only lodash's version. `\.` = a literal dot, `\s*` = any whitespace/newlines |
| `Select-String ... -Context 0,1` | show the matching line and the one after it (the version) |

### Expected errors (not run)

Case 1 (lock edited):

```
npm error code EUSAGE
npm error `npm ci` can only install packages when your package.json and package-lock.json or
npm error npm-shrinkwrap.json are in sync. Please update your lock file with `npm install` before continuing.
npm error Invalid: lock file's lodash@4.17.20 does not satisfy lodash@4.17.21
```

(If you also changed `resolved` but kept the old `integrity`, or changed a version that still
satisfies the manifest, you get `EINTEGRITY ... integrity checksum failed` instead: the hash in the
lock protects the download.)

Case 2 (`package.json` edited): `npm ci` fails with the same "not in sync" error
(`Invalid: lock file's lodash@4.17.21 does not satisfy lodash@4.17.20`). `npm install` succeeds,
installs 4.17.20 and **rewrites the lock** to match.

### The difference, in two lines

- `npm ci` treats the lock as the truth and **refuses** any mismatch: what CI and Dockerfiles need.
- `npm install` treats `package.json` as the truth and **changes the lock** to fit: what you run on
  your laptop when you intend to change a dependency, followed by committing both files.

---

## Exercise 3: Cache invalidation

> In the layered Dockerfile, edit only `index.js` and rebuild (fast), then add one dependency to
> `package.json` and rebuild (slow). Record both build times and which layers `docker build`
> reported as `CACHED`.

### Solution

```powershell
cd $W\node-hello
Remove-Item -Recurse -Force node_modules -ErrorAction SilentlyContinue
function Build-Timed { (Measure-Command { docker build --progress=plain -t node-hello:layered . 2>&1 | Tee-Object -Variable log | Out-Host }).TotalSeconds; $log | ForEach-Object { "$_" } | Select-String 'CACHED' }

Build-Timed                                            # 0. first build (fills the cache)
Add-Content index.js 'console.log("edited");'
Build-Timed                                            # 1. source edit
npm install --no-audit --no-fund --package-lock-only dayjs@1.11.13     # 2. add a dependency (updates package.json + lock only)
Build-Timed
Copy-Item C:\Workspace\aiops-training\day-12-understanding-dependencies\deps\node-hello\* . -Force    # restore
```

| Piece | Meaning |
|---|---|
| `function Build-Timed { ... }` | a helper: build with plain progress, time it, then list the `CACHED` lines |
| `Tee-Object -Variable log` | keep a copy of the build output in `$log` while also showing it |
| `npm install --package-lock-only dayjs@1.11.13` | add a dependency to `package.json` **and** the lock without installing locally (the Dockerfile uses `npm ci`, which needs both in sync; editing only `package.json` would make the build fail like Exercise 2) |

### Expected pattern (not run)

| Build | Time | CACHED | Rebuilt |
|---|---|---|---|
| 1. `index.js` edited | ... s (seconds) | `WORKDIR`, `COPY package.json package-lock.json`, `RUN npm ci --omit=dev` | `COPY index.js` |
| 2. dependency added | ... s (like the first build) | `WORKDIR` (and the base image) | `COPY package*.json`, `RUN npm ci`, `COPY index.js` |

Why: a layer is reused only if it and **all layers before it** are unchanged. The manifest COPY
comes before the install, the source COPY after. Bonus: repeat build 2 with
`-f Dockerfile.cachemount`: the install layer still reruns, but faster, because the npm download
cache survived in the BuildKit cache mount. And with `-f Dockerfile.naive` even build 1 reinstalls.

---

## Exercise 4: Find the biggest folder

> Find the five largest packages inside `node_modules` and explain why they are large.

### Solution

```powershell
cd $W\node-hello            # after npm ci (with dev dependencies)
$rows = foreach ($d in Get-ChildItem node_modules -Directory -Force) {
  $subs = if ($d.Name -like '@*') { Get-ChildItem $d.FullName -Directory } else { $d }   # @scope\pkg = one package each
  foreach ($p in $subs) {
    [pscustomobject]@{
      Package = if ($d.Name -like '@*') { "$($d.Name)/$($p.Name)" } else { $p.Name }
      MB      = [math]::Round((Get-ChildItem $p.FullName -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB, 1)
    }
  }
}
$rows | Sort-Object MB -Descending | Select-Object -First 5 | Format-Table -AutoSize
```

| Piece | Meaning |
|---|---|
| `foreach (...) { [pscustomobject]@{...} }` | build one row (name + size) per package; `$rows` collects them |
| `if ($d.Name -like '@*')` | scoped packages (`@babel/core`) live one folder deeper: count each separately |
| `Sort-Object MB -Descending \| Select-Object -First 5` | the five biggest (Bash: `du -sh node_modules/* \| sort -h \| tail -5`) |

### Expected answer (not measured by me; check against your table)

The usual top entries for this `package.json`, and why:

| Package | Why it's big |
|---|---|
| `typescript` | the whole compiler, shipped **several times** (`tsc.js`, `typescript.js`, `tsserver`...) plus `.d.ts` type libraries for every JS/DOM version |
| `@babel/*` (core, preset-env and its many plugins), `caniuse-lite` | the compatibility data for every browser version, and one plugin per language feature |
| `webpack` + `terser`, `rollup` (+ `@rollup/rollup-<os>` native binary) | bundlers ship their own source, type definitions and minifiers; Rollup ships a **platform-specific native binary** |
| `moment` | every locale (~130 languages) plus several builds (ESM, minified, with/without locales) |
| `lodash` | ~600 single-function files **and** the full builds in several formats |
| `@types/node`, `eslint` | type definitions for the whole Node API; ESLint's rules and their dependencies |

The pattern: most of the weight is **dev tooling** (compilers, bundlers, linters) and **data**
(locales, browser tables, type definitions), shipped in **several formats** for compatibility.
None of it is needed at runtime: `npm ci --omit=dev` (the production Dockerfile) drops it.

---

## Exercise 5: Why is the lock file not ignored?

> Five sentences explaining why `package-lock.json` is committed but `node_modules` is not. Include
> reproducibility, review, CI speed, and the supply-chain angle.

### Model answer

1. **Reproducibility:** `package-lock.json` records the exact version, download URL and hash of
   every package in the tree, so my laptop, a colleague's and CI install the identical set with
   `npm ci`, while `package.json` alone allows ranges that resolve differently next month.
2. **Review:** because it's committed, a dependency change shows up in the pull request as a lock
   file diff, so a reviewer sees exactly which packages and versions changed, including transitive
   ones nobody typed.
3. **Why not `node_modules`:** it's hundreds of MB and tens of thousands of files, contains
   OS-specific native binaries, and can be recreated exactly from the lock, so committing it would
   bloat the repo and break across platforms without adding information.
4. **CI speed:** the lock file makes CI fast *and* cacheable: its hash is the cache key
   (`hashFiles('package-lock.json')`) and the trigger for rebuilding a baked builder image, so
   unchanged dependencies are never downloaded again.
5. **Supply chain:** the integrity hashes make a tampered or swapped package fail the install, and a
   pinned lock means a newly published (possibly malicious) version can't slip in until someone
   updates the lock on purpose, in a reviewed commit.

---

## Exercise 6: Slow, flaky, risky

> List the three reasons why a cold CI install is a problem and, for each, name the fix you tried
> (cache, baked image) and how well it worked in your own timings.

### Model answer (add your numbers from the three `deps-*` workflows)

| Reason | What it means | Fix tried | How well (your timings) |
|---|---|---|---|
| **Slow** | every run downloads and unpacks the full tree into a fresh container: ... s of `npm ci` per run in `deps-cold` | `deps-cache` (`actions/cache` keyed on the lock hash) | 1st run (miss) ... s, 2nd run (hit) ... s. A hit saves the download, not the unpacking |
| | | `deps-baked` (builder image) | install step gone: ... s (just `ln -s`). Cost moved to building/pushing the image once (... s) and pulling it on a new runner |
| **Flaky** | each run depends on npmjs/PyPI/Central/GitHub being reachable and fast; a timeout or rate limit fails the build with no code change | baked image (no internet needed at job time); a Nexus proxy repository for the rest | ... (did any cold run fail or vary a lot? record min/max) |
| **Risky** | each run fetches code from the internet; a compromised or yanked version reaches you at the next install | `npm ci` with the committed lock (hashes); the baked image is built once, can be scanned (Trivy, Day 8) and is pinned by tag/digest | qualitative: the job now runs only bytes that were scanned when the image was built |

Expected pattern (not measured by me): cold is the slowest and varies most; a cache hit helps
mostly on the download part; the baked image is fastest and most stable at job time, but must be
rebuilt whenever the lock changes (tag it with the lock hash so that's automatic). Also note the two
course-workflow problems you'll probably hit: the `deps-cold` **java** job uses Debian's JDK 17
against a Java 21 pom, and `deps-baked` needs `container.credentials` for Nexus (TUTORIAL Step 8).
