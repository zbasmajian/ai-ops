# Day 3 homework: answers, in detail

Assignments: `day-03-kind-kubernetes/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day03/`. Run every command
from the repo root (`aiops-training/`), in Git Bash.

Before you start (tutorial Steps 1–2): the cluster exists (ideally created from the Day 3 config so
`/shared` works), and the three images are loaded with `kind load docker-image`.

Outputs below are real: Exercise 1 from my first pass (`pods.txt`), Exercise 2 and the PVC/emptyDir
parts of Exercise 3 captured on 2026-12-08 in a scratch namespace. The stop/destroy rows of
Exercise 3 weren't re-run (that would have wiped the running cluster); their expected results are
explained.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Three apps, three Deployments | `k8s/hello-*.yaml` + `pods.txt` | ✅ (the YAMLs are in `day03/`, not `day03/k8s/`) |
| 2 | Diagnose three failures | `failures.md` | ❌ missing: model answer below |
| 3 | Lifecycle and the shared folder | table (in `notes.md` or similar) | ❌ missing: model answer below |
| 4 | (stretch) Ask Claude Code, then verify | `claude-review.md` | ❌ missing: model answer below |

---

## Exercise 1: Three apps, three Deployments

> Run the three Deployments, edit your copy of each so `NAME` is your name and `LOOP_SECONDS` is 5,
> re-apply. Deliverable: the YAMLs and `pods.txt` (`get deploy,pods -o wide` + `logs --tail=3`).

### Solution

```bash
mkdir -p ~/heyjob-labs/day03/k8s
cp day-03-kind-kubernetes/k8s/hello-{python,java,go}.yaml ~/heyjob-labs/day03/k8s/
# in each copy, under env:
#   - name: NAME
#     value: "Zohrab"
#   - name: LOOP_SECONDS
#     value: "5"
kubectl apply -f ~/heyjob-labs/day03/k8s/
for a in py java go; do kubectl rollout status deploy/hello-$a; done

{ echo '$ kubectl get deploy,pods -o wide'; kubectl get deploy,pods -o wide
  for a in py java go; do echo; echo "\$ kubectl logs -l app=hello-$a --tail=3"; kubectl logs -l app=hello-$a --tail=3; done
} | tee ~/heyjob-labs/day03/pods.txt
```

### Proof (my `pods.txt`)

```
hello-go     1/1     1            1           23m
hello-java   1/1     1            1           23m
hello-py     1/1     1            1           38m
hello-go-6dc7f78fb5-4lxk7     1/1     Running   0   6m14s   10.244.0.17   ai-ops-training-control-plane
...
Hello, Zohrab! from Java 21.0.13 on hello-java-77cfd55659-qwzbk
Hello, Zohrab! from Go go1.23.12 on hello-go-6dc7f78fb5-4lxk7
Hello, Zohrab! from Python 3.12.16 on hello-py-c97c7d9bc-tf4h9
```

### Things to notice

