"""Time-skipping tests for NightlySalesReportWorkflow. Fake activities with the real names, like the course's tests."""
import uuid

import pytest
from temporalio import activity
from temporalio.client import WorkflowFailureError
from temporalio.exceptions import ApplicationError
from temporalio.testing import WorkflowEnvironment
from temporalio.worker import Worker

from workflow import NightlySalesReportWorkflow

QUEUE = "ex5"


class Fakes:
    def __init__(self, shop_failures=0, bad_input=False):
        self.calls, self.shop_attempts, self.shop_failures, self.bad_input = [], 0, shop_failures, bad_input

    def activities(self):
        @activity.defn(name="fetch_orders")
        async def fetch_orders(day: str) -> list[dict]:
            self.calls.append("fetch_orders")
            self.shop_attempts += 1
            if self.bad_input:
                raise ApplicationError("bad day", type="BadInput", non_retryable=True)
            if self.shop_attempts <= self.shop_failures:
                raise ConnectionError("shop down")
            return [{"sku": "A-1", "qty": 1, "price": 1.0}]

        @activity.defn(name="render_report")
        async def render_report(day: str, orders: list[dict]) -> str:
            self.calls.append("render_report")
            return "csv"

        @activity.defn(name="publish_report")
        async def publish_report(day: str, csv_text: str) -> str:
            self.calls.append("publish_report")
            return f"reports/sales-{day}.csv"

        return [fetch_orders, render_report, publish_report]


@pytest.fixture
async def env():
    async with await WorkflowEnvironment.start_time_skipping() as e:
        yield e


async def run(env, fakes, day="2026-12-10"):
    async with Worker(env.client, task_queue=QUEUE, workflows=[NightlySalesReportWorkflow], activities=fakes.activities()):
        return await env.client.execute_workflow(NightlySalesReportWorkflow.run, day, id=f"t-{uuid.uuid4()}", task_queue=QUEUE)


async def test_happy_path(env):
    fakes = Fakes()
    assert await run(env, fakes) == "reports/sales-2026-12-10.csv"
    assert fakes.calls == ["fetch_orders", "render_report", "publish_report"]


async def test_shop_fails_twice_then_works(env):
    fakes = Fakes(shop_failures=2)
    assert await run(env, fakes) == "reports/sales-2026-12-10.csv"
    assert fakes.shop_attempts == 3                      # 2 failures + 1 success; the backoff was skipped by the test server
    assert fakes.calls.count("publish_report") == 1      # the side effect ran exactly once


async def test_bad_input_is_not_retried(env):
    fakes = Fakes(bad_input=True)
    with pytest.raises(WorkflowFailureError):
        await run(env, fakes, day="yesterday")
    assert fakes.calls == ["fetch_orders"]               # one attempt, nothing published


async def test_shop_down_for_good_gives_up_after_ten_attempts(env):
    fakes = Fakes(shop_failures=1000)
    with pytest.raises(WorkflowFailureError):
        await run(env, fakes)
    assert fakes.shop_attempts == 10 and "publish_report" not in fakes.calls
