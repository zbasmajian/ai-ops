# Exercise 5: a script converted to a Temporal workflow

The script I started from (the "template" shape: one function, top to bottom, hand-made retries):

```python
def nightly_report(day):
    for attempt in range(5):                       # hand-made retry, retries everything
        try:
            orders = requests.get(f"{SHOP}/orders?day={day}", timeout=30).json(); break
        except Exception:
            time.sleep(2 ** attempt)
    csv_text = render(orders)
    s3.put_object(Bucket="reports", Key=f"sales-{day}.csv", Body=csv_text)
    post_to_chat(f"report for {day} is ready")
```

| Before | After |
|---|---|
| one function | 3 activities (`activities.py`) + 1 workflow (`workflow.py`) |
| retry loop in code, retries bugs too | `RetryPolicy` on `fetch_orders`: capped backoff, 10 attempts, `BadInput` not retried |
| no timeouts | `start_to_close_timeout` on every activity |
| crash = start again from the top | a crash after `render_report` resumes at `publish_report` |
| no tests | 4 time-skipping tests (`tests/test_report.py`), one where the shop API fails twice |

Run the tests (PowerShell, from this folder, with the Day 27 venv active):

```powershell
pip install -r ..\..\..\day-27-durable-workflows-temporal\temporal\python\requirements-dev.txt
pytest -v
```
