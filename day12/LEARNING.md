# LEARNING — Understanding dependencies (Day 12)

A reference for Day 12: **direct vs transitive** dependencies, the **manifest / lock / installed**
triangle for npm, pip and Maven, why **cold CI installs** are slow, flaky and risky, and the
fixes (**layered Dockerfile, cache mount, CI cache, baked builder image**). Companion to
`day09/LEARNING.md` (Maven, `.m2`) and `day11/LEARNING.md` (the slow pipeline). Written for future
me. All commands are Windows PowerShell 5.1.

---

## 0. The three files, per ecosystem

| | Manifest | Lock | Installed | Commit? |
|---|---|---|---|---|
| Node | `package.json` | `package-lock.json` (exact versions + URLs + sha512 integrity) | `node_modules/` | manifest + lock yes, `node_modules` **never** |
| Python | `requirements.txt` (pinned `==`, direct only) | none by default (`pip freeze`, pip-tools, uv, poetry) | venv | requirements yes, venv never |
| Java | `pom.xml` (+ parent BOM) | none (versions in the pom) | `~/.m2/repository`, `target/lib` | pom yes, the rest never |

- **Direct** = in my manifest. **Transitive** = what those need. Installed count ≫ direct count.
- The installed folder is big, OS-specific, and 100% reproducible from the lock → never in git.

## 1. Measuring in PowerShell

```powershell
(Get-Content package.json).Count                                     # wc -l
Measure-Command { npm ci --no-audit --no-fund | Out-Host }           # time (Out-Host keeps the output visible)
"{0:N1} MB" -f ((Get-ChildItem node_modules -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB)   # du -sh
npm ls --depth=0                                                     # direct
(npm ls --all --parseable | Measure-Object -Line).Lines              # everything
.\.venv\Scripts\pip list --format=freeze                             # python installed
docker run --rm -v m2:/m alpine du -sh /m/repository                 # maven cache in a volume
```

- **Cold** = empty cache: `npm ci --cache <new dir>`, `$env:PIP_CACHE_DIR = <new dir>`, a new
  Docker volume for `.m2`. **Warm** = same cache, installed folder deleted.
- `Measure-Object -Line` skips empty lines; `(Get-Content f).Count` doesn't.
- Top-5 biggest npm packages:

  ```powershell
  Get-ChildItem node_modules -Directory | ForEach-Object {
    [pscustomobject]@{ Name = $_.Name; MB = [math]::Round(((Get-ChildItem $_.FullName -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB), 1) }
  } | Sort-Object MB -Descending | Select-Object -First 5
  ```

## 2. npm ci vs npm install

| | `npm ci` | `npm install` |
|---|---|---|
| Source of truth | the lock | `package.json` |
| Lock out of sync | **fails** | rewrites the lock |
| `node_modules` | wiped first | updated |
| Where | CI, Dockerfiles | laptop, when I *mean* to change deps |

Editing the lock by hand → `npm ci` fails (sync error or `EINTEGRITY`). Editing `package.json` →
`npm ci` refuses ("not in sync"), `npm install` quietly updates the lock. That quiet update is
exactly why CI uses `npm ci`.

## 3. Docker layer cache

- A layer is reused only if its instruction + copied files are unchanged **and every layer before
  it was reused**. Order: base → manifests → install → source.
- `COPY . .` before the install = every code edit reinstalls everything (`Dockerfile.naive`).
- `RUN --mount=type=cache,target=/root/.npm npm ci`: a changed lock reruns the layer but reuses
  downloads. Needs BuildKit (`# syntax=docker/dockerfile:1`); the cache isn't in the image.
- See it: `docker build --progress=plain ...` → look for `CACHED`.
- `.dockerignore` keeps local `node_modules` / `.venv` out of the build context.

## 4. Cold CI: slow, flaky, risky → fixes

| Problem | Why | Fix | Trade-off |
|---|---|---|---|
| Slow | everything downloaded every run into a throwaway container | CI cache keyed on `hashFiles(lock)`; baked image | cache miss = cold; baked image must be rebuilt on lock change |
| Flaky | depends on npmjs/PyPI/Central/GitHub on every run | baked image; proxy registry (Nexus) | someone has to run the mirror |
| Risky | fresh internet code every run; compromised/removed packages | lock + hashes; baked, scanned image; Nexus proxy | still need to scan and update |

- Tag a builder image with the **lock file hash**: `(Get-FileHash package-lock.json).Hash.Substring(0,12)`.
- Gotchas found reading the course workflows: `deps-cold` java job uses Debian's JDK 17 vs a Java 21
  pom (compile fails); `deps-baked` needs `container.credentials` for Nexus; the deps folders go
  under `deps/` in the repo (that's what `working-directory` says).

## 5. Mental model

```
 manifest ──resolve──▶ lock ──download (cache!)──▶ installed folder ──COPY/bake──▶ image
 (intent)              (exact, hashed)              (bytes, never in git)          (reused by CI)
```

---

## 6. My results (fill in)

| | Node | Python | Java |
|---|---|---|---|
| Direct dependencies | 32 (20 + 12 dev) | 11 | 13 |
| Installed packages | ... | ... | ... |
| Size on disk | ... | ... | ... |
| Install, cold | ... | ... | ... |
| Install, warm | ... | ... | ... |

| Docker build | Time | CACHED layers |
|---|---|---|
| layered, first | ... | ... |
| layered, `index.js` edited | ... | ... |
| layered, dependency added | ... | ... |

| CI workflow | npm ci time |
|---|---|
| deps-cold | ... |
| deps-cache (2nd run) | ... |
| deps-baked | ... |

What broke for me and how I fixed it:

- ...
