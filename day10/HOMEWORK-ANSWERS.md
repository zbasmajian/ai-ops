# Day 10 homework: answers, in detail

Assignments: `day-10-local-platform/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day10/`.

I deployed the whole platform on 2026-12-08 (Forgejo 11, Runner v6.4.0, Nexus 3.99.1 CE) and ran
Exercises 2, 3 and 5 for real; the outputs below are from that run. Exercise 4 is **not run**: Nexus
CE refuses uploads until Sonatype's licence (EULA) is accepted, and that's for you to accept. The
answer gives the exact commands and what to record. I deleted the `platform` namespace afterwards.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Diagram it | `platform.md` | ✅ (your diagram, now committed; one small correction below) |
| 2 | Issue to commit | screenshots/notes | ❌ none yet. Model answer + my real run below |
| 3 | Break the runner | notes + the 1000-repos answer | ❌ none yet. Model answer + my real run below |
| 4 | Everything in Nexus | three listings | ❌ needs the EULA accepted first. Commands below |
| 5 | Backups | notes | ❌ none yet. Model answer below |

Suggested files for the missing ones: `issue-to-commit.md`, `runner.md`, `nexus.md`, `backups.md`.

---

## Exercise 1: Diagram it

> Draw (mermaid in `platform.md`) the platform you built, including the two names for Nexus. One
> sentence per box on its corporate equivalent.

### Solution

Your `platform.md` already answers it well: a mermaid flowchart (laptop → Traefik → Forgejo; runner
↔ Forgejo; runner → Nexus; laptop → Nexus), a table of the two Nexus names, and a "corporate
equivalent" table per box.

### Check against today's run

- ✅ The two names: inside `nexus.platform.svc.cluster.local:8081/:5000`, outside
  `localhost:30081/:30500`. Exactly what I used.
- ✅ The runner clones from the **inside** Forgejo name: the job log says
  `git remote add origin http://forgejo.platform.svc.cluster.local:3000/labadmin/hello-apps`.
- One fix: the arrow "forgejo → runner: queues Actions job". The runner **polls** Forgejo; Forgejo
  never calls the runner. The arrow should point runner → Forgejo ("polls for jobs"). This is the
  reason Exercise 3 behaves the way it does.
- Worth adding: Forgejo has **two** names too (`forgejo.platform.svc.cluster.local:3000` inside,
  `forgejo.localhost:8080` outside), and you see the inside one leak out in clone URLs and in
  the "Create a new pull request" link after `git push`.

---

## Exercise 2: Issue to commit

> Open an issue ("Add /healthz test"), make a branch, commit a change that references it (`Fixes
> #2`), push, and open a pull request in the UI.

### Solution

1. UI: `hello-apps` → **Issues → New issue** → title "Add /healthz test" → **Create**. Note its
   number.
2. Locally:

   ```bash
   git checkout -b add-healthz-test
   # add a test for /healthz, e.g. in tests/test_api.py:
   #   def test_healthz(client): assert client.get("/healthz").get_json() == {"status": "ok"}
   git add tests && git commit -m "Add /healthz test

   Fixes #1"                                       # use YOUR issue number
   git push forgejo add-healthz-test
   ```

3. UI: **Pull requests → New pull request**, `add-healthz-test` → `main` → **Create**.
4. Optional, to see the payoff: **Merge**, then open the issue.

### Proof (my run, done through the API with the same effect)

```
issue #1  "Add /healthz test"
git commit  1f6e415 Add /healthz test   (message body: "Fixes #1")
git push   remote: Create a new pull request for 'add-healthz-test':
           remote:   http://forgejo.platform.svc.cluster.local:3000/labadmin/hello-apps/compare/main...add-healthz-test
PR #2  open  add-healthz-test -> main  mergeable=true
issue #1 timeline: commit_ref (the commit mentions it), pull_ref (the PR mentions it)
Actions: run 2  success  add-healthz-test  1f6e415   (the branch push triggered the workflow)
merge PR #2 → HTTP 200 → issue #1 state: closed
```

### Things to notice

- **Issues and PRs share one counter.** My issue was #1, so the PR became #2. The homework says
  `Fixes #2` because in the lesson's repo an earlier issue already used #1. Use your own number.
- `Fixes` / `Closes` / `Resolves #N` closes the issue **when the commit reaches the default
  branch** (the merge), not when you push the branch.
