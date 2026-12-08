# Day 2 homework: answers, in detail

Assignments: `day-02-docker-basics/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day02/`. Run every command
in Git Bash.

Setup, once:

```bash
mkdir -p ~/heyjob-labs/day02 && cd ~/heyjob-labs/day02
cp -r ~/aiops-training/day-02-docker-basics/{python-hello,java-hello,go-hello} .
```

Outputs below are real: Exercises 1–3 from my first pass (in `lifecycle.md`, `sizes.md`,
`cache.md`), Exercise 4's local-registry part captured on 2026-12-08 with Docker 29.9.3.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Container lifecycle log | `lifecycle.md` | ✅ |
| 2 | Three images, compared | `sizes.md` | ✅ |
| 3 | Break and observe the build cache | `cache.md` | ✅ |
| 4 | Registries | `registry.md` | ❌ missing: model answer below; the Docker Hub part needs your account |

---

## Exercise 1: Container lifecycle log

> With `nginx:1.27`, run `hw-web` on host port 8090: curl; logs; exec in and edit `index.html`;
> stop/start + curl; `rm -f`, run again + curl; then repeat with a bind mount so the page survives
> removal. Plus a 3-sentence explanation.

### Solution

```bash
# A. Edit inside the container
docker run -d --name hw-web -p 8090:80 nginx:1.27
curl -s http://localhost:8090 | grep -o '<title>.*</title>'   # <title>Welcome to nginx!</title>
docker logs hw-web                                             # ... "GET / HTTP/1.1" 200 615 ...
docker exec -it hw-web bash
  echo "Hello Zohrab" > /usr/share/nginx/html/index.html
  exit
curl -s http://localhost:8090                                  # Hello Zohrab
docker stop hw-web && docker start hw-web
curl -s http://localhost:8090                                  # Hello Zohrab       ← survived
docker rm -f hw-web
docker run -d --name hw-web -p 8090:80 nginx:1.27
curl -s http://localhost:8090 | grep -o '<title>.*</title>'   # Welcome to nginx!  ← lost

# B. Bind mount
docker rm -f hw-web
mkdir -p site && printf 'Hello Zohrab\n' > site/index.html
docker run -d --name hw-web -p 8090:80 -v "$(pwd)/site:/usr/share/nginx/html:ro" nginx:1.27
docker rm -f hw-web
docker run -d --name hw-web -p 8090:80 -v "$(pwd)/site:/usr/share/nginx/html:ro" nginx:1.27
curl -s http://localhost:8090                                  # Hello Zohrab       ← survived rm
docker rm -f hw-web
```

Prove the mount is what you think:

```bash
docker inspect hw-web --format '{{range .Mounts}}{{.Source}} -> {{.Destination}} ({{.Mode}}){{end}}'
#  /c/.../site -> /usr/share/nginx/html (ro)
```

### The 3 sentences: model answer (same as my `lifecycle.md`)

1. A container is the image's read-only layers plus a thin writable layer, and the `exec` edit to
   `index.html` was written into that writable layer; `stop`/`start` pause and resume the **same**
   container, so the layer and the edit are kept.
2. `docker rm` deletes the container together with its writable layer, so a new container from the
   unchanged `nginx:1.27` image starts with the image's original `index.html`.
3. With a bind mount the page lives in a folder on the host, not in the container, so removing and
   recreating the container doesn't touch it.

### Things to notice

- `-p 8090:80`, not `8090:8090`: the right side is where nginx listens **inside**.
- The nginx image has `bash` but no editor; `echo >` is enough.
- `:ro` matters: the container can't change your host files. The edit-via-exec trick would fail on
  the mounted path with "Read-only file system", which is the point.
- Writing `site/index.html` from PowerShell gives UTF-16 garbage in the browser. Use Git Bash.

---

## Exercise 2: Three images, compared

> Build `hello-py:1.0`, `hello-java:1.0`, `hello-java:jlink`, `hello-go:1.0`; table of size, layer
> count, has-a-shell; paragraph: smallest and why, what you gave up, what you'd choose for a
> production Go service.

### Solution

```bash
cd ~/heyjob-labs/day02
(cd python-hello && docker build -t hello-py:1.0 .)
(cd java-hello   && docker build -t hello-java:1.0 . && docker build -f Dockerfile.jlink -t hello-java:jlink .)
(cd go-hello     && docker build -t hello-go:1.0 .)

for i in hello-py:1.0 hello-java:1.0 hello-java:jlink hello-go:1.0; do
  size=$(docker image inspect $i --format '{{.Size}}')
  layers=$(( $(docker history $i | wc -l) - 1 ))
  shell=$(docker run --rm --entrypoint /bin/sh $i -c 'echo yes' 2>/dev/null || echo no)
  printf '| `%s` | %s MB | %s | %s |\n' "$i" $((size/1000000)) "$layers" "$shell"
done
```

