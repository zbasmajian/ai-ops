"""Exercise 5: a "nightly sales report" script converted into Temporal activities.

The original script (see README.md in this folder) did three things in one function, top to bottom:
  1. pull yesterday's orders from the shop API          -> fetch_orders     (network, can be down)
  2. render a CSV summary                               -> render_report    (pure work, can be slow)
  3. upload it to object storage and post the link      -> publish_report   (side effect: must not run twice)

Each step is now an activity: it may use the clock, the network and files. The workflow (workflow.py) only orders them.
Behaviour for the demo is switched with environment variables, like the course's activities.py:
  SHOP_FAIL_TIMES (default 0)   fetch_orders fails this many attempts, then works
"""
import os

from temporalio import activity
from temporalio.exceptions import ApplicationError


@activity.defn
async def fetch_orders(day: str) -> list[dict]:
    attempt = activity.info().attempt
    if attempt <= int(os.environ.get("SHOP_FAIL_TIMES", "0")):
        raise ConnectionError(f"shop API unavailable (simulated, attempt {attempt})")
    if not day or len(day) != 10:
        # Bad input will not fix itself on a retry: fail fast.
        raise ApplicationError(f"invalid day {day!r}, want YYYY-MM-DD", type="BadInput", non_retryable=True)
    return [{"sku": "A-1", "qty": 2, "price": 10.0}, {"sku": "B-7", "qty": 1, "price": 25.5}]


@activity.defn
async def render_report(day: str, orders: list[dict]) -> str:
    lines = ["sku,qty,revenue"] + [f"{o['sku']},{o['qty']},{o['qty'] * o['price']:.2f}" for o in orders]
    activity.logger.info("rendered %d lines for %s", len(lines), day)
    return "\n".join(lines) + "\n"


@activity.defn
async def publish_report(day: str, csv_text: str) -> str:
    # In real life: PUT s3://reports/sales-<day>.csv with the key as the idempotency key, so a retry overwrites
    # the same object instead of creating a second one, then post the link to chat.
    key = f"reports/sales-{day}.csv"
    activity.logger.info("published %s (%d bytes)", key, len(csv_text))
    return key


ALL_ACTIVITIES = [fetch_orders, render_report, publish_report]