- The push suggestion link uses the inside hostname; swap in `forgejo.localhost:8080`.
- The workflow ran on the branch too (`on: [push]`). That's CI on every PR before merge.

---

## Exercise 3: Break the runner

> Scale the runner to zero, push a commit, observe the run waits; scale it back and watch it pick
> the job up. Explain what a queue of waiting jobs looks like at 1000 repos.

### Solution

```bash
kubectl -n platform scale deploy/forgejo-runner --replicas=0
git commit --allow-empty -m "trigger CI" && git push forgejo main
# UI → Actions: the run shows "Waiting", hint "No matching online runner with label: docker"
kubectl -n platform scale deploy/forgejo-runner --replicas=1
kubectl -n platform logs deploy/forgejo-runner -c runner -f      # watch it take the task
```

### Proof (my run: the push was the PR #2 merge)

```
11:15:50  runner at 0 replicas; merge pushes de6f80f to main
          Actions page: "Waiting" ... "No matching online runner with label: docker"
          /api/v1/.../actions/tasks: still only runs 1 and 2 (a waiting run has no task yet)
11:16:22  kubectl scale ... --replicas=1
11:17:17  runner: kind-runner ... declared successfully       (re-registered: /data is an emptyDir)
11:17:20  task 3 repo is labadmin/hello-apps ...              (picked up 3 s later)
11:21:40  run 3 success main de6f80f                          (4 min: node:20-bookworm pulled again)
```

### At 1000 repos: model answer

- **What it looks like:** nothing turns red. Pipelines don't fail, they sit in "Waiting". Developers
  see "my CI is slow" in a thousand separate places; merges stall; people re-push, which adds more
  jobs. The queue length grows while every dashboard that counts *failures* stays green.
- **The arithmetic:** 1000 repos × ~10 pushes/day × ~5 min/job ≈ 50,000 job-minutes/day ≈ 35
  runners busy all day *on average*, but pushes cluster in working hours, so peak demand is 3–5×
  that. With `capacity: 1` and one runner, the queue would be days long.
