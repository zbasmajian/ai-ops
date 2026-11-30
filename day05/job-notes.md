# Day 5 · Exercise 1 — Your own one-shot Job (`hello-go`)

Goal: write a Job from scratch that runs `hello-go:1.0` **once** with `NAME` set to my
name, `backoffLimit: 1`, and `ttlSecondsAfterFinished: 300`; read its log; then make a
**failing variant** and observe the retries.

Manifests: [`jobs/hello-go.yaml`](jobs/hello-go.yaml) (success),
[`jobs/hello-go-fail.yaml`](jobs/hello-go-fail.yaml) (failing variant).

The image `hello-go:1.0` is the Day 2 Go app (`day-02-docker-basics/go-hello/`), built
and side-loaded into the kind node. It reads `NAME`, prints one line, and exits 0 — a
textbook one-shot workload, so a **Job** (not a Deployment) is the right object.

---

## Part A — the succeeding Job

```bash
kubectl apply -f jobs/hello-go.yaml
kubectl get job hello-go            # start
kubectl wait --for=condition=complete job/hello-go --timeout=90s
kubectl get job hello-go            # end
kubectl logs job/hello-go
```

**`kubectl get job` at start** (the Job runs in ~10s, so it was already complete when first polled):

```
NAME       STATUS     COMPLETIONS   DURATION   AGE
hello-go   Complete   1/1           10s        14s
```

**`kubectl get job` at end:**

```
NAME       STATUS     COMPLETIONS   DURATION   AGE
hello-go   Complete   1/1           10s        25s
```

**Pod** — note the status is `Completed`, not `CrashLoopBackOff` (the Day 3 contrast):

```
NAME             READY   STATUS      RESTARTS   AGE
hello-go-jkfv4   0/1     Completed   0          30s
```

**Logs:**

```
Hello, Zohrab! from Go go1.23.12 on hello-go-jkfv4
```

Result: `COMPLETIONS 1/1`, pod `Completed`, no retries — the Job ran the container once,
it exited 0, and the Job is `Complete`.

---

## Part B — the failing variant

`hello-go:1.0` is built `FROM scratch`, so there is **no shell** — `sh -c "exit 1"`
cannot be used. Instead the container command is overridden with a path that does not
exist, which forces the container to fail to start:

```yaml
command: ["/nope"]       # this path does not exist -> container fails to start
```

```bash
kubectl apply -f jobs/hello-go-fail.yaml
kubectl wait --for=condition=failed job/hello-go-fail --timeout=120s
kubectl get pods -l job-name=hello-go-fail
kubectl get job hello-go-fail
kubectl describe job hello-go-fail | tail -14
```

### Number of pods created

With `backoffLimit: 1` and `restartPolicy: Never`, the Job makes **2 pods total**
(1 original attempt + 1 retry), each a brand-new pod:

```
NAME                  READY   STATUS       RESTARTS   AGE
hello-go-fail-krrc4   0/1     StartError   0          27s
hello-go-fail-mxhcf   0/1     StartError   0          12s
```

pod count: **2**

### Job status

```
NAME            STATUS   COMPLETIONS   DURATION   AGE
hello-go-fail   Failed   0/1           39s        39s
```

### Condition reason from `kubectl describe job`

```
Events:
  Type     Reason                Age   From            Message
  ----     ------                ----  ----            -------
  Normal   SuccessfulCreate      45s   job-controller  Created pod: hello-go-fail-krrc4
  Normal   SuccessfulCreate      30s   job-controller  Created pod: hello-go-fail-mxhcf
  Warning  BackoffLimitExceeded  23s   job-controller  Job has reached the specified backoff limit
```

**Condition reason: `BackoffLimitExceeded`.**

### Why the pods show `StartError` (not `Error`/`exit 1`)

A missing command fails *before* the process starts, so the container never runs. The
per-pod termination message makes the cause explicit:

```
StartError: failed to create containerd task: ... runc create failed: unable to start
container process: error during container init: exec: "/nope": stat /nope: no such file
or directory
```

This is still a failure and still drives the retries — it just surfaces as `StartError`
rather than a non-zero exit code from a program that actually ran.

---

## What this exercise proved

| Behavior | Succeeding Job | Failing variant |
|---|---|---|
| Container outcome | exits 0 (prints one line) | cannot start (`/nope` missing) |
| Pods created | 1 | 2 (1 original + 1 retry, from `backoffLimit: 1`) |
| Pod status | `Completed` | `StartError` |
| Job status | `Complete` 1/1 | `Failed` 0/1 |
| Job condition reason | — | `BackoffLimitExceeded` |

`backoffLimit` is the Job's retry budget: `N` retries means up to `N+1` pods before the
Job gives up and is marked `Failed`. With `restartPolicy: Never`, every retry is a new
pod (so you can inspect each attempt), and `ttlSecondsAfterFinished: 300` means both Jobs
and their pods are auto-deleted 5 minutes after finishing.
