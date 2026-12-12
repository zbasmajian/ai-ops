"""Exercise 5: NightlySalesReportWorkflow. Deterministic: no clock, no network, no files here (see activities.py)."""
from datetime import timedelta

from temporalio import workflow
from temporalio.common import RetryPolicy

with workflow.unsafe.imports_passed_through():
    from activities import fetch_orders, publish_report, render_report

# The shop API can be down for a while: retry with capped backoff, but give up after 10 attempts.
SHOP_RETRY = RetryPolicy(
    initial_interval=timedelta(seconds=5),
    backoff_coefficient=2.0,
    maximum_interval=timedelta(minutes=1),
    maximum_attempts=10,
    non_retryable_error_types=["BadInput"],
)


@workflow.defn
class NightlySalesReportWorkflow:
    @workflow.run
    async def run(self, day: str) -> str:
        orders = await workflow.execute_activity(
            fetch_orders, day, start_to_close_timeout=timedelta(seconds=30), retry_policy=SHOP_RETRY
        )
        csv_text = await workflow.execute_activity(
            render_report, args=[day, orders], start_to_close_timeout=timedelta(minutes=5)
        )
        return await workflow.execute_activity(
            publish_report, args=[day, csv_text],
            start_to_close_timeout=timedelta(minutes=1),
            retry_policy=RetryPolicy(maximum_attempts=3),
        )
