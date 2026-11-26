# LEARNING — kubectl & Kubernetes essentials (Day 3–4)

A reference of the commands and concepts I used in Day 3 (kind + Deployments) and
Day 4 (data services + Postgres), with *what each does* and *why it matters*. Written
for future me.

---

## 1. Core mental model

- **You declare desired state; Kubernetes makes reality match it.** You don't start
  containers by hand — you tell a controller "I want N of these," and it creates,
  recreates, and reschedules Pods to keep that true (self-healing).
- A **container lives exactly as long as its main (PID 1) process.** When that process
  exits — success or failure — the container stops.
- Objects are addressed as **`<type>/<name>`** or `<type> <name>`. A name is unique
  only within a *(type, namespace)*, so you always say the type (a Service and a
  StatefulSet can both be named `postgres`).

---

## 2. Namespaces — the #1 "where did my pod go?" gotcha

`kubectl get pods` only shows the **`default`** namespace. Resources created with
`namespace: data` in their YAML are invisible unless you ask for that namespace.

| Command | Purpose |
|---|---|
| `kubectl get pods` | pods in the **default** namespace only |
| `kubectl -n data get pods` | pods in the `data` namespace (where Postgres lives) |
| `kubectl get pods -A` | pods in **all** namespaces at once |
| `kubectl get pods -A \| grep postgres` | find an object when you forget its namespace |

**Rule:** every Postgres/data-service command needs `-n data`. Drop it and kubectl
looks in `default`, finds nothing, and says "not found."

---

## 3. Resource types, names, and labels (three different things)

- **type** = the kind of object: `pod` (`po`), `deployment` (`deploy`), `statefulset`,
  `service` (`svc`), `pvc`, `namespace` (`ns`). See all: `kubectl api-resources`.
- **name** = `metadata.name` from the YAML. Targets exactly one object. Surgical.
- **label** = a key:value tag (e.g. `app: hello-py`) under `metadata.labels`. Used to
  *select* objects with the `-l` flag; can match **many** objects at once.

```bash
kubectl delete statefulset postgres        # by TYPE + NAME -> one specific object
kubectl delete pod -l app=hello-py         # by LABEL -> every pod carrying that tag
kubectl delete app postgres                # ERROR: "app" is a label key, not a type
```

Why `deploy/hello-py` in `kubectl logs deploy/hello-py`: a Deployment's Pod has a
random suffix (`hello-py-75b5f8d876-48mbh`), so `logs hello-py` (looking for a Pod of
that exact name) fails. `deploy/hello-py` tells kubectl to resolve the Deployment and
stream a managed Pod's logs for you — no need to copy the random suffix.

---

## 4. Workload types — pick by what the program does

| Type | restartPolicy | Use for | If the process exits 0 |
|---|---|---|---|
| **Deployment** | `Always` (fixed) | long-running services (web, API, looping app) | restarted → run-once app loops into **CrashLoopBackOff** |
| **Job** | `Never` / `OnFailure` | run-once tasks (one-shot writers, batch) | treated as **done/success**, no restart |
| **StatefulSet** | `Always` | stateful services needing stable identity + storage (databases) | restarted; keeps its PVC |

Key lesson: a run-once program wrapped in a **Deployment** crash-loops (the Deployment
forces `restartPolicy: Always`, so even a clean exit 0 gets restarted). For "do it once
and stop," use a **Job** (Day 4's one-shot writer Pods use `restartPolicy: Never`).

StatefulSet vs Deployment: a StatefulSet gives stable, numbered Pod names
(`postgres-0`, not a random suffix) and per-Pod PVCs via `volumeClaimTemplates`.

---

## 5. Deployments — apply, status, logs, scale, self-heal (Day 3)

```bash
kubectl apply -f hello-python.yaml              # create/update from desired state
kubectl rollout status deploy/hello-py          # BLOCK until the rollout is healthy/Ready
kubectl logs deploy/hello-py --tail=2           # last 2 log lines from the managed Pod
kubectl scale deploy/hello-py --replicas=3      # change desired count -> 2 more Pods appear
kubectl delete pod -l app=hello-py --wait=false # delete Pods by label, don't block
kubectl get pods -l app=hello-py                # run right after: Pods are already being RECREATED
kubectl scale deploy/hello-py --replicas=1      # back to 1
```

- `--wait=false` returns immediately so you can *catch* Kubernetes recreating the Pods.
- **You can't delete Pods out from under a controller** — it remakes them to match the
  desired count. That's self-healing. To truly stop: scale to 0 or delete the controller.

