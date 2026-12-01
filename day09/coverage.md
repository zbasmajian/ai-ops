# Day 9 · Exercise 3 — Raise Java coverage

Raise coverage above **40%**. `Api` was hard to test because `main()` binds a fixed port
and starts the server, so none of the request handlers ran under test. The fix (per the
brief): make the handlers reachable **without owning a socket** — refactor so the server
can be built and started on **port 0** in a test.

## Baseline — 9.5%

```
Greeter   100%     (pure logic, already fully tested)
Api         6.3%   (only jsonEscape + versionJson were reachable)
HelloDb     8.2%   (only env(); the rest talks to Postgres)
TOTAL       9.5%   (47 / 495 instructions)
```
The handlers, routing, `send`, `query`, `host`, `greetingsJson` — all of it sat behind
`main()` and never executed.

## The refactor — extract `buildServer(int port)`

`main()` did two jobs: *decide the port / start* (I/O) and *wire the routes* (logic worth
testing). I split them so the wiring returns a server that isn't started yet:

```java
/** Build the configured HTTP server WITHOUT starting it, so tests can start it on port 0. */
static HttpServer buildServer(int port) throws IOException {
    String pod = host();
    HttpServer server = HttpServer.create(new InetSocketAddress(port), 0);
    server.createContext("/", ex -> { ... });        // all the existing handlers, unchanged
    server.createContext("/healthz", ...);
    server.createContext("/readyz",  ...);
    server.createContext("/version", ...);
    server.createContext("/greetings", ...);
    return server;                                     // <-- returned, not started
}

public static void main(String[] args) throws Exception {
    int port = Integer.parseInt(HelloDb.env("PORT", "8080"));
    HttpServer server = buildServer(port);             // main now only reads env + starts
    server.start();
    System.out.println("Java API listening on port " + port);
}
```
No handler logic changed — it just moved behind a seam a test can grab.

## The test — start on port 0, drive over real HTTP

`ApiServerTest` starts the real server on port 0 (the OS picks a free port), reads back the
assigned port, and exercises every route with the JDK's `HttpClient` — no hard-coded port,
no database (PGHOST is unset, so `useDb()` is false and the DB branches are skipped safely):

```java
server = Api.buildServer(0);
server.start();
base = "http://localhost:" + server.getAddress().getPort();
// GET /?name=Ada -> 200 "Hello, Ada!"; /healthz -> ok; /readyz -> "not configured";
// /version -> "hello-java"; GET /greetings -> {"greetings":[]}; POST /greetings -> 503
```

Six tests cover `buildServer`, all five route handlers, `send`, `query`, `host`,
`versionJson`, `greetingsJson` (empty path) and `useDb`.

## Result — 51%

```
mvn clean test   ->  Tests run: 15, Failures: 0, Errors: 0
Greeter   100%
Api        59.8%   (was 6.3%)
HelloDb     8.2%   (unchanged — see below)
TOTAL      51%     (255 / 500 instructions)   ✅ > 40%
```

`HelloDb` stays low on purpose: it's almost entirely JDBC I/O (connect, create table,
insert, query Postgres). Testing it means either a real database or a refactor to inject a
connection — out of scope here, and exactly the point of the lesson: **keep logic out of
I/O code.** `Greeter` is 100% because it's pure logic with no I/O, which is why it was
trivially testable from day one.

## Takeaways

- The way to test I/O-bound code is to **put a seam between the wiring and the I/O**.
  Extracting `buildServer()` made the handlers reachable without `main()` owning a port.
- **Binding to port 0** is the standard trick for server tests: the OS hands you a free
  port, so tests never collide and never hard-code a number.
- Coverage follows design. Pure logic (`Greeter`) tests itself; I/O code (`HelloDb`) resists
  until you separate the logic from the I/O. Chase *meaningful* coverage, not a number —
  the DB code left uncovered is a deliberate, documented choice, not an oversight.
