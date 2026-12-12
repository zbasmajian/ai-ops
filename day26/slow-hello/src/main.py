"""Exercise 2: python-hello with a deliberate sleep, to hit the function's timeout.

SLEEP_SECONDS (function variable, default 20) is longer than the 15 s timeout in appwrite.config.json.
"""
import os
import time


def main(context):
    seconds = int(os.environ.get("SLEEP_SECONDS", "20"))
    context.log(f"sleeping {seconds}s")          # appears in the logs only if the execution finishes
    time.sleep(seconds)
    context.log("woke up")
    return context.res.json({"slept": seconds})