---

## 6. Images into a kind cluster — build ≠ load ≠ run

| Command | What it does | Creates Pods? |
|---|---|---|
| `docker build -t hello-py-app:1.0 <dir>` | builds the image on the laptop | no |
| `kind load docker-image hello-py-app:1.0 --name ai-ops-training` | copies the image onto the cluster node | **no** |
| `kubectl apply -f <manifest>` | tells Kubernetes to run it | **yes** |

- `kind load` only works while the cluster node is running; `ERROR: no nodes found for
  cluster "ai-ops-training"` means the cluster isn't up — recreate it first
  (`bash ./tools/kind start`).
- The image name in the manifest must match what you loaded, or the Pod sits in
  `ErrImageNeverPull` / `ImagePullBackOff`. `imagePullPolicy: IfNotPresent` (or `Never`)
  tells Kubernetes to use the loaded image and never try a registry.

---

## 7. Secrets, config, and common Pod errors

Pods can inject a Secret as an env var:

```yaml
env:
  - name: PGPASSWORD
    valueFrom:
      secretKeyRef:
        name: db-credentials      # this Secret must exist IN THE SAME NAMESPACE as the Pod
        key: PGPASSWORD
```

```bash
# create the data namespace, then the secrets (same password in both):
kubectl apply -f day-04-.../data/00-namespace.yaml
kubectl -n data create secret generic postgres-credentials --from-literal=POSTGRES_PASSWORD='...'
kubectl create secret generic db-credentials --from-literal=PGPASSWORD='...'   # default ns, next to the writer Pods
```

| Pod status | Usual cause |
|---|---|
| `CreateContainerConfigError` (RESTARTS 0, retrying) | a referenced **Secret/ConfigMap is missing** |
| `ImagePullBackOff` / `ErrImageNeverPull` | image name mismatch or image not loaded into the node |
| `CrashLoopBackOff` | the container's process keeps exiting (often a run-once app in a Deployment) |
| `Completed` | a `restartPolicy: Never` Pod (Job-style) ran once and finished — success |

**Diagnose any Pod:** `kubectl describe pod <name>` → read the **Events** at the bottom;
it states the real reason (e.g. `Error: secret "db-credentials" not found`).

---

## 8. Storage & durability — which object owns the data (Day 4, Exercise 2)

- A **StatefulSet** provisions a **PVC** per Pod from `volumeClaimTemplates`, named
  `<template>-<statefulset>-<ordinal>` → `data-postgres-0`, mounted at the DB's data dir.
- **The PVC owns the data.** Pod and StatefulSet are disposable:
  - delete the **Pod** → recreated, re-mounts the same PVC → data intact.
  - delete the **StatefulSet** → PVC **deliberately survives** → re-apply reconnects → data intact.
  - delete the **PVC** → disk destroyed → new Pod gets a fresh empty volume → **data gone**.
- Deleting a StatefulSet never deletes its PVCs (safety). A PVC in use won't delete
  until its Pod is gone — remove the StatefulSet/Pod first.

```bash
kubectl -n data get pods,statefulset,pvc           # see the whole stateful stack
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select count(*) from greetings;"
kubectl -n data exec postgres-0 -- psql -U app -d app -c "\dt"   # list tables
```

---

## 9. Handy inspection commands

```bash
kubectl get <type> [-n ns] [-A] [-l key=value]   # list
kubectl describe <type>/<name> -n ns             # full detail + Events (first stop for debugging)
kubectl logs <type>/<name> -n ns --tail=N        # logs
kubectl exec <pod> -n ns -- <cmd>                # run a command inside a container
kubectl exec -it <pod> -n ns -- bash             # interactive shell inside a container
kubectl rollout status <type>/<name> -n ns       # wait until healthy
kubectl api-resources                            # every resource type + its short alias
```

---

## 10. Windows / kind gotchas hit along the way

- **File encoding:** PowerShell `>` and `Out-File` write **UTF-16-with-BOM**. Capturing
  `kubectl ... > rows.txt` in PowerShell produces a garbled file on GitHub. Fix: convert
  with `iconv -f UTF-16 -t UTF-8`, or capture from Git Bash (`printf`/`>` there is UTF-8).
- **Shared folder mount:** kind's `extraMounts.hostPath` on Windows wants a mixed path
  (`C:/Users/you/...`, forward slashes + drive letter), produced by `cygpath -m "$HOME"`.
  Use the generated `kind-config.local.yaml` (placeholder filled), not the template.
- **Docker must be running** before `kind load` or `./tools/kind start`.
