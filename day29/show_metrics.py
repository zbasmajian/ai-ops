#!/usr/bin/env python3
"""Run every named query in metrics/queries.sql on embedded ClickHouse (chdb) with a few seeded rows, and print the results.

The course only runs these queries inside tests (tests/test_metrics_sql.py). This script shows you the tables
they produce, so you can read what each outcome metric looks like. The rows are the SAME made-up rows the
test seeds (6 changes, 2 incidents, 3 test-run days): the numbers mean nothing about real AI work.

chdb has no Windows wheel, so run it in a Linux container (from the ai-devex folder):

  docker run --rm -v "${PWD}:/src" -v "C:\\Workspace\\aiops-training\\heyjobs-labs\\day29:/labs" -w /src python:3.12-slim `
    sh -c "pip install -q --root-user-action=ignore chdb && python /labs/show_metrics.py metrics"

Written for the heyjobs-labs notes, not part of the course repo.
NOT YET RUN by its author (2026-12-11: the container was stopped for low memory before chdb installed).
It reuses the course test's own SQL loading and seed rows, so it should work; if it doesn't, the test file is the reference."""
import json
import re
import sys
import tempfile
from datetime import datetime, timedelta
from pathlib import Path

from chdb import session


def statements(text):
    return [s.strip() for s in re.sub(r"--[^\n]*", "", text).split(";") if s.strip()]


def named(sql_dir):
    out = {}
    for block in re.split(r"-- name: ", (sql_dir / "queries.sql").read_text())[1:]:
        name, _, rest = block.partition("\n")
        out[name.strip()] = statements(rest)[0]
    return out


def change(author, repo, tier, merged_h, first_review_h, ci1, rework, escaped, failed, cost, tokens, cov=0.0, mut=0.0):
    f = lambda d: d.strftime("%Y-%m-%d %H:%M:%S.000")  # noqa: E731
    t = datetime(2026, 11, 2, 9)
    return {"change_id": f"{repo}-{author}-{tier}-{tokens}", "repo": repo, "author_kind": author, "model_tier": tier,
            "first_commit_at": f(t), "opened_at": f(t + timedelta(hours=1)), "first_review_at": f(t + timedelta(hours=1 + first_review_h)),
            "merged_at": f(t + timedelta(hours=merged_h)), "deployed_at": None, "ci_first_pass": ci1, "review_rounds": 1,
            "reworked": rework, "escaped_defect": escaped, "caused_failure": failed, "cost_usd": cost, "tokens": tokens,
            "coverage_delta": cov, "mutation_delta": mut}


def main(argv):
    sql_dir = Path(argv[0] if argv else "metrics")
    s = session.Session(tempfile.mkdtemp(prefix="ch-"))
    for stmt in statements((sql_dir / "001_ai_tables.sql").read_text()):
        s.query(stmt)
    rows = [change("human", "api", "", 10, 2, 1, 0, 0, 0, 0, 0, 1.0, 2.0), change("human", "api", "", 20, 4, 1, 0, 0, 0, 0, 0, 1.0, 2.0),
            change("ai", "api", "frontier", 6, 1, 1, 0, 0, 0, 2.0, 500000), change("ai", "api", "mid", 8, 1, 0, 1, 0, 0, 0.5, 900000),
            change("ai", "web", "mid", 10, 1, 0, 1, 1, 1, 0.5, 9000000), change("ai", "web", "small", 12, 1, 0, 0, 0, 0, 0.1, 100)]
    s.query("INSERT INTO ai.changes FORMAT JSONEachRow " + "\n".join(json.dumps(r) for r in rows))
    inc = [{"incident_id": "i1", "repo": "api", "opened_at": "2026-11-02 10:00:00.000", "resolved_at": "2026-11-02 14:00:00.000", "resolved_by": "human"},
           {"incident_id": "i2", "repo": "api", "opened_at": "2026-11-02 10:00:00.000", "resolved_at": "2026-11-02 11:00:00.000", "resolved_by": "ai-assisted"}]
    s.query("INSERT INTO ai.incidents FORMAT JSONEachRow " + "\n".join(json.dumps(r) for r in inc))
    s.query("INSERT INTO ai.test_runs VALUES ('2026-11-02','t1',100,5),('2026-11-02','t2',100,1),('2026-11-03','t1',100,0)")
    for name, q in named(sql_dir).items():
        print(f"== {name}")
        print(s.query(q, "PrettyCompactNoEscapes").bytes().decode().rstrip())
        print()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
