# Day 4 · Exercise 2 — Prove Postgres durability, then break it

**Goal:** show that the database survives losing the Pod and even the StatefulSet,
but dies only when the **PVC** (the disk) is deleted — i.e. find out *which object
actually owns the data*.

Postgres runs in the `data` namespace, so every command uses `-n data`.

Objects involved (all from `day-04-data-services-and-appwrite/data/postgres.yaml`):

| Object | Name | Role | Owns data? |
|---|---|---|---|
| Service | `postgres` | stable DNS/IP (`postgres.data:5432`) so clients can reach the DB | no |
| StatefulSet | `postgres` | controller that runs the `postgres-0` Pod and provisions its PVC | no |
| Pod | `postgres-0` | the running Postgres process | no (ephemeral) |
| PVC | `data-postgres-0` | the 1Gi disk mounted at `/var/lib/postgresql/data` | **YES** |

The PVC name `data-postgres-0` is auto-built by the StatefulSet from
`volumeClaimTemplates` as `<template-name>-<statefulset-name>-<ordinal>`.

---

## The experiment and the row counts at each step

Baseline was the 4 rows from Exercise 1 (`rows.txt`).

| Step | Command | What happened | `greetings` rows |
|---|---|---|---|
| Baseline | `kubectl -n data exec postgres-0 -- psql -U app -d app -c "select count(*) from greetings;"` | starting point | **4** |
| 1. Delete the Pod | `kubectl -n data delete pod postgres-0` | StatefulSet immediately recreates `postgres-0`; it re-mounts the **same** PVC | **4 (unchanged)** |
| 2. Delete the StatefulSet, keep the PVC | `kubectl -n data delete statefulset postgres` then `kubectl apply -f .../postgres.yaml` | controller + Pod gone, but **PVC survives**; re-apply reconnects to the existing disk | **4 (unchanged)** |
| 3. Delete the PVC too | `kubectl -n data delete statefulset postgres` then `kubectl -n data delete pvc data-postgres-0` then `kubectl apply -f .../postgres.yaml` | new Pod gets a **brand-new empty disk** | **0 — table gone** |

### Full command sequence

```bash
# baseline
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select count(*) from greetings;"

# STEP 1 — delete the Pod only
kubectl -n data delete pod postgres-0
kubectl -n data rollout status statefulset/postgres        # wait for it to come back
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select count(*) from greetings;"   # still 4

# STEP 2 — delete the StatefulSet but keep the PVC
kubectl -n data delete statefulset postgres
kubectl -n data get pvc                                     # data-postgres-0 is STILL Bound
kubectl apply -f day-04-data-services-and-appwrite/data/postgres.yaml
kubectl -n data rollout status statefulset/postgres
kubectl -n data exec postgres-0 -- psql -U app -d app -c "select count(*) from greetings;"   # still 4

# STEP 3 — delete the PVC too (destroys the disk)
kubectl -n data delete statefulset postgres                 # remove the pod holding the volume first
kubectl -n data delete pvc data-postgres-0                  # THIS is what destroys the data
kubectl apply -f day-04-data-services-and-appwrite/data/postgres.yaml
kubectl -n data rollout status statefulset/postgres
kubectl -n data exec postgres-0 -- psql -U app -d app -c "\dt"   # "Did not find any relations"
```

> **Why delete the StatefulSet before the PVC in step 3:** a PVC that is still
> mounted by a running Pod stays in `Terminating` and will not actually delete
> until nothing uses it. Removing the StatefulSet (and thus the Pod) first frees
> the volume so the PVC can be deleted.

---

## Evidence captured from the live cluster (this is what I verified directly)

After the experiment, the cluster shows the data was genuinely destroyed and the
disk replaced — not just emptied:

```
# the PVC was recreated — its underlying volume UID changed:
#   before: pvc-d457c0d2-7688-4628-9c3d-a1c10a972b3d
#   after:  pvc-370bfa4a-eaed-4d77-b7c8-c2182a391b21   (a brand-new 1Gi disk)

$ kubectl -n data exec postgres-0 -- psql -U app -d app -c "select count(*) from greetings;"
ERROR:  relation "greetings" does not exist

$ kubectl -n data exec postgres-0 -- psql -U app -d app -c "\dt"
Did not find any relations.
```

A new PVC UID + a missing table = the old disk (and all rows) is gone, and
Postgres came up on a fresh empty volume.

---

## Which object owns the data, and why (the deliverable question)

The **PVC `data-postgres-0` owns the data.** The Pod `postgres-0` is ephemeral —
it is only the running Postgres process, so deleting it loses nothing: the
StatefulSet recreates the Pod and it re-mounts the *same* PVC, and the rows are
still there. The StatefulSet `postgres` is just a controller; deleting it removes
the Pod but **deliberately leaves the PVC behind** (a built-in safety so you can't
wipe a database by deleting its controller), so re-applying the manifest
reconnects to the surviving disk and the data persists. The rows disappear **only**
when the PVC itself is deleted, because that destroys the underlying volume mounted
at `/var/lib/postgresql/data`; the next Pod then provisions a brand-new empty disk
and Postgres re-initialises from scratch.
