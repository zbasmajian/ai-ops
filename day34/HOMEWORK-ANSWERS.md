# Day 34 homework: answers, in detail

Assignments: `day-34-agent-harness-adk/homework.md` ("pick one and time-box it"). The walkthrough
they build on: [`TUTORIAL.md`](TUTORIAL.md). Commands use the tutorial's `AH` function and image.

**Honesty note (2026-12-11):** nothing here was run. Day 34 needed the ADK image and a 4-minute
container test run, and the shared machine didn't have the memory that day. The code below is
written against the files as I read them (`common/faults.py`, `hand_rolled/agent_loop.py`,
`adk/pipeline.py`, `tests/conftest.py`, `tests/test_concerns.py`). Outputs are *expected*; the
"..." places are for your real results.

| # | Option | Status |
|---|---|---|
| 1 | A case the catalogue doesn't have (C19) | full worked answer: fault, failing test, both handlers, marker |
| 2 | Port the pipeline to an ADK 2.0 `Workflow` | approach and checklist (API not verified against 2.13.0) |
| 3 | Take the state off the node | PVC manifest change + how to prove it |
| 4 | Decision memo | model memo |

Work on a copy of the harness, never the course folder:

```powershell
$wc = "$HOME\day34-hw\agent-harness-adk"
New-Item -ItemType Directory -Force (Split-Path $wc) | Out-Null
Copy-Item -Recurse C:\Workspace\aiops-training\day-34-agent-harness-adk\agent-harness-adk $wc
# tests mount the copy over /app; generate.py comes from the image (GEN_SCRIPT=/capstone/gen/generate.py)
function AHT { AH --user root -v "${wc}:/app" agent-harness:dev python -m pytest -q -p no:cacheprovider @args }
```

---

## Exercise 1: A case the catalogue does not have

> Think of a failure this harness does not handle. Add it to `common/faults.py`, write a failing
> test, handle it in **both** engines, and add a `# >> C19` marker so the counter picks it up.

### The case: "a model that returns plausible but wrong paths"

The model asks to write `tests/test_billing.py` for functions that don't exist in the repository
(hallucinated names). Today `write_test_file` accepts any `covers` list; the run burns steps on
tests that import nothing real, and coverage doesn't move. Eventually `no_progress`/`stuck_loop`
stops it, after wasting budget. The fix: **validate tool arguments against reality before running
the tool**, and give the model a precise error.

**1. The fault** (`common/faults.py`): add it to the model faults so the mock misbehaves:

```python
MODEL_FAULTS = {"stuck", "bad_test", "bad_tool", "malformed_json", "malformed_args", "ghost_covers"}
```

and in `common/mock_llm.py`'s `decide()`, before the normal "write tests" branch, the first
`write_test_file` call names functions that don't exist (once):

```python
    if "ghost_covers" in faults and not any("unknown functions" in json.dumps(r) for _, r in pairs):
        if cur is not None and not writes:
            return _reply(history, name="write_test_file", path="tests/test_ghost.py",
                          content="from app import does_not_exist\n\ndef test_x():\n    assert does_not_exist()\n",
                          covers=["does_not_exist", "also_missing"])
```

(Check the helper names `_reply`, `pairs`, `cur`, `writes` against your copy of `decide`; they are
the ones at the top of that function.)

**2. The shared check** (`common/repo_tools.py`): one function both engines call:

```python
# >> C19 hallucinated arguments
def unknown_functions(repo_dir: str, covers: list[str]) -> list[str]:
    """Names in `covers` that are not defined anywhere under the repository's source folder."""
    import ast, pathlib
    defined = set()
    for p in pathlib.Path(repo_dir).rglob("*.py"):
        if "tests" in p.parts:
            continue
        try:
            defined |= {n.name for n in ast.walk(ast.parse(p.read_text())) if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))}
        except SyntaxError:
            pass
    return [c for c in covers if c not in defined]
# << C19
```

**3. Hand-rolled** (`hand_rolled/agent_loop.py`, in `dispatch()` before running the tool):

```python
    # >> C19 hallucinated arguments
    if call.name == "write_test_file":
        ghosts = T.unknown_functions(tools["__repo_dir__"], call.args.get("covers", []))
        if ghosts:
            return {"error": f"unknown functions {ghosts}; run_tests lists the real least-covered functions"}
    # << C19
```

