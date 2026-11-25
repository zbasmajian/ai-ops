# Day 01 – Tools at a glance

One line per tool: what we used it for, and what we liked about it. (See [`tools.md`](tools.md) for the fuller write-up.)

- **Docker Desktop** (29.9.3) — Ran the Docker engine on WSL that hosts the kind node container; liked that once it's healthy everything else "just works," and `./tools/kind start` resumes the cluster with nothing lost.
- **kind** (v0.33.0) — Created the single-node `ai-ops-training` Kubernetes cluster as a Docker container; liked that a real cluster spins up in ~a minute and tears down just as fast.
- **`./tools/kind` wrapper** — One command for `start` / `stop` / `list` / `destroy` of the course cluster; liked that it auto-starts Docker, picks free host ports, and is safe to re-run.
- **kubectl** (v1.37.2) — Inspected and drove the cluster: nodes, pods, namespaces, logs, applying manifests; liked that it's the universal, scriptable interface to everything in Kubernetes.
- **k9s** (v4.3.1) — Browsed the cluster in a terminal UI — contexts, namespaces, pods, logs, describe; liked that the whole cluster is a keystroke away (`:pods`, `l`, `d`) with no long commands to type.
- **lazydocker** — Viewed Docker containers, images, logs and stats, including the `ai-ops-training-control-plane` node; liked that one screen shows every container's status and stop/restart is a single key.
- **jq** (1.8.2) — Filtered and reshaped JSON output from `kubectl` and `docker`; liked turning noisy JSON into exactly the field I wanted on one line.
- **git** (2.56) — Version-controlled the lab work and saved command outputs as a record; liked that each day's evidence is committed and reviewable later.
- **Terminal** (Git Bash / PowerShell) — Ran the tools and captured output with `tee`; liked that `NO_COLOR=1 … | tee file.txt` leaves a clean, reviewable record of every step.
- **Claude Code** — Ran commands, diagnosed failures (missing RBAC binding, stuck WSL, API server not up yet) and explained the output; liked that it explained *why* things failed and checked before doing anything destructive.
