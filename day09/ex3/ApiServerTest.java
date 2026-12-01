package com.example;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.sun.net.httpserver.HttpServer;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Starts the real API on an OS-assigned port (0) and exercises the handlers over HTTP,
 * so the server wiring, routing, query parsing and JSON responses are all covered
 * without hard-coding a port and without needing a database (PGHOST is unset).
 *
 * Apply the companion Api refactor (extract buildServer(int)) to day-04/java-app, drop
 * this file in src/test/java/com/example/, and `mvn clean test` -> coverage ~51%.
 */
class ApiServerTest {

    private HttpServer server;
    private HttpClient client;
    private String base;

    @BeforeEach
    void start() throws Exception {
        server = Api.buildServer(0);                 // port 0 -> OS picks a free port
        server.start();
        base = "http://localhost:" + server.getAddress().getPort();
        client = HttpClient.newHttpClient();
    }

    @AfterEach
    void stop() {
        server.stop(0);
    }

    private HttpResponse<String> get(String path) throws Exception {
        return client.send(HttpRequest.newBuilder(URI.create(base + path)).GET().build(),
                HttpResponse.BodyHandlers.ofString());
    }

    @Test
    void rootGreetsAndReportsPod() throws Exception {
        HttpResponse<String> r = get("/?name=Ada");
        assertEquals(200, r.statusCode());
        assertTrue(r.body().contains("\"message\":\"Hello, Ada!\""));
        assertTrue(r.body().contains("\"served_by\":\"java\""));
        assertTrue(r.body().contains("\"pod\":"));
    }

    @Test
    void healthzIsOk() throws Exception {
        HttpResponse<String> r = get("/healthz");
        assertEquals(200, r.statusCode());
        assertTrue(r.body().contains("\"status\":\"ok\""));
    }

    @Test
    void readyzWithoutDbIsReady() throws Exception {
        HttpResponse<String> r = get("/readyz");
        assertEquals(200, r.statusCode());
        assertTrue(r.body().contains("not configured"));
    }

    @Test
    void versionNamesService() throws Exception {
        HttpResponse<String> r = get("/version");
        assertEquals(200, r.statusCode());
        assertTrue(r.body().contains("\"service\":\"hello-java\""));
    }

    @Test
    void greetingsGetWithoutDbIsEmpty() throws Exception {
        HttpResponse<String> r = get("/greetings");
        assertEquals(200, r.statusCode());
        assertEquals("{\"greetings\":[]}", r.body());
    }

    @Test
    void greetingsPostWithoutDbReturns503() throws Exception {
        HttpResponse<String> r = client.send(
                HttpRequest.newBuilder(URI.create(base + "/greetings?name=Ada"))
                        .POST(HttpRequest.BodyPublishers.noBody()).build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(503, r.statusCode());
        assertTrue(r.body().contains("PGHOST is not set"));
    }
}