Note the shell test uses **`--entrypoint /bin/sh`**. `docker run hello-go:1.0 sh` would *not*
fail: the Go image uses `ENTRYPOINT`, so `sh` is passed as an argument to `/hello`, which prints
"Hello" and exits 0. Real output:

```bash
docker run --rm hello-go:1.0 sh
#  Hello, world! from Go go1.23.12 on e414054ae1f0                     ← misleading
docker run --rm --entrypoint sh hello-go:1.0 -c 'echo ok'
#  exec: "sh": executable file not found in $PATH                      ← the real answer
```

### `sizes.md` (mine, in this folder)

| Image | Size | Layer count | Has a shell? |
|---|---|---|---|
| `hello-py:1.0` | 177 MB | 14 | yes |
| `hello-java:1.0` | 457 MB | 19 | yes |
| `hello-java:jlink` | 180 MB | 8 | yes |
| `hello-go:1.0` | 2.09 MB | 2 | no |

(A rebuild today shows `hello-java:1.0` at 480 MB: the `eclipse-temurin:21-jre` base got a patch
update. Sizes drift with base images; that's normal.)

### The paragraph: model answer

`hello-go:1.0` is the smallest by far (2 MB, ~90× smaller than the jlink image) because Go compiles
to one static binary (`CGO_ENABLED=0`, stripped with `-s -w`) that needs no interpreter, JVM or
libc, so the final stage can be `FROM scratch` with only that file in it. Python and Java must ship
a runtime plus a Debian/Ubuntu base; jlink trims the JVM to `java.base` (457 → 180 MB) but still
carries Ubuntu. What `scratch` gives up: no shell or tools to debug inside the container, no CA
certificates (outgoing HTTPS fails unless you copy them in), no `/etc/passwd` for a named non-root
user, no timezone data. For a production Go service I'd use `gcr.io/distroless/static`
(`:nonroot`): almost as small, still no shell, but with CA certs, tzdata and a non-root user built
in; debug with logs or `kubectl debug` with a separate toolbox image.

---

## Exercise 3: Break and observe the build cache

> (1) build `hello-py:cache1` twice, save the second log; (2) edit `hello.py`, rebuild as `cache2`;
> (3) add `RUN pip install --no-cache-dir flask==3.0.3` above `COPY hello.py .`, change `hello.py`,
> rebuild; then move it below and repeat. Compare times. Deliverable: `cache.md`.

### Solution

```bash
cd ~/heyjob-labs/day02/python-hello
TIMEFORMAT='%R s'

# (1)
docker build -t hello-py:cache1 . > /dev/null
time docker build --progress=plain -t hello-py:cache1 . 2>&1 | tee build-cache1-2nd.log | grep -c CACHED

# (2)
echo '# edit 1' >> hello.py
time docker build --progress=plain -t hello-py:cache2 . 2>&1 | grep -E 'CACHED|\[[0-9]/'

# (3a) install ABOVE the copy
sed -i 's|^COPY hello.py .|RUN pip install --no-cache-dir flask==3.0.3\nCOPY hello.py .|' Dockerfile
docker build -t hello-py:above . > /dev/null                      # first build installs flask once
echo '# edit 2' >> hello.py
time docker build --progress=plain -t hello-py:above . 2>&1 | grep -A1 'pip install'
#  #7 [3/4] RUN pip install --no-cache-dir flask==3.0.3
#  #7 CACHED                                                         ← survives the code edit

# (3b) install BELOW the copy (the course's py-cache/Dockerfile is exactly this)
git checkout Dockerfile    # or edit by hand: COPY first, then RUN pip install
sed -i 's|^COPY hello.py .|COPY hello.py .\nRUN pip install --no-cache-dir flask==3.0.3|' Dockerfile
docker build -t hello-py:below . > /dev/null
echo '# edit 3' >> hello.py
time docker build --progress=plain -t hello-py:below . 2>&1 | grep -A2 'pip install'
#  #8 [4/4] RUN pip install --no-cache-dir flask==3.0.3
#  #8 4.745 Collecting flask==3.0.3                                  ← re-downloaded and re-installed
```

`--progress=plain` prints every step as text (the default fancy view collapses them), which is what
you want in a log file.

### My numbers (`cache.md`)

| Scenario | Time |
|---|---|
| Rebuild, nothing changed | 14.3 s, every step `CACHED` |
| Edit `hello.py`, no heavy step | 18.6 s |
| Install **above** `COPY`, edit `hello.py` | **18.7 s**, flask `CACHED` |
| Install **below** `COPY`, edit `hello.py` | **34.9–36.8 s**, flask re-runs |

Same edit, about **2× slower** purely from instruction order. The absolute times are inflated by
WSL and image export (Docker 29 also writes an attestation manifest each build); compare relative
numbers.

### The rule: model answer

A layer is reused only if its instruction and inputs are unchanged, and once one layer is rebuilt
every layer after it is rebuilt too. So put things that change rarely (base image, system packages,
the dependency list and its install) at the top, and things that change often (your source code) at
the bottom. In practice: `COPY requirements.txt` → `RUN pip install -r requirements.txt` →
`COPY . .`, which is exactly what the course's `Dockerfile.app` does.

---

## Exercise 4: Registries

> Start `registry:2`, tag and push `hello-go:1.0` and `hello-py:1.0`, prove it with `_catalog`;
> push `hello-py:1.0` to your Docker Hub account; delete the local copies and pull them back from
> each registry. Deliverable: `registry.md`.

### Solution: local registry (real run, 2026-12-08)

```bash
docker run -d --name hw-registry -p 5000:5000 registry:2

for i in go py; do
  docker tag  hello-$i:1.0 localhost:5000/hello-$i:1.0
  docker push localhost:5000/hello-$i:1.0
done
#  d23a7bf870b1: Pushed
#  1.0: digest: sha256:f89e9a4bd4b22245de9cc2ba6502a69bcf07a912fa16ba6963cf78bc58b31175 size: 479
#  e3e428093f5e: Pushed
#  cdbca3336ad3: Pushed
#  1.0: digest: sha256:7401bcd280f8a94d406fb629c66f4228579c1fbec1ad6da70419b1a3f2ea30e9 size: 856

curl -s localhost:5000/v2/_catalog
#  {"repositories":["hello-go","hello-py"]}
curl -s localhost:5000/v2/hello-go/tags/list
#  {"name":"hello-go","tags":["1.0"]}
curl -s localhost:5000/v2/hello-py/tags/list
#  {"name":"hello-py","tags":["1.0"]}
```

Delete locally and pull back. **Remove every tag of the image**, or nothing is really deleted:

```bash
docker rmi localhost:5000/hello-go:1.0
#  Untagged: localhost:5000/hello-go:1.0          ← only a name removed; hello-go:1.0 still holds the layers
docker rmi localhost:5000/hello-go:1.0 hello-go:1.0     # (with both names present)
#  Untagged: localhost:5000/hello-go:1.0
#  Untagged: hello-go:1.0
#  Deleted: sha256:f89e9a4bd4b2...                ← now it's gone
docker pull localhost:5000/hello-go:1.0
#  d23a7bf870b1: Pull complete
#  Digest: sha256:f89e9a4bd4b22245de9cc2ba6502a69bcf07a912fa16ba6963cf78bc58b31175   ← same digest as pushed
docker run --rm localhost:5000/hello-go:1.0
#  Hello, world! from Go go1.23.12 on 7adf1b07dce1
docker tag localhost:5000/hello-go:1.0 hello-go:1.0      # restore the short name for Day 3
```

Do the same for `hello-py`.

### Solution: Docker Hub (your account; I couldn't run this part for you)

```bash
docker login                                         # username + personal access token
docker tag  hello-py:1.0 <your-dockerhub-user>/hello-py:1.0
docker push <your-dockerhub-user>/hello-py:1.0
docker rmi  <your-dockerhub-user>/hello-py:1.0 hello-py:1.0 localhost:5000/hello-py:1.0
docker pull <your-dockerhub-user>/hello-py:1.0
docker run --rm <your-dockerhub-user>/hello-py:1.0  # Hello, world! from Python 3.12.16 on ...
docker tag <your-dockerhub-user>/hello-py:1.0 hello-py:1.0
```

Repo URL: `https://hub.docker.com/r/<your-dockerhub-user>/hello-py`.

### `registry.md`: model answer (template)

```markdown
# Day 2 · Exercise 4: Registries

## Local registry (registry:2 on localhost:5000)
<the commands above>

Catalog:   {"repositories":["hello-go","hello-py"]}
Tags:      {"name":"hello-go","tags":["1.0"]}   {"name":"hello-py","tags":["1.0"]}

Pull-back proof: after deleting every local tag (`Deleted: sha256:f89e9a4b...`), `docker pull
localhost:5000/hello-go:1.0` downloaded the layer and reported the same digest the push printed.

## Docker Hub
Repo: https://hub.docker.com/r/<user>/hello-py
<push / rmi / pull output>

## What I learned
- The image NAME is the address: `localhost:5000/hello-go:1.0` vs `<user>/hello-py:1.0`
  (= docker.io/<user>/hello-py). `docker tag` adds a name; it copies nothing.
- `docker rmi` removes a name; the layers are only deleted when the last name is gone.
- The digest is the image's identity; tags are movable labels.
```

### Things to notice

- **Same digest, push and pull**: the content-addressed digest proves the bytes are identical, no
  matter which registry they came through.
- **Digest vs image ID**: in Docker 29 with the containerd store, the image ID shown by
  `docker images` equals the manifest digest (`f89e9a4bd4b2`). With the classic store they differ.
- **`localhost` is special**: Docker allows plain HTTP only for localhost registries. That's why
  Day 3/7 load images straight into kind (`kind load docker-image`) instead of using a registry.

Clean up: `docker rm -f hw-registry`.