and pass the repo path in `make_tools` (`"__repo_dir__": repo_dir`). Not a lambda, so also skip
it in the "unknown tool" listing: `sorted(k for k in tools if not k.startswith("__"))`.

**4. ADK** (`adk/pipeline.py`): a `before_tool_callback` on the improver, chained with nothing
(the improver has none today):

```python
# >> C19 hallucinated arguments
def reject_ghost_covers(tool, args, tool_context):
    if tool.name != "write_test_file":
        return None
    ghosts = T.unknown_functions(tool_context.state["repo_dir"], args.get("covers", []))
    return {"error": f"unknown functions {ghosts}; run_tests lists the real least-covered functions"} if ghosts else None
# << C19
...
improver = LlmAgent(name="improver", ..., before_tool_callback=reject_ghost_covers, **common)
```

(`from common import repo_tools as T` at the top. Returning a dict from `before_tool_callback`
skips the tool and gives that dict to the model as the result. That's the same mechanism
`approval_gate` uses.)

**5. The tests.** Write them **first** and watch them fail (Evidence column):

```python
# tests/test_c19_ghost_covers.py
import pytest
from common import repo_tools as T
from tests.conftest import run_worker

def test_unknown_functions_are_named(repo_dir):
    assert T.unknown_functions(repo_dir, ["does_not_exist"]) == ["does_not_exist"]

@pytest.mark.parametrize("module", ["hand_rolled.agent_loop", "adk.run_repo"])
def test_ghost_covers_are_rejected_and_the_run_still_succeeds(module, worker_env, spec):
    code, result, err = run_worker(module, worker_env, CHAOS=f"{spec['name']}:ghost_covers")
    assert code == 0 and result["status"] == "succeeded", result
    assert "unknown functions" in err or result["steps"] > 0
```

and extend the catalogue test (`tests/test_concerns.py`), which otherwise fails on C19:

```python
    assert sorted(result["lines"]) == [f"C{n:02d}" for n in range(1, 20)]
```

Run:

```powershell
AHT tests/test_c19_ghost_covers.py tests/test_concerns.py
#  before the handlers: the parametrised test fails (stuck_loop / no_progress, or tests that import nothing)
#  after:  expected all pass
AH --user root -v "${wc}:/app" agent-harness:dev python tools/count_concerns.py     # C19 now has lines in hand_rolled, adk and shared
```

Your results: before ..., after ..., C19 line counts ...

