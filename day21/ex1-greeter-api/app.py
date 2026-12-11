"""greeter-api: my own small REST app (Day 21, Exercise 1), built on greeter.py from hello-labs.

GET /greet?name=Ada   the business endpoint
GET /healthz          liveness: the process answers. Checks NOTHING else on purpose (a dead dependency
                      must not make Kubernetes restart this pod: restarting would not fix the dependency).
GET /readyz           readiness: can this pod serve traffic right now? Checks the dependency in
                      DEPENDENCY_URL (if set) and returns 503 when it is unreachable, so the Service stops
                      sending traffic here until it is back.
GET /version          which build is running: APP_VERSION and GIT_SHA from the environment.
"""
import os

import requests
from flask import Flask, jsonify, request

from greeter import greeting

app = Flask(__name__)
SERVICE = "greeter-api"


@app.get("/greet")
def greet():
    return jsonify(message=greeting(request.args.get("name")), service=SERVICE)


@app.get("/healthz")
def healthz():
    return jsonify(status="ok")


@app.get("/readyz")
def readyz():
    url = os.environ.get("DEPENDENCY_URL", "")
    if not url:
        return jsonify(status="ready", dependency="not configured")
    try:
        resp = requests.get(url, timeout=1)
        resp.raise_for_status()
    except requests.RequestException:
        # never leak the error text (hostnames, ports) to callers; it is in the pod log if needed
        return jsonify(status="not ready", dependency="unavailable"), 503
    return jsonify(status="ready", dependency="ok")


@app.get("/version")
def version():
    return jsonify(
        service=SERVICE,
        version=os.environ.get("APP_VERSION", "dev"),
        commit=os.environ.get("GIT_SHA", "unknown"),
    )


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", "8080")))
