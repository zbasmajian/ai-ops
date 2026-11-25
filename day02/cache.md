# Day 2 · Exercise 3 — Break and observe the build cache

Image base: `python:3.12-slim` · app: `python-hello` (copied to `py-cache-exp/`)
Builds with BuildKit; each measured build timed with bash `time` (`TIMEFORMAT='%R'`, seconds).

**Question:** how does the *order* of Dockerfile instructions change how much work a rebuild has to redo?

---

## How the cache works (one rule)

Docker builds an image as a stack of **layers, one per instruction**. On rebuild it reuses a layer only if that instruction and its inputs are unchanged — and the moment one layer changes, **that layer and every layer after it are rebuilt**. So a slow step (`pip install`) placed *after* a fast-changing step (`COPY hello.py`) gets thrown away and re-run on every code edit.

---

## Timing summary

| # | Scenario | Dockerfile | Edit before build | Time |
|---|---|---|---|---|
| 1 | Rebuild, nothing changed | base | — | **14.29s** (all layers `CACHED`) |
| 2 | Edit code, no heavy step | base | `hello.py` | 18.59s |
| 3a | Install **above** `COPY`, first build | above | `hello.py` | 19.74s (flask installs once) |
| 3b | Install **above** `COPY`, edit code again | above | `hello.py` | **18.71s — flask `CACHED`** |
| 4a | Install **below** `COPY`, edit code | below | `hello.py` | **36.84s — flask re-runs** |
| 4b | Install **below** `COPY`, edit code again | below | `hello.py` | **34.93s — flask re-runs** |

**The headline:** the *same* code edit to `hello.py` rebuilds in **~18.7s when the install is above the COPY** (install stays cached) but **~35–37s when the install is below the COPY** (install re-runs) — roughly **2× slower**, purely from instruction order.

> Absolute numbers are high because Docker runs on WSL on this machine; what matters is the **relative** difference (3b vs 4a/4b).

---

## The two Dockerfiles compared

**Fast — dependencies before source (`above`):**
```dockerfile
FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1
WORKDIR /app
RUN pip install --no-cache-dir flask==3.0.3   # rarely changes -> stays cached
COPY hello.py .                               # changes often
CMD ["python", "hello.py"]
```

**Slow — source before dependencies (`below`):**
```dockerfile
FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1
WORKDIR /app
COPY hello.py .                               # changes often -> busts everything after it
RUN pip install --no-cache-dir flask==3.0.3   # forced to re-run on every code edit
CMD ["python", "hello.py"]
```

---

## Evidence (trimmed build logs)

**(1) Rebuild with no change — everything cached:**
```
CACHED steps: 2        # every build step reused; wall time ~14s is just BuildKit/WSL overhead
```

**(3b) Install ABOVE the COPY, after editing `hello.py` — pip step reused:**
```
#6 CACHED
#7 [3/4] RUN pip install --no-cache-dir flask==3.0.3
#7 CACHED                 <-- editing hello.py did NOT invalidate the install
```

**(4a) Install BELOW the COPY, after editing `hello.py` — pip step re-runs:**
```
#8 [4/4] RUN pip install --no-cache-dir flask==3.0.3
#8 4.745 Collecting flask==3.0.3
#8 5.836 Installing collected packages: MarkupSafe, itsdangerous, click, blinker, Werkzeug, Jinja2, flask
```
Editing `hello.py` invalidated the `COPY hello.py` layer, and because the install sits *after* it, flask was downloaded and installed all over again.

---

## The rule I found (in my own words)

**Order Dockerfile instructions from least-frequently-changing to most-frequently-changing, and install dependencies *before* copying application source.** A layer's change invalidates every layer below it, so putting the slow `pip install` above `COPY hello.py` keeps it cached across code edits; putting it below forces a full reinstall on every change. (The real-world version of this is to copy only `requirements.txt`, run `pip install -r requirements.txt`, *then* copy the rest of the source — so installs are cached until the dependency list itself changes.)