**What the mock hides:** a real model may hallucinate *paths* (`tests/../src/app.py`): that one
`write_test_file` already refuses (`test_write_test_file_refuses_unsafe_input`). It may also
invent plausible but **wrong assertions** on real functions, which no argument check catches; only
"run the tests and drop failing ones" (the improver's instruction) does.

---

## Exercise 2: Port the pipeline to a `Workflow`

> Use ADK 2.0's graph-based workflow instead of `SequentialAgent` and `LoopAgent`, give the nodes
> `retry_config` and timeouts, and keep the tests green. Report what got simpler and what the
> deprecation warning's note about `LlmAgent` sub-agents cost you.

### Approach (I could not check the Workflow API against 2.13.0 today)

1. **Read the warning first.** `tests/test_adk_units.py::test_templated_agents_warn_that_they_are_deprecated`
   pins that `SequentialAgent`/`LoopAgent` warn in 2.13.0. Print the full text:
   `AH agent-harness:dev python -W always -c "from adk.pipeline import build_app; from common.settings import Settings; build_app(Settings(repo='x'), [])"`.
   It names the replacement and the restriction on `LlmAgent` sub-agents. Quote it in your report.
2. **Find the real API in the installed package**, not in memory:
   `AH agent-harness:dev python -c "import google.adk, pkgutil; print([m.name for m in pkgutil.walk_packages(google.adk.__path__, 'google.adk.') if 'workflow' in m.name])"`.
3. **Map the graph:** nodes `analyzer → improver ⇄ gate → publisher`; the loop becomes an edge from
   `gate` back to `improver` with a condition (status is None and iterations < 8). `retry_config`
   on the LLM nodes (what `Resilient` does by hand today) and a timeout per node (what C10 does).
4. **Keep the contracts:** `run_repo.py` must still produce the same `RESULT` and exit codes; the
   `test_engines.py` cases for `adk.run_repo` are your regression suite.
5. **Report:** lines in `adk/` before/after (`count_concerns.py`), which concerns moved from your
   code into config (C05/C10 likely), and whether `test_retry_config_on_an_llm_agent_in_a_sequence_does_not_retry_a_model_error`
   still describes reality in the Workflow version (write a twin test for the node).

---

## Exercise 3: Take the state off the node

> Replace the `hostPath` volume and the SQLite session file with a PersistentVolumeClaim, or with a
> database session service. Show that a retry on a **different node** still resumes.

### Solution (PVC route)

The volume is chosen in `fanout/orchestrator.py`:

```python
state_volume = {"name": "state", "hostPath": {"path": cfg.state_hostpath, "type": "DirectoryOrCreate"}} if cfg.state_hostpath else {"name": "state", "emptyDir": {"sizeLimit": "1Gi"}}
```

Add a `--state-pvc NAME` option and use it first:

```python
    if cfg.state_pvc:
        state_volume = {"name": "state", "persistentVolumeClaim": {"claimName": cfg.state_pvc}}
```

The PVC must be mountable by Jobs on **any** node at the same time → `ReadWriteMany`. kind's
default `standard` (local-path) class is node-local and `ReadWriteOnce`, so it **can't** prove
the point. You need an RWX class (NFS provisioner, Longhorn) or, more realistically, the second
option: **a database session service** (`DatabaseSessionService` with Postgres, the `db` extra)
for ADK plus object storage for the working tree.

What resumes and what's lost:

| Engine | State | With a shared PVC / DB |
|---|---|---|
| hand-rolled | `STATE_DIR/<repo>.json` (history, step, spent, coverage) | resumes |
| ADK | `STATE_DIR/<repo>.db` (SQLite session) or Postgres | resumes (SQLite on NFS is risky: locking. Prefer Postgres) |
| both | the **working tree** in `WORK_DIR` (written tests, the git branch) | lost unless `WORK_DIR` is on the shared volume too, or the branch is pushed after every step |

Proof on kind needs two nodes (a 2-node kind config), `die_at_test@2`, and a node affinity that
pushes attempt 2 to the other node. Record the two pods' `NODE` (`kubectl -n agent-harness get pods -o wide`)
and `"resumed": true` in attempt 2's RESULT: ...

---

## Exercise 4: The decision memo

> For the capstone's agent fleet, would you use a hand-rolled loop, ADK, ADK inside Temporal
> activities, or something else? Use the "what it took over" table as evidence and name what would
> change your mind.

### Model memo (one page; replace the numbers with your `count_concerns.py` output)

**Decision: hand-rolled worker loop, run as Temporal activities per step, with the existing
orchestrator retired in favour of a Temporal parent workflow.** Not ADK, for now.

**Evidence.** Of the 18 concerns, ADK took over the model/tool loop plumbing, sessions/resume
(C12) and the call cap. It left termination (C06), budgets (C09), approval (C17), model-error
retries (C01/C07: "ADK does not retry a failing model call inside an agent tree"), and the
**entire** orchestrator (C02–C05, C11, C13–C15) to us. The shared/orchestrator column of the line
count is the biggest (…% of all concern lines: fill in). A framework that only shortens the
worker's middle doesn't change our risk profile. Temporal (Day 27) does take over C02, C05, C10,
C11, C12, C13 and C18 for the *orchestration*, and we already run it.

**Costs.** The ADK engine read more tokens per repo in the course's mock runs (three agents
re-read the conversation), and the templated agents are already deprecated in 2.13.0: an upgrade
tax before we start.

**What would change my mind.** (1) ADK's Workflow API gives node-level retry/timeout that we'd
otherwise write, and passes our engine tests unchanged; (2) we need `adk eval`/tracing integration
our hand-rolled loop lacks; (3) the fleet grows to several agent *types*, where shared agent
patterns pay off; (4) a real-model run shows the hand-rolled compaction (C08) losing quality where
ADK's filter plugin doesn't.

**Not tested** (from the course's list): real models, `adk web/eval/deploy`, a real forge, Postgres
sessions. A pilot on 5 repositories with a real model and a hard provider-side budget comes before
any of this is final.
