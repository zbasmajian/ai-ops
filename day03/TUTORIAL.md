# Day 3 tutorial: your apps on Kubernetes with kind

## Purpose

Run your three apps on Kubernetes and learn the core objects by breaking them on purpose. Deployments, Pods and volumes are the everyday vocabulary of any team that runs on Kubernetes; reading a failing pod quickly is one of the most useful skills you can have.

**By the end of this day you can:**

- load local images into kind and run them as Deployments
- read a Deployment manifest line by line
- scale, watch Kubernetes self-heal, and diagnose the classic failures (CrashLoopBackOff, ImagePullBackOff, Pending)
- choose between emptyDir, PersistentVolumeClaim and hostPath, and know what survives what

A step-by-step walkthrough you can do from zero on a fresh machine. Every file is explained line by
line, every command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 + Git Bash, kind v0.33.0, kubectl
v1.37.2, Kubernetes v1.37.0. Deployments, failures, scaling, self-healing, emptyDir and PVC outputs
below are real (run in a scratch namespace `day03-lab`, since deleted). The shared-folder and
stop/destroy outputs are from the lesson and my first pass. Pod names, IPs and times will differ.

**Time:** about 2 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A cluster with a shared folder](#step-1-a-cluster-with-a-shared-folder)
  - [Step 2. Get your images into the cluster](#step-2-get-your-images-into-the-cluster)
  - [Step 3. The wrong way first: a one-shot program in a Deployment](#step-3-the-wrong-way-first)
  - [Step 4. A Deployment, line by line](#step-4-a-deployment-line-by-line)
  - [Step 5. Run all three apps](#step-5-run-all-three-apps)
  - [Step 6. Scale and self-heal](#step-6-scale-and-self-heal)
  - [Step 7. Three classic failures and how to read them](#step-7-three-classic-failures)
  - [Step 8. Volumes: emptyDir, PVC, hostPath](#step-8-volumes-emptydir-pvc-hostpath)
  - [Step 9. What survives what](#step-9-what-survives-what)
- [Part D: Stop, resume, clean up](#part-d-stop-resume-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 1 done (Docker Desktop, kind, kubectl, the `./tools/kind` script).
- Day 2 done: the images `hello-py:1.0`, `hello-java:1.0`, `hello-go:1.0` exist locally
  (`docker images | grep hello`). If not:
  ```bash
  docker build -t hello-py:1.0   day-02-docker-basics/python-hello
  docker build -t hello-java:1.0 day-02-docker-basics/java-hello
  docker build -t hello-go:1.0   day-02-docker-basics/go-hello
  ```
- Git Bash, from the repo root. Copy the manifests you'll edit into your labs folder:
  ```bash
  mkdir -p ~/heyjob-labs/day03/k8s
  cp day-03-kind-kubernetes/k8s/hello-{python,java,go}.yaml ~/heyjob-labs/day03/k8s/
  ```

---

# Part B: The ideas

## B1. What Kubernetes does

You write down **what you want** ("1 copy of hello-py, with these env vars"). Kubernetes
**continuously** makes reality match: it starts the container, restarts it if it dies, recreates
it if someone deletes it, places it on a node with room. That loop, desired state vs actual state,
is the whole idea. You don't run containers; you declare them.

```
 you ──kubectl apply──▶ API server ──stores──▶ etcd ("desired: 1 hello-py")
                            ▲
       controllers watch ───┘── "actual: 0" → create a pod
       scheduler ───────────── "pod has no node" → pick one
       kubelet (on the node) ─ "a pod is assigned to me" → start its containers, report status
```

## B2. Objects you meet today

| Object | One line |
|---|---|
| **Pod** | one or more containers that share an IP and volumes; the unit Kubernetes runs. Pods are disposable |
| **Deployment** | "keep N pods like this template running"; replaces dead pods, rolls out new versions |
| **ReplicaSet** | the Deployment's helper that counts pods. One per template version (the hash in pod names) |
| **Namespace** | a folder for objects: `default`, `kube-system`, later `apps`, `data` ... |
| **Volume** | storage mounted into a pod's containers: `emptyDir`, `hostPath`, `persistentVolumeClaim`, ... |
| **PVC / PV** | a PersistentVolumeClaim asks for storage; a PersistentVolume is the storage that satisfies it |
| **StorageClass** | how PVs are made on demand. kind's `standard` = a folder on the node (local-path) |

## B3. Reading a pod name

```
hello-py-75b5f8d876-cnfkh
└──┬───┘ └───┬────┘ └─┬─┘
Deployment  ReplicaSet  random pod suffix
            (hash of the pod template: changes when you change the template)
```

---

# Part C: The walkthrough

## Step 1. A cluster with a shared folder

Today's cluster has one extra: a folder on your laptop appears inside the kind node at `/shared`,
so pods can read/write files you can open in your editor.

File: `day-03-kind-kubernetes/k8s/kind-config.yaml`

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: ai-ops-training                     # same name ./tools/kind uses, so its stop/start/destroy keep working
nodes:
  - role: control-plane                   # one node: control plane AND worker
    kubeadmConfigPatches:                 # extra settings for kubeadm, which kind uses to build the node
      - |
        kind: InitConfiguration
        nodeRegistration:
          kubeletExtraArgs:
            node-labels: "ingress-ready=true"   # a label Day 7's Traefik uses to find this node
    extraPortMappings:                    # Docker port publishing: laptop port → node container port
      - containerPort: 80                 #   ingress HTTP  (Day 7)
        hostPort: 8080
      - containerPort: 443                #   ingress HTTPS (Day 7)
        hostPort: 8443
      - containerPort: 30090              #   NodePorts for later days
        hostPort: 30090
      # ... 30500, 30300, 30081
    extraMounts:                          # Docker bind mount: laptop folder → node container folder
      - hostPath: __SHARED_DIR__          #   placeholder, replaced by sed below
        containerPath: /shared
```

Both `extraPortMappings` and `extraMounts` become Docker `-p`/`-v` options on the node container.
Docker can only set those when a container is **created**, so changing them means recreating the
cluster.

Fill in the placeholder. On **Windows (Git Bash)** Docker needs a `C:/...` style path, which
`cygpath -m` produces:

```bash
export SHARED_DIR="$(cygpath -m "$HOME")/kind-shared"     # → C:/Users/<you>/kind-shared
# macOS/Linux:  export SHARED_DIR="$HOME/kind-shared"
mkdir -p "$SHARED_DIR"
sed "s|__SHARED_DIR__|$SHARED_DIR|" day-03-kind-kubernetes/k8s/kind-config.yaml \
  > ~/heyjob-labs/day03/kind-config.local.yaml
grep hostPath ~/heyjob-labs/day03/kind-config.local.yaml
#      - hostPath: C:/Users/<you>/kind-shared
```

`sed "s|A|B|"` replaces A with B; `|` is used as the separator because the path contains `/`.
Write the result to your labs folder, **not** over the course file (otherwise the placeholder is gone
for good, which is what happened in my clone).

Recreate the cluster with it:

```bash
./tools/kind destroy                                       # ⚠️ deletes everything in the current cluster
kind create cluster --config ~/heyjob-labs/day03/kind-config.local.yaml
./tools/kind start                                         # resumes it, writes ports.env, deploys busybox
echo "hi from the host" > "$SHARED_DIR/host.txt"
docker exec ai-ops-training-control-plane cat /shared/host.txt
#  hi from the host
```

Check the mount is really there:

```bash
docker inspect ai-ops-training-control-plane --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}'
#  C:\Users\<you>\kind-shared -> /shared          ← present
#  /lib/modules -> /lib/modules
```

> If `/shared` is missing from that list, the cluster was created from a config without
> `extraMounts` (for example Day 7's). Pods using `hostPath: /shared` then fail with
> `hostPath type check failed: /shared is not a directory`. Recreate with the Day 3 config.

## Step 2. Get your images into the cluster

The cluster runs its own containerd **inside** the node container. It can't see the images in
your Docker Desktop. Copy them in:

```bash
kind load docker-image hello-py:1.0   --name ai-ops-training
kind load docker-image hello-java:1.0 --name ai-ops-training
kind load docker-image hello-go:1.0   --name ai-ops-training
#  Image: "hello-py:1.0" with ID "sha256:7401bcd2..." not yet present on node "ai-ops-training-control-plane", loading...

docker exec ai-ops-training-control-plane crictl images | grep hello
#  docker.io/library/hello-py     1.0   7401bcd280f8a   ...
```

`kind load` = `docker save` (image → tar) + `ctr import` inside the node. Note the name became
`docker.io/library/hello-py:1.0`: that's the full form of a short Docker Hub name.

Images you **didn't** load (like `busybox:1.36`) are pulled from Docker Hub by the node itself,
which needs internet.

## Step 3. The wrong way first

File: `day-03-kind-kubernetes/k8s/hello-python-oneshot.yaml` runs `hello-py:1.0` with no
`LOOP_SECONDS`, so `hello.py` prints one line and **exits**.

```bash
kubectl apply -f day-03-kind-kubernetes/k8s/hello-python-oneshot.yaml
kubectl get pods -w              # -w = watch; Ctrl+C to stop
#  hello-oneshot-7bfc49f898-sj9p2   0/1   Completed          1 (2s ago)    10s
#  hello-oneshot-7bfc49f898-sj9p2   0/1   CrashLoopBackOff   1 (5s ago)    13s
#  hello-oneshot-7bfc49f898-sj9p2   0/1   Completed          2 (17s ago)   25s
#  ...                                    CrashLoopBackOff   3 (20s ago)   50s
kubectl logs deploy/hello-oneshot
#  Hello, world! from Python 3.12.16 on hello-oneshot-7bfc49f898-sj9p2
kubectl describe pod -l app=hello-oneshot | grep -E 'State|Reason|Exit Code|BackOff'
#      State:          Terminated
#        Reason:       Completed
#        Exit Code:    0                     ← it did NOT fail. It finished.
#    Warning  BackOff  49s (x3 over 92s)  kubelet  Back-off restarting failed container hello ...
kubectl delete -f day-03-kind-kubernetes/k8s/hello-python-oneshot.yaml
```

Why: a Deployment's pods have `restartPolicy: Always`. "Always" means a container that **exits for
any reason**, even success, is restarted. Restarted too often → the kubelet waits longer each time
(10 s, 20 s, 40 s ... up to 5 min): **CrashLoopBackOff**. The status flips between `Completed` (it
just exited) and `CrashLoopBackOff` (waiting before the next try).

**Lesson:** Deployments are for programs that run forever (servers, workers). Programs that should
run once and finish belong in a **Job** (Day 5).

## Step 4. A Deployment, line by line

File: `day-03-kind-kubernetes/k8s/hello-python.yaml`

```yaml
apiVersion: apps/v1                  # API group "apps", version v1 (where Deployments live)
kind: Deployment
metadata:
  name: hello-py                     # unique per namespace and kind
  labels:
    app: hello-py                    # a label on the Deployment itself (for humans/tools)
spec:
  replicas: 1                        # how many pods to keep running
  selector:
    matchLabels:
      app: hello-py                  # which pods this Deployment owns: those with label app=hello-py
  template:                          # the pod to create; everything below is a pod spec
    metadata:
      labels:
        app: hello-py                # MUST match the selector above, or the API rejects it
    spec:
      containers:
        - name: hello-py             # container name inside the pod (kubectl logs -c <name>)
          image: hello-py:1.0
          imagePullPolicy: IfNotPresent   # use the loaded image; only pull if it's missing
          env:
            - name: NAME
              value: "world"         # (put your own name in your copy)
            - name: LOOP_SECONDS
              value: "5"             # ← THE FIX: print every 5 s forever, so the process never exits
```

**Labels and selectors** are how Kubernetes connects things. The Deployment doesn't keep a list of
its pods; it asks "which pods have `app=hello-py`?" Services (Day 6) find pods the same way.

**`imagePullPolicy`**: `IfNotPresent` uses a local image if there is one. If you omit the field,
the default depends on the tag: `:latest` (or no tag) → `Always`, anything else → `IfNotPresent`
(`kubectl explain pod.spec.containers.imagePullPolicy` says exactly this). With `Always`, a loaded
image that doesn't exist in any registry gives `ErrImagePull`.

**Env values are strings**: `"5"` in quotes. A bare `5` is a YAML number, and the API rejects it.

## Step 5. Run all three apps

```bash
kubectl apply -f ~/heyjob-labs/day03/k8s/hello-python.yaml \
              -f ~/heyjob-labs/day03/k8s/hello-java.yaml \
              -f ~/heyjob-labs/day03/k8s/hello-go.yaml
#  deployment.apps/hello-py created
#  deployment.apps/hello-java created
#  deployment.apps/hello-go created
kubectl rollout status deploy/hello-py        # waits until the new pods are running
kubectl get deploy,pods -o wide
#  deployment.apps/hello-go     1/1   1   1   4m20s   hello-go     hello-go:1.0     app=hello-go
#  deployment.apps/hello-java   1/1   1   1   4m20s   hello-java   hello-java:1.0   app=hello-java
#  deployment.apps/hello-py     1/1   1   1   4m21s   hello-py     hello-py:1.0     app=hello-py
#  pod/hello-go-6dc7f78fb5-42s7w   1/1   Running   0   4m18s   10.244.0.11   ai-ops-training-control-plane
kubectl logs -l app=hello-go --tail=3
#  Hello, Zohrab! from Go go1.23.12 on hello-go-6dc7f78fb5-42s7w
#  Hello, Zohrab! from Go go1.23.12 on hello-go-6dc7f78fb5-42s7w
#  Hello, Zohrab! from Go go1.23.12 on hello-go-6dc7f78fb5-42s7w
```

| Column | Meaning |
|---|---|
| `READY 1/1` | ready pods / wanted pods |
| `UP-TO-DATE` | pods running the latest template |
| `AVAILABLE` | ready for at least `minReadySeconds` (0 here) |
| `-o wide` | adds pod IP, node, and for Deployments the containers/images/selector |

`kubectl apply` is **declarative**: run it again with an edited file and Kubernetes changes only
what differs (`configured`), or nothing (`unchanged`). Change an env value and apply: you'll see a
new ReplicaSet hash in the pod name, because the template changed.

`kubectl logs -l app=X` = logs of every pod with that label (default: last 10 lines each).
`kubectl logs deploy/X` = logs of one of the Deployment's pods.

## Step 6. Scale and self-heal

```bash
kubectl scale deploy/hello-py --replicas=3
kubectl get pods -l app=hello-py
#  hello-py-75b5f8d876-9cqlj   1/1   Running   0   25s
#  hello-py-75b5f8d876-cnfkh   1/1   Running   0   3m25s
#  hello-py-75b5f8d876-h2489   1/1   Running   0   25s
kubectl delete pod -l app=hello-py --wait=false       # delete ALL of them; don't wait
kubectl get pods -l app=hello-py
#  hello-py-75b5f8d876-64p96   1/1   Running       0   24s     ← new
#  hello-py-75b5f8d876-9cqlj   1/1   Terminating   0   57s     ← old, shutting down
#  hello-py-75b5f8d876-bj65x   1/1   Running       0   25s     ← new
#  hello-py-75b5f8d876-cnfkh   1/1   Terminating   0   3m57s
#  hello-py-75b5f8d876-h2489   1/1   Terminating   0   57s
#  hello-py-75b5f8d876-tn5b8   1/1   Running       0   23s     ← new
kubectl scale deploy/hello-py --replicas=1
```

You deleted three pods; the ReplicaSet saw "want 3, have 0" and created three new ones while the
old ones were still terminating. Pods are cattle: never fix one by hand, fix the template.

> `kubectl scale` changes the live object only. Your YAML still says `replicas: 1`, and the next
> `kubectl apply` puts it back. Git is the source of truth; `scale` is for experiments.

## Step 7. Three classic failures

Make a copy of a Deployment, break it, read the symptoms. The diagnosis tool is always the same:
`kubectl get pods` for the **status**, then `kubectl describe pod` and read **Events** at the
bottom.

### 7.1 `ImagePullBackOff`: wrong tag

Change `image: hello-py:1.0` to `hello-py:9.9` (and the name/labels to `hello-badtag`), apply:

```bash
kubectl get pods
#  hello-badtag-95577fd9-xbc6k   0/1   ErrImagePull       0   14s
#  hello-badtag-95577fd9-xbc6k   0/1   ImagePullBackOff   0   2m52s
kubectl describe pod -l app=hello-badtag | grep -E 'Failed|Back-off'
#  Failed to pull image "hello-py:9.9": failed to resolve reference "docker.io/library/hello-py:9.9":
#    pull access denied, repository does not exist or may require authorization
#  Error: ImagePullBackOff
```

`hello-py:9.9` isn't on the node, so (`IfNotPresent`) the kubelet tries Docker Hub as
`docker.io/library/hello-py:9.9`, which doesn't exist. `ErrImagePull` = the attempt just failed;
`ImagePullBackOff` = waiting longer between attempts. "pull access denied" is misleading: Docker
Hub says that for both "private" and "doesn't exist".

### 7.2 `CrashLoopBackOff`: one-shot program

Step 3. Key lines: `Exit Code: 0`, `Back-off restarting failed container`. For a *real* crash the
exit code is non-zero, and `kubectl logs <pod> --previous` shows the output of the crashed run.

### 7.3 `Pending`: asks for more than exists

Add to the container:

```yaml
          resources:
            requests:
              cpu: "100"          # 100 whole CPUs
```

```bash
kubectl get pods
#  hello-greedy-7f6cf594b8-fqb9d   0/1   Pending   0   13s       ← no IP, no node
kubectl describe pod -l app=hello-greedy | tail -2
#  Warning  FailedScheduling  44s  default-scheduler  0/1 nodes are available: 1 Insufficient cpu.
#    preemption: 0/1 nodes are available: 1 Preemption is not helpful for scheduling.
kubectl describe node | grep -A2 Capacity
#  Capacity:
#    cpu: 4                  ← the node (= Docker Desktop's VM) has 4
```

A **request** is a reservation: the scheduler only places a pod on a node with that much
*unreserved* capacity. Nothing fits, so the pod stays `Pending` forever; the container never even
starts, so there are no logs. Fix: a realistic request, `cpu: "100m"` (100 millicores = 0.1 CPU).

| Status | Stage that failed | Who reports it | Logs? |
|---|---|---|---|
| `Pending` | scheduling | scheduler (`FailedScheduling`) | no, never started |
| `ErrImagePull` / `ImagePullBackOff` | pulling the image | kubelet | no, never started |
| `CrashLoopBackOff` | running | kubelet (`BackOff`) | yes: `kubectl logs --previous` |

## Step 8. Volumes: emptyDir, PVC, hostPath

A container's filesystem is thrown away when the container restarts. Volumes are storage with a
different lifetime.

### 8.1 emptyDir: shared scratch space, lives as long as the pod

File: `day-03-kind-kubernetes/k8s/shared-emptydir.yaml`

```yaml
spec:
  volumes:
    - name: scratch
      emptyDir: {}                                   # an empty folder, created with the pod
  containers:
    - name: writer
      image: busybox:1.36
      command: ["sh", "-c", "while true; do date >> /data/log.txt; sleep 5; done"]
      volumeMounts: [{name: scratch, mountPath: /data}]
    - name: reader                                   # a SECOND container in the same pod
      image: busybox:1.36
      command: ["sh", "-c", "touch /data/log.txt; tail -f /data/log.txt"]
      volumeMounts: [{name: scratch, mountPath: /data}]
```

```bash
kubectl apply -f day-03-kind-kubernetes/k8s/shared-emptydir.yaml
kubectl logs shared-emptydir -c reader | head -3     # -c: pick the container (the pod has two)
#  Tue Dec  8 09:25:43 UTC 2026
#  Tue Dec  8 09:25:48 UTC 2026                       ← written by "writer", printed by "reader"
kubectl delete pod shared-emptydir && kubectl apply -f day-03-kind-kubernetes/k8s/shared-emptydir.yaml
MSYS_NO_PATHCONV=1 kubectl exec shared-emptydir -c reader -- head -1 /data/log.txt
#  Tue Dec  8 09:28:13 UTC 2026                       ← starts fresh: the old file died with the old pod
```

`MSYS_NO_PATHCONV=1`: without it, Git Bash rewrites `/data/log.txt` into
`C:/Program Files/Git/data/log.txt` before kubectl sees it (see Part E).

### 8.2 PVC: storage that outlives pods

File: `day-03-kind-kubernetes/k8s/pvc-demo.yaml`

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: demo-data
spec:
  accessModes: ["ReadWriteOnce"]     # one node may mount it read-write
  resources:
    requests:
      storage: 100Mi                 # no storageClassName → the default class ("standard")
---
apiVersion: v1
kind: Pod
metadata:
  name: pvc-writer
spec:
  restartPolicy: Never               # run once (a bare pod, not a Deployment)
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: demo-data
  containers:
    - name: writer
      image: busybox:1.36
      command: ["sh", "-c", "date >> /data/runs.txt; cat /data/runs.txt"]   # append, then show all
      volumeMounts: [{name: data, mountPath: /data}]
```

```bash
kubectl apply -f day-03-kind-kubernetes/k8s/pvc-demo.yaml
kubectl logs pvc-writer
#  Tue Dec  8 09:26:09 UTC 2026
kubectl get pvc,pv
#  persistentvolumeclaim/demo-data   Bound   pvc-d72c6241-...   100Mi   RWO   standard
#  persistentvolume/pvc-d72c6241-... 100Mi  RWO  Delete  Bound  day03-lab/demo-data  standard
kubectl delete pod pvc-writer && kubectl apply -f day-03-kind-kubernetes/k8s/pvc-demo.yaml
kubectl logs pvc-writer
#  Tue Dec  8 09:26:09 UTC 2026        ← the first run's line is still there
#  Tue Dec  8 09:26:58 UTC 2026
```

Where is the data really?

```bash
kubectl get pv -o jsonpath='{.items[0].spec.hostPath.path}'
#  /var/local-path-provisioner/pvc-d72c6241-..._day03-lab_demo-data     ← a folder INSIDE the node container
```

The `standard` StorageClass (rancher local-path) makes a folder on the node per PVC. Its binding
mode is `WaitForFirstConsumer`: the PV is only created when a pod uses the claim (that's why the PV
was younger than the PVC). Reclaim policy `Delete`: delete the PVC and the folder goes too.

### 8.3 hostPath `/shared`: a folder on your laptop

File: `day-03-kind-kubernetes/k8s/shared-hostpath.yaml`

```yaml
spec:
  restartPolicy: Never
  volumes:
    - name: host-shared
      hostPath:
        path: /shared              # a path on the NODE, which is the laptop folder from extraMounts
        type: Directory            # must already exist as a directory, else the pod won't start
  containers:
    - name: writer
      image: busybox:1.36
      command: ["sh", "-c", "echo hello from pod $(hostname) > /data/from-pod.txt; ls -l /data"]
      volumeMounts: [{name: host-shared, mountPath: /data}]
```

```bash
kubectl apply -f day-03-kind-kubernetes/k8s/shared-hostpath.yaml
kubectl logs shared-hostpath
#  -rw-r--r--  1 root root  17 ... host.txt         ← the file you wrote from the laptop
#  -rw-r--r--  1 root root  32 ... from-pod.txt
cat "$SHARED_DIR/from-pod.txt"                         # hello from pod shared-hostpath
```

Two hops: laptop folder ─(kind `extraMounts`)→ node `/shared` ─(pod `hostPath`)→ container `/data`.
hostPath ties a pod to one node and gives it access to the node's filesystem, so real clusters
avoid it. It's the right tool for a local lab.

## Step 9. What survives what

| Thing | Survives pod delete? | Survives `./tools/kind stop` / `start`? | Survives `./tools/kind destroy`? |
|---|---|---|---|
| Deployment (and so its pods come back) | yes | yes, stored in etcd on the node's disk | **no** |
| emptyDir data | **no** | it depends: emptyDir belongs to the pod *object*. The same pod comes back after a node restart, and a disk-backed emptyDir is usually still there; `medium: Memory` (tmpfs) is always lost. Check it yourself (Exercise 3) | no |
| PVC data (local-path) | yes | yes, it's a folder on the node's disk | **no**, the folder was inside the node |
| `$SHARED_DIR` file | yes | yes | **yes**, it's on your laptop |
| Images loaded with `kind load` | yes | yes | **no**, load them again |

---

# Part D: Stop, resume, clean up

```bash
kubectl delete -f ~/heyjob-labs/day03/k8s/                 # all three Deployments
kubectl delete -f day-03-kind-kubernetes/k8s/pvc-demo.yaml  # pod + PVC (+ the PV, reclaim Delete)
kubectl delete pod shared-emptydir shared-hostpath
./tools/kind stop                                          # end of the day
```

Tip for experiments: work in your own namespace and delete it at the end; that removes everything
in it at once:

```bash
kubectl create ns day03-lab && kubectl config set-context --current --namespace=day03-lab
# ... experiments ...
kubectl config set-context --current --namespace=default && kubectl delete ns day03-lab
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `ErrImagePull` for `hello-py:1.0` | image not loaded into the node, or `imagePullPolicy: Always` | `kind load docker-image hello-py:1.0 --name ai-ops-training`; use `IfNotPresent` |
| `kind load` fails: `ctr: content digest sha256:... not found` | Docker 29's containerd store keeps multi-platform images; kind's import wants all of them | let the node pull it (works for public images), or `docker pull --platform linux/amd64 IMAGE` first and load again |
| `CrashLoopBackOff`, `Exit Code: 0` | the program finishes; a Deployment restarts it forever | make it long-running (`LOOP_SECONDS`), or use a Job (Day 5) |
| `CrashLoopBackOff`, non-zero exit | the program crashes | `kubectl logs <pod> --previous` |
| `Pending`, `Insufficient cpu/memory` | requests bigger than the node | lower `resources.requests`; `kubectl describe node` shows capacity |
| `Pending` with `unbound PersistentVolumeClaim` | no default StorageClass or a typo in `claimName` | `kubectl get sc`, `kubectl get pvc` |
| hostPath pod `ContainerCreating` forever, `type check failed: /shared` | cluster created without `extraMounts` | recreate with the Day 3 config (Step 1) |
| `$SHARED_DIR` file not visible in the node | wrong path format on Windows | use `cygpath -m` (`C:/Users/...`), not `/c/Users/...` |
| `kubectl exec ... -- cat /data/x`: `C:/Program Files/Git/data/x: No such file` | Git Bash converts arguments that look like Unix paths | prefix `MSYS_NO_PATHCONV=1`, or write `//data/x` |
| `The Deployment is invalid: spec.template.metadata.labels: ... selector does not match` | template labels ≠ selector | make them identical |
| `cannot unmarshal number into ... env.value of type string` | `value: 5` without quotes | `value: "5"` |

---

# Part F: Cheat sheet

```bash
# Images into kind
kind load docker-image IMG:TAG --name ai-ops-training
docker exec ai-ops-training-control-plane crictl images

# Apply / look
kubectl apply -f file.yaml                  # create or update
kubectl get deploy,pods -o wide
kubectl get pods -w                         # watch
kubectl describe pod POD                    # Events at the bottom = the why
kubectl logs -l app=X --tail=3              # by label
kubectl logs POD --previous                 # the crashed run
kubectl logs POD -c CONTAINER               # multi-container pods

# Change
kubectl scale deploy/X --replicas=3
kubectl rollout status deploy/X
kubectl delete pod -l app=X                 # self-healing demo
kubectl delete -f file.yaml

# Storage
kubectl get pvc,pv,sc

# Docs, offline and exact
kubectl explain deployment.spec.template.spec.containers.imagePullPolicy
```