- My `pods.txt` used `--tail=1`; the exercise asks for `--tail=3`. With `LOOP_SECONDS=5` you get
  three identical lines 5 s apart, which proves the loop works (one line doesn't).
- Editing `env` changes the pod **template**, so applying it creates a new ReplicaSet: the hash in
  the pod names changes (`hello-py-c97c7d9bc-...`). The age of the pods resets too: 74 s for
  hello-py vs 38 min for its Deployment.
- Move the files into `day03/k8s/` to match the deliverable path:
  `git mv day03/hello-*.yaml day03/k8s/`.
- In my clone, the **course** copies in `day-03-kind-kubernetes/k8s/` were edited too (they say
  `Zohrab`, and `kind-config.yaml` has my path instead of `__SHARED_DIR__`). The rule is to edit only
  copies. `git -C ~/aiops-training checkout -- day-03-kind-kubernetes/` restores them.

---

## Exercise 2: Diagnose three failures

> On a copy of one Deployment, cause each failure on purpose and record symptom, diagnosis command
> and key line, and fix: ImagePullBackOff (wrong tag), CrashLoopBackOff (one-shot), Pending
> (`resources.requests.cpu: "100"`). Deliverable: `failures.md`.

### Solution

Each copy gets its own name and labels so it doesn't fight with the working Deployment.

```bash
cd ~/heyjob-labs/day03
# 1. wrong tag
sed -e 's/hello-py$/hello-badtag/' -e 's/hello-py:1.0/hello-py:9.9/' k8s/hello-python.yaml > k8s/fail-badtag.yaml
# 2. one-shot: the course already has it
cp ~/aiops-training/day-03-kind-kubernetes/k8s/hello-python-oneshot.yaml k8s/fail-oneshot.yaml
# 3. too much CPU
sed -e 's/hello-py$/hello-greedy/' k8s/hello-python.yaml > k8s/fail-greedy.yaml
cat >> k8s/fail-greedy.yaml <<'EOF'
          resources:
            requests:
              cpu: "100"
EOF
kubectl apply -f k8s/fail-badtag.yaml -f k8s/fail-oneshot.yaml -f k8s/fail-greedy.yaml
kubectl get pods                       # wait ~1 minute first
```

(The `sed` pattern `hello-py$` only matches lines that **end** in `hello-py`, the name and label
lines, not `image: hello-py:1.0`. The heredoc appends the `resources` block at container
indentation, 10 spaces.)

### Proof (real, 2026-12-08)

```
NAME                             READY   STATUS             RESTARTS      AGE
hello-badtag-95577fd9-xbc6k      0/1     ImagePullBackOff   0             2m52s
hello-greedy-7f6cf594b8-fqb9d    0/1     Pending            0             2m51s
hello-oneshot-7bfc49f898-sj9p2   0/1     CrashLoopBackOff   4 (80s ago)   2m14s
```

### `failures.md`: model answer

````markdown
# Day 3 · Exercise 2: three failures

## 1. ImagePullBackOff (wrong tag)
**Change:** `image: hello-py:9.9` (only 1.0 exists).
**Symptom:** `kubectl get pods` → `0/1 ErrImagePull`, then `ImagePullBackOff`, 0 restarts.
**Diagnosis:** `kubectl describe pod -l app=hello-badtag`, Events:
```
Failed to pull image "hello-py:9.9": failed to resolve reference "docker.io/library/hello-py:9.9":
pull access denied, repository does not exist or may require authorization
Error: ImagePullBackOff
```
**Fix:** `image: hello-py:1.0` (an image that is loaded into the node), re-apply.
**Root cause:** the tag wasn't on the node, so the kubelet tried Docker Hub, where
`library/hello-py:9.9` doesn't exist, and it backs off between retries.

## 2. CrashLoopBackOff (one-shot program)
**Change:** no `LOOP_SECONDS` (course `hello-python-oneshot.yaml`).
**Symptom:** status alternates `Completed` ↔ `CrashLoopBackOff`; RESTARTS keeps climbing.
**Diagnosis:** `kubectl logs deploy/hello-oneshot` → one normal line
(`Hello, world! from Python 3.12.16 on hello-oneshot-...`); `kubectl describe pod -l app=hello-oneshot`:
```
State: Terminated   Reason: Completed   Exit Code: 0
Warning  BackOff  49s (x3 over 92s)  kubelet  Back-off restarting failed container hello
```
**Fix:** `LOOP_SECONDS: "5"` so the process never exits (or run it as a Job if it should finish).
**Root cause:** a Deployment's pods have `restartPolicy: Always`, so a program that exits, even
successfully with code 0, is restarted again and again with growing delays.

## 3. Pending (impossible request)
**Change:** `resources.requests.cpu: "100"`.
**Symptom:** `Pending`, no IP, no node, no restarts, no logs.
**Diagnosis:** `kubectl describe pod -l app=hello-greedy`:
```
Warning  FailedScheduling  default-scheduler  0/1 nodes are available: 1 Insufficient cpu.
preemption: 0/1 nodes are available: 1 Preemption is not helpful for scheduling.
```
and `kubectl describe node | grep -A2 Capacity` → `cpu: 4`.
**Fix:** a real request such as `cpu: "100m"`, or remove it.
**Root cause:** the scheduler only places a pod on a node with enough unreserved capacity for its
requests; no node has 100 CPUs, so it never gets scheduled.
````

### How to tell them apart at a glance

| | `Pending` | `ImagePullBackOff` | `CrashLoopBackOff` |
|---|---|---|---|
| Pod has a node/IP | no | yes | yes |
| Container ever started | no | no | yes, many times |
| RESTARTS | 0 | 0 | climbing |
| Event from | `default-scheduler` | `kubelet` | `kubelet` |
| Logs | none | none | yes (`--previous`) |

Clean up: `kubectl delete -f k8s/fail-badtag.yaml -f k8s/fail-oneshot.yaml -f k8s/fail-greedy.yaml`.

---

## Exercise 3: Lifecycle and the shared folder

> Prove `$SHARED_DIR` works both ways; stop/start and show PVC data survives; destroy, recreate with
> the config, and show PVC data is gone while `$SHARED_DIR` content remains. Fill the table.

### Solution

```bash
# 0. The cluster must have /shared (created from the Day 3 config; tutorial Step 1)
docker inspect ai-ops-training-control-plane --format '{{range .Mounts}}{{.Destination}} {{end}}'   # must list /shared

# 1. Both ways
echo "hi from the host" > "$SHARED_DIR/host.txt"
docker exec ai-ops-training-control-plane cat /shared/host.txt          # host → node: hi from the host
kubectl apply -f day-03-kind-kubernetes/k8s/shared-hostpath.yaml
kubectl logs shared-hostpath                                             # lists host.txt and from-pod.txt
cat "$SHARED_DIR/from-pod.txt"                                           # pod → host: hello from pod shared-hostpath

# 2. Data in a PVC and an emptyDir
kubectl apply -f day-03-kind-kubernetes/k8s/pvc-demo.yaml -f day-03-kind-kubernetes/k8s/shared-emptydir.yaml
kubectl logs pvc-writer                                                  # 1 line
MSYS_NO_PATHCONV=1 kubectl exec shared-emptydir -c reader -- head -1 /data/log.txt   # note the first timestamp

# 3. stop / start
./tools/kind stop && ./tools/kind start
kubectl get deploy                                                       # hello-* still there
kubectl delete pod pvc-writer && kubectl apply -f day-03-kind-kubernetes/k8s/pvc-demo.yaml
kubectl logs pvc-writer                                                  # 2 lines: the first run's line survived
MSYS_NO_PATHCONV=1 kubectl exec shared-emptydir -c reader -- head -1 /data/log.txt   # same first timestamp? (see below)

# 4. destroy / recreate
./tools/kind destroy
kind create cluster --config ~/heyjob-labs/day03/kind-config.local.yaml && ./tools/kind start
kubectl get deploy                                                       # only busybox
kubectl get pvc                                                          # No resources found
for i in py java go; do kind load docker-image hello-$i:1.0 --name ai-ops-training; done   # images are gone too
kubectl apply -f day-03-kind-kubernetes/k8s/pvc-demo.yaml && kubectl logs pvc-writer        # 1 line: a fresh volume
cat "$SHARED_DIR/host.txt" "$SHARED_DIR/from-pod.txt"                    # both still there
```

### Proof: the parts I ran (pod delete instead of stop/start)

```bash
kubectl logs pvc-writer                      # first run
#  Tue Dec  8 09:26:09 UTC 2026
kubectl delete pod pvc-writer && kubectl apply -f day-03-kind-kubernetes/k8s/pvc-demo.yaml
kubectl logs pvc-writer                      # new pod, same PVC
#  Tue Dec  8 09:26:09 UTC 2026
#  Tue Dec  8 09:26:58 UTC 2026
kubectl get pv -o jsonpath='{.items[0].spec.hostPath.path}'
#  /var/local-path-provisioner/pvc-d72c6241-..._day03-lab_demo-data     ← inside the node container

# emptyDir: before the pod was deleted the log started at 09:25:43; the recreated pod's log:
#  Tue Dec  8 09:28:13 UTC 2026                                          ← fresh, old data gone
```

My first-pass `$SHARED_DIR` evidence: `C:\Users\zbasm\kind-shared\host.txt` (written from the
laptop on 2026-11-10) is still there today, after the cluster was destroyed and recreated several
times. That's the "survives destroy" row.

### The table: model answer

| | Survives stop/start? | Survives destroy? | Why |
|---|---|---|---|
| Deployment | **yes** | **no** | it's an object in etcd; etcd's files are on the node container's disk, which stop keeps and destroy deletes |
| PVC data | **yes** | **no** | local-path keeps it in `/var/local-path-provisioner/...` **inside** the node container |
| `$SHARED_DIR` file | **yes** | **yes** | it's a folder on the laptop; the node only mounts it |
| `emptyDir` data | yes, usually (same pod object, disk-backed); **no** once the pod is deleted or replaced | **no** | it lives and dies with the pod object, in a kubelet folder on the node |

Write down what *you* observe for the emptyDir row after `stop`/`start`: compare the first
timestamp in `/data/log.txt` before and after. If it's unchanged, the pod object survived and so did
its emptyDir. The point of the row: emptyDir is tied to the **pod**, not to the node or the app.
Any rollout, eviction or `kubectl delete pod` empties it.

---

## Exercise 4 (stretch): Ask Claude Code, then verify

> Ask `claude` to explain every field of `hello-python.yaml` in a table, and what happens if
> `imagePullPolicy` is removed. Verify two claims yourself. Deliverable: `claude-review.md`.

### Solution

```bash
cd ~/heyjob-labs && claude
#  > Explain every field of day03/k8s/hello-python.yaml in a table, and what happens if
#  > imagePullPolicy is removed. Don't edit anything.
```

Then verify with the API's own documentation, offline and version-exact:

```bash
kubectl explain pod.spec.containers.imagePullPolicy
#  FIELD: imagePullPolicy <string>
#  ENUM: Always, IfNotPresent, Never
#  DESCRIPTION:
#      Image pull policy. One of Always, Never, IfNotPresent. Defaults to Always if
#      :latest tag is specified, or IfNotPresent otherwise. Cannot be updated.
kubectl explain deployment.spec.selector
#  Label selector for pods. Existing ReplicaSets whose pods are selected by this will be the ones
#  affected by this deployment. It must match the pod template's labels.
```

And an experiment beats any explanation:

```bash
sed '/imagePullPolicy/d; s/hello-py$/hello-nopolicy/' k8s/hello-python.yaml | kubectl apply -f -
kubectl get deploy hello-nopolicy -o jsonpath='{.spec.template.spec.containers[0].imagePullPolicy}'
#  IfNotPresent               ← the API filled in the default, because the tag is 1.0, not latest
kubectl delete deploy hello-nopolicy
```

### `claude-review.md`: model answer

```markdown
# Day 3 · Exercise 4: Claude's explanation, verified

## Claude's table (summary)
| Field | Meaning |
|---|---|
| apiVersion: apps/v1 | API group/version for Deployments |
| kind: Deployment | the object type |
| metadata.name / labels | the Deployment's name; a label on the Deployment itself |
| spec.replicas | number of pods to keep |
| spec.selector.matchLabels | which pods the Deployment owns |
| spec.template.metadata.labels | labels each pod gets; must match the selector |
| containers[].name / image | container name; image to run |
| imagePullPolicy: IfNotPresent | use the node's copy; pull only if missing |
| env NAME / LOOP_SECONDS | read by hello.py; LOOP_SECONDS keeps it running |

## Claim 1: "Without imagePullPolicy, Kubernetes would always try to pull, so the pod fails"
Verified with `kubectl explain pod.spec.containers.imagePullPolicy` and by applying a copy without
the field: the default is **IfNotPresent** for any tag other than `:latest`, so `hello-py:1.0` still
works. The claim is **wrong** for this file; it's only true for `:latest` or untagged images.

## Claim 2: "The template labels must match the selector"
Verified with `kubectl explain deployment.spec.selector` ("It must match the pod template's
labels"), and by applying a mismatched copy: the API refuses it with
`spec.template.metadata.labels: Invalid value ... selector does not match template labels`. Correct.

## Vague or wrong
- If it says replicas "guarantees" N pods: it's a target the controller works toward; Pending or
  crashing pods still count as not ready.
- If it calls env values numbers: they're strings, which is why `"5"` is quoted.
```

(Replace the summary with Claude's actual answer and keep only claims you really checked. The point
of the exercise: an AI's explanation is a hypothesis, `kubectl explain` and a 10-second experiment
are the evidence.)
