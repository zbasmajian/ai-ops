# Day 35 homework: answers, in detail

Assignments: `day-35-durable-agents-eve/homework.md` ("pick one"). The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). Work in a copy (`$env:TEMP\d35` or `$HOME\day35-hw`), never in the
course folder.

**Honesty note (2026-12-11):** the code below is written against the lab files as I read them and
was **not run** (I ran only `npm test` and `lab:plain` on Windows that day; see the tutorial).
Outputs are *expected*. The "..." places are for your real transcripts. Eve scenarios must run in
the Linux container from Tutorial Step 4.

| # | Option | Status |
|---|---|---|
| 1 | A new failure in `crash-lab.mjs` | scenario code: two sessions for the same repository |
| 2 | An exactly-once `git_commit` | naive vs safe code + tests |
| 3 | A real model | how, safely, and what to report (needs your key and money) |
| 4 | Versioning | procedure + what to look for |

---

## Exercise 1: A new failure

> Add a scenario to `lab/crash-lab.mjs` the page does not cover. Show it injected, what Eve did and
> what you would change.

### Scenario: two sessions for the same repository, one killed mid-run

A retrying orchestrator that doesn't remember session ids (its own crash) creates a **second**
session for `billing-009` while the first is parked at approval. Does Eve stop that? (It can't:
sessions are independent; dedupe is our job.) Add to `lab/crash-lab.mjs`, before `const scenarios = ...`:

```js
async function eveTwoSessions() {
  section("EVE, two sessions for the same repository (an orchestrator that lost its session ids)");
  await withServer("twins", { LAB_STEP_MS: "100" }, async (server, dir, restart) => {
    const a = await server.createSession(TASK("billing-009"));
    const sa = await server.waitFor(a, (st) => st.open.length > 0);
    server.kill9();                                   // the orchestrator and the server go down together
    await sleep(500);
    await restart();
    const b = await server.createSession(TASK("billing-009"));     // the retry that forgot session a
    const sb = await server.waitFor(b, (st) => st.open.length > 0);
    say(`  two parked sessions: ${a.slice(0, 12)}... and ${b.slice(0, 12)}...`);
    await server.approve(a, sa.open[0].interactionId);
    await server.approve(b, sb.open[0].interactionId);
    await server.waitFor(a, (st) => st.done);
    await server.waitFor(b, (st) => st.done);
    say(`  run_tests done x${count(dir, "done", "run_tests", "billing-009")}, git_commit x${count(dir, "done", "git_commit", "billing-009")}, PRs ${forge(dir).length}`);
    assert(count(dir, "done", "run_tests", "billing-009") === 4, "all the work was done twice: Eve does not dedupe sessions");
    assert(forge(dir).length === 1, "still ONE pull request, only because open_pr has a stable key");
  });
}
```

and register it: `"eve-two-sessions": eveTwoSessions` in the `scenarios` object. Run it in the
container:

```powershell
cd $env:TEMP\d35
docker run --rm -v "${PWD}:/lab" -w /lab node:24-bookworm-slim sh -c "npm run install:eve && npm run build && node lab/crash-lab.mjs eve-two-sessions"
#  expected: run_tests done x4, git_commit x2, PRs 1   -> all ok lines, "all scenarios held"
```

Paste your transcript: ...

**What Eve did:** nothing wrong. Each session is its own durable workflow; it resumed the first one
after the kill, exactly as designed. **What I'd change:** make the *session* idempotent too. The
orchestrator derives a session key from the job (`coverage:<repo>:<run-id>`), stores
key → sessionId **before** creating the session (or asks Eve for an existing session by key, if
its API offers one: check), and reuses it on retry. And the human-visible cost (two approval
prompts for one PR) is a reason to dedupe *before* the approval, not only at `open_pr`.

---

## Exercise 2: An exactly-once tool

> Make `git_commit` safe against being run twice with different content, and prove it with the
> naive and the safe version side by side.

Today `gitCommit` just sets `committed: true`: run twice, nothing visible changes, so the danger
is hidden. A real commit run twice with **different content** (the test file was regenerated in
between) creates two commits, or a commit that doesn't match what was tested and approved.

### Safe version (`eve-app/agent/lib/steps.ts`)

```ts
import { createHash } from "node:crypto";

/** Exactly-once per (repo, content): the key is the hash of what is committed. Same content again = no-op.
 *  Different content on a branch that already has a commit = refuse (a human or the model must decide). */
export async function gitCommitSafe(repo: string) {
  ledger({ event: "start", tool: "git_commit", repo });
  maybeDie("git_commit", "before");
  await pause(stepMs());
  const state = readRepo(repo) as { tests: string[]; committed: boolean; commitKey?: string };
  const key = createHash("sha256").update(JSON.stringify([repo, [...state.tests].sort()])).digest("hex").slice(0, 16);
  if (state.commitKey === key) {
    ledger({ event: "done", tool: "git_commit", repo, created: false });
    return { repo, branch: `agent/coverage-${repo}`, key, created: false };
  }
  if (state.commitKey && state.commitKey !== key) {
    throw new Error(`branch agent/coverage-${repo} already has commit ${state.commitKey}; refusing a second, different commit`);
  }
  writeRepo(repo, { ...state, committed: true, commitKey: key } as any);
  maybeDie("git_commit", "after");
  ledger({ event: "done", tool: "git_commit", repo, created: true });
  return { repo, branch: `agent/coverage-${repo}`, key, created: true };
}
```