- **What a real platform does:**
  - **Measure the queue:** queue length and *time-to-start* per label are the key metrics, with an
    alert ("a `docker` job has waited > 10 min").
  - **Autoscale runners on queue depth** (GitHub's Actions Runner Controller, GitLab runner
    autoscaler, KEDA), with a minimum warm pool.
  - **Separate pools by label** (small/large/GPU, per team) so one team's 2-hour builds don't block
    everyone's 1-minute lint.
  - **Make jobs cheap to start:** cache images on persistent disks (today's 26 s vs 4 min), cancel
    superseded runs on the same branch, set concurrency limits per repo.
  - **Watch for label mismatches:** a typo in `runs-on` waits forever, just like zero runners.

---

## Exercise 4: Everything in Nexus

> List the image, jar and wheel you published using `/service/rest/v1/components` and record the three
> listings.

### Status

Not run. My Nexus (3.99.1 CE) had the three hosted repositories (`docker-hosted`, `maven-releases`,
`pypi-hosted`, created by `nexus-repos.sh`), but every upload attempt returned:

```
You must accept the End User License Agreement (EULA) through the onboarding wizard or REST API
before proceeding. See https://links.sonatype.com/products/nxrm3/docs/ce-onboarding for details.
```

### Solution (after you accept the EULA)

The full commands are in TUTORIAL Steps 7–8. In short:

```bash
# realm for docker login (once)
curl -u "admin:$NEXUS_PASSWORD" -X PUT -H 'Content-Type: application/json' \
  -d '["NexusAuthenticatingRealm","DockerToken"]' http://localhost:30081/service/rest/v1/security/realms/active
# image
docker login localhost:30500 -u admin
docker tag hello-py-app:1.1 localhost:30500/hello-py-app:1.1 && docker push localhost:30500/hello-py-app:1.1
# jar: mvn deploy:deploy-file ... -Durl=http://host.docker.internal:30081/repository/maven-releases/
# wheel: python -m build && twine upload --repository-url http://host.docker.internal:30081/repository/pypi-hosted/ dist/*

# the three listings
for r in docker-hosted maven-releases pypi-hosted; do
  echo "== $r"
  curl -s -u "admin:$NEXUS_PASSWORD" "http://localhost:30081/service/rest/v1/components?repository=$r" \
    | jq -r '.items[] | "\(.group // "-")  \(.name)  \(.version)  \([.assets[].path] | join(", "))"'
done > nexus.md
```

### What you should see (expected shape: not captured, since I did not publish)

```
== docker-hosted
-  hello-py-app  1.1  v2/hello-py-app/manifests/1.1, v2/-/blobs/sha256:...
== maven-releases
com.example  hello-java-app  1.0.0  com/example/hello-java-app/1.0.0/hello-java-app-1.0.0.jar, ....pom, ....sha1, ....md5
== pypi-hosted
-  hello-greeter  0.1.0  packages/hello-greeter/0.1.0/hello_greeter-0.1.0-py3-none-any.whl
```

One API, three formats: each **component** (name + version) has **assets** (the files). That's
the point of a single registry: one place to search, secure, back up and clean up.

### Things to notice

- If `.items` is empty, check `continuationToken`: the API pages results.
- Docker needs its own port per repository (`:5000` → `30500`), Maven and PyPI share 8081 under
  `/repository/<name>/`.
- No password in files: `NEXUS_PASSWORD` from the environment, `settings.xml` reads
  `${env.NEXUS_PASSWORD}`, twine reads `TWINE_PASSWORD`.

---

## Exercise 5: Backups

> Find where Forgejo and Nexus keep their data (`kubectl -n platform get pvc`) and write down what
> you would back up in a real company, and how often.

### Proof (my run)

```
NAME           STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS
forgejo-data   Bound    pvc-f1969139-5eb4-4f33-a14f-6f488e760ef4   2Gi        RWO            standard
nexus-data     Bound    pvc-93d6e650-0eda-4aea-8352-9304c19c7f9b   5Gi        RWO            standard

PV paths (inside the kind node container), reclaim policy Delete:
/var/local-path-provisioner/pvc-f1969139-..._platform_forgejo-data
/var/local-path-provisioner/pvc-93d6e650-..._platform_nexus-data

Forgejo /var/lib/gitea:  data/ 2.1M (gitea.db = SQLite)  git/ 348K (repositories/labadmin/hello-apps.git)
                         indexers/ 112K  actions_log/ 40K  queues/ 36K  jwt/ 8K  packages/ ...
Nexus /nexus-data:       db/ 4.2M  log/ 1.1M  blobs/ 1.0M  tmp/ 68K  etc/ 20K  keystores/ 16K
```

### What to back up, and how often: model answer

| What | Why | How often | How |
|---|---|---|---|
| **Forgejo git repositories** (`git/repositories/`) | the source code; the thing you can't lose | continuously replicated + nightly | repo mirroring to a second site, plus nightly `forgejo dump` / volume snapshots |
| **Forgejo database** (`data/gitea.db` here; Postgres in a company) | users, permissions, issues, PRs, reviews, CI history | DB: point-in-time recovery (WAL archiving, minutes) + nightly full | `pg_dump`/PITR; never copy a live SQLite file, use `forgejo dump` or stop first |
| Forgejo `jwt/`, config, secrets | keys that sign sessions/tokens; config to rebuild | on change | in git (config) + secret manager (keys) |
| **Nexus `blobs/`** (artifact bytes) | released artifacts that deploys pull | nightly | object-storage blob store with versioning/replication (S3), or snapshots |
| **Nexus `db/`** | repo config, users, which blob is which component | nightly, **together with blobs** | Nexus's own "export databases" task, then blobs; restore needs both from the same moment |
| Actions logs/artifacts, indexers, queues, Nexus `log/`, `tmp/` | rebuildable or disposable | not backed up (or short retention) | — |
| Proxy repositories' caches (Maven Central / Docker Hub mirrors) | re-downloadable | not backed up | — |

And beyond the files:

- **Test the restore** (quarterly at least): a backup you never restored is a hope.
- **Off-site and immutable** copies (another region, object lock): protection from ransomware and
  "oops, deleted the namespace".
- **Targets:** source code and the DB: RPO minutes, RTO hours. Released artifacts: RPO a day (they
  can be rebuilt from git tags, but slowly and maybe not byte-identical).
- In this lab, the danger is concrete: **reclaim policy `Delete` + volumes inside the kind node**
  means `kubectl delete ns platform` or `kind delete cluster` erases everything, with no backup.
  (That's what I did after the run, on purpose.)
