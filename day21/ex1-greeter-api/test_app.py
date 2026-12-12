"""One test per endpoint, plus the failing-readiness case (Day 21, Exercise 1)."""
import app as greeter_app


def client():
    greeter_app.app.config["TESTING"] = True
    return greeter_app.app.test_client()


def test_greet():
    assert client().get("/greet?name=Ada").get_json()["message"] == "Hello, Ada!"


def test_healthz_is_ok():
    resp = client().get("/healthz")
    assert resp.status_code == 200
    assert resp.get_json() == {"status": "ok"}


def test_readyz_ready_without_dependency(monkeypatch):
    monkeypatch.delenv("DEPENDENCY_URL", raising=False)
    resp = client().get("/readyz")
    assert resp.status_code == 200
    assert resp.get_json()["status"] == "ready"


def test_readyz_fails_when_dependency_is_down(monkeypatch):
    # port 9 on localhost: nothing listens there, so the connection is refused at once
    monkeypatch.setenv("DEPENDENCY_URL", "http://127.0.0.1:9/healthz")
    resp = client().get("/readyz")
    assert resp.status_code == 503
    assert resp.get_json() == {"status": "not ready", "dependency": "unavailable"}


def test_healthz_stays_ok_when_dependency_is_down(monkeypatch):
    # liveness must NOT follow the dependency, or Kubernetes would restart a healthy pod in a loop
    monkeypatch.setenv("DEPENDENCY_URL", "http://127.0.0.1:9/healthz")
    assert client().get("/healthz").status_code == 200


def test_version(monkeypatch):
    monkeypatch.setenv("APP_VERSION", "1.0.0")
    monkeypatch.setenv("GIT_SHA", "abc1234")
    assert client().get("/version").get_json() == {"service": "greeter-api", "version": "1.0.0", "commit": "abc1234"}
