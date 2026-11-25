# Day 2 · Exercise 1 — Container lifecycle log

Image: `nginx:1.27` · Container: `hw-web` · Host port: `8090` → container `80`
Run from `day-02-docker-basics/` in Git Bash (so `$(pwd)` and UTF-8 file writes behave).

The goal: show that an edit made **inside** a container survives `stop`/`start` but is lost on `rm`, and that the same edit backed by a **bind mount** survives `rm` because it lives on the host.

---

## Part A — edit inside the container (no mount)

### A1. Run nginx
```bash
docker run -d --name hw-web -p 8090:80 nginx:1.27
# 202d59719c87d264363973396c3dc3ea4c95baa75fbf0908c57a0ef2f824157e
```

### A2. Curl — default page
```bash
curl -s http://localhost:8090 | grep -o '<title>.*</title>'
# <title>Welcome to nginx!</title>
```

### A3. Read the logs
```bash
docker logs hw-web
# 2026/11/25 05:29:44 [notice] 1#1: start worker process 33
# 172.17.0.1 - - [25/Nov/2026:05:29:44 +0000] "GET / HTTP/1.1" 200 615 "-" "curl/8.23.0" "-"
```

### A4. Exec **into** the container and edit the served page
```bash
docker exec -it hw-web bash
# now INSIDE the container (prompt like root@202d59719c87:/#):
echo "Hello Zohrab" > /usr/share/nginx/html/index.html
exit
```
(nginx:1.27 ships no editor, so `echo >` writes the file; use `-it ... bash` to actually "exec in".)

### A5. Curl — the edit is live
```bash
curl -s http://localhost:8090
# Hello Zohrab
```

### A6–A7. Stop, start, curl — **edit survives**
```bash
docker stop hw-web      # hw-web
docker start hw-web     # hw-web
curl -s http://localhost:8090
# Hello Zohrab        <-- survived stop/start (same container)
```

### A8–A9. Remove, re-run from the image, curl — **edit is gone**
```bash
docker rm -f hw-web
docker run -d --name hw-web -p 8090:80 nginx:1.27
curl -s http://localhost:8090 | grep -o '<title>.*</title>'
# <title>Welcome to nginx!</title>   <-- edit lost after rm + recreate
```

---

## Part B — bind mount (file lives on the host)

### B1. Cleanup + create the host folder and file
```bash
docker rm -f hw-web
mkdir -p site
printf 'Hello Zohrab\n' > site/index.html   # UTF-8 (NOT PowerShell '>', which writes UTF-16)
```

### B2–B4. Run with the bind mount, confirm, curl
```bash
docker run -d --name hw-web -p 8090:80 -v "$(pwd)/site:/usr/share/nginx/html:ro" nginx:1.27
docker inspect hw-web --format '{{range .Mounts}}{{.Source}} -> {{.Destination}} ({{.Mode}}){{end}}'
# /c/Workspace/aiops-training/day-02-docker-basics/site -> /usr/share/nginx/html (ro)
curl -s http://localhost:8090
# Hello Zohrab
```

### B5–B6. Remove, re-run with the same mount, curl — **edit survives**
```bash
docker rm -f hw-web
docker run -d --name hw-web -p 8090:80 -v "$(pwd)/site:/usr/share/nginx/html:ro" nginx:1.27
curl -s http://localhost:8090
# Hello Zohrab        <-- survived rm, because the file is on the host, not in the container
```

### B7. Cleanup
```bash
docker rm -f hw-web   # removed hw-web
```

---

## Why the edit survived `stop`/`start` but not `rm`

1. A running container adds a thin **writable layer** on top of the read-only image, and the in-container edit to `index.html` lived in that layer; `docker stop`/`start` only pause and resume the **same** container, so its writable layer — and the edit — is kept.
2. `docker rm` **deletes the container and its writable layer**, so running a new container from the unchanged `nginx:1.27` image brings back the image's original `index.html` and the edit is gone.
3. With a **bind mount**, the page is served from a folder on the host (`site/`) rather than the container's writable layer, so removing and recreating the container leaves the host file untouched and the edit persists.

---

## Gotchas hit along the way

- **Port:** nginx listens on `80` inside the container — map `-p 8090:80`, not `8090:89`.
- **Name conflict:** container names are unique; `docker rm -f hw-web` before re-running avoids `Conflict. The container name "/hw-web" is already in use`.
- **File encoding:** write `index.html` from Git Bash (`printf`/`echo`), which is UTF-8. PowerShell's `>` / `Out-File` default to UTF-16-with-BOM, which nginx serves verbatim and renders as `��H e l l o …`.
- **Mount path:** `$(pwd)/site` is relative to where you run `docker run`; create `site/` and launch from the **same** directory, and confirm with `docker inspect … .Mounts`.