Point `agent/tools/git_commit.ts` at `gitCommitSafe`. To make the naive one visibly wrong, give it
a counter: `writeRepo(repo, { ...readRepo(repo), committed: true, commits: (readRepo(repo).commits ?? 0) + 1 })`.

### Side by side (`tests/git-commit.test.ts`)

```ts
import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { gitCommit, gitCommitSafe, writeTestFile } from "../eve-app/agent/lib/steps.ts";
import { readRepo, writeRepo } from "../eve-app/agent/lib/lab.ts";

const fresh = () => { process.env.LAB_DIR = mkdtempSync(join(tmpdir(), "commit-")); delete process.env.LAB_DIE_AT; };

test("naive: two runs with different content give two commits", async () => {
  fresh(); await writeTestFile("r"); await gitCommit("r");
  writeRepo("r", { ...readRepo("r"), tests: [...readRepo("r").tests, "tests/test_extra.py"] });
  await gitCommit("r");
  assert.equal((readRepo("r") as any).commits, 2);
});

test("safe: same content twice is one commit", async () => {
  fresh(); await writeTestFile("r");
  assert.equal((await gitCommitSafe("r")).created, true);
  assert.equal((await gitCommitSafe("r")).created, false);
});

test("safe: different content on the same branch is refused", async () => {
  fresh(); await writeTestFile("r"); await gitCommitSafe("r");
  writeRepo("r", { ...readRepo("r"), tests: [...readRepo("r").tests, "tests/test_extra.py"] });
  await assert.rejects(gitCommitSafe("r"), /refusing a second, different commit/);
});
```

```powershell
cd $env:TEMP\d35
node --test tests\git-commit.test.ts            # runs on Windows (no kill involved)
#  expected: ✔ x3
```

Then the crash proof in the container: `LAB_DIE_AT=git_commit:after` on the server
(`withServer(..., { LAB_DIE_AT: "git_commit:after" })` in a copy of `eveStepCrash`) and assert
`commitKey` set once and `count(dir, "done", "git_commit") === 1` after the repeat. Your
transcript: ...

**Note for the grade ("the key that removes it"):** the key is the **content hash**, not the repo
name. A repo-only key would silently drop a legitimately *new* commit; a content key separates
"repeat" from "change".

---

## Exercise 3: A real model

> Replace the scripted model with a real one for one repository. Report how it behaved after an
> `abandoned` call, and the cost of the run. Do not commit credentials.

Not done by me (needs your key; costs money). How:

1. In a copy, `eve-app/agent/agent.ts`: replace `model: scriptedModel as any` with a model id
   (the comment suggests a Gateway id like `"anthropic/claude-sonnet-4.6"`; check Eve's
   `agent-config#set-the-model` doc for the exact form your version takes).
2. The key, for the **session only**, then passed into the container by name (never in a file):

   ```powershell
   $env:AI_GATEWAY_API_KEY = [Net.NetworkCredential]::new('', (Read-Host "AI Gateway key" -AsSecureString)).Password
   docker run --rm -e AI_GATEWAY_API_KEY -v "${PWD}:/lab" -w /lab node:24-bookworm-slim sh -c "npm run install:eve && npm run build && node lab/crash-lab.mjs eve-step-crash"
   Remove-Item Env:\AI_GATEWAY_API_KEY
   ```

   (The variable name depends on the provider you choose: AI Gateway, or a provider package's own
   variable. `-e NAME` without a value copies it from your window.)
3. The scenario assertions are written for the scripted model (exact step counts). With a real
   model, **read** the transcript instead: after `{"outcome":"abandoned"}`, did it repeat
   `write_test_file`, or check first (e.g. call `run_tests`)? Did it ever call `open_pr` twice?
4. **Cost:** a 5-step run is ~6 model calls with a small context: cents. Read the real numbers
   from the provider's usage page, set a spending limit there first, and note: input tokens ...,
   output tokens ..., cost ... .

---

## Exercise 4: Versioning

> Change the agent's tool list between `eve build` runs while a session is parked. Report what
> happens when the session is answered, and which Eve doc says why.

Procedure (container, interactive, so the server and you share it):

```powershell
docker run --rm -it -v "${PWD}:/lab" -w /lab node:24-bookworm-slim bash
```

Inside: `npm run install:eve && npm run build`; start `cd eve-app && npx eve start --port 3121 &`;
create a session with `curl -s -X POST localhost:3121/eve/v1/session -H 'content-type: application/json' -d '{"message":"Improve test coverage. plan=full repo=v-001"}'`
(this is Bash inside the container, so normal quoting); wait until it's parked at approval (the
stream shows `interaction.opened`). Then **stop the server**, change the tools (e.g. rename
`open_pr.ts` to `open_pull_request.ts`, or remove `git_commit`), `npm run build`, start again,
and answer the approval.

What to record: does the parked run continue with the **old** definition (pinned to the workflow
version it started on) or fail on the missing tool? Look for the workflow **spec version** in
`.eve/.workflow-data` (the course pins `EVE_WORKFLOW_SPEC=9` for rc.5) and in `npx eve info`.
Then find the Eve doc page on deployments/versioning that explains it and quote it. Your result: ...
