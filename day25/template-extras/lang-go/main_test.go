package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func get(t *testing.T, path string) (*httptest.ResponseRecorder, map[string]string) {
	t.Helper()
	rec := httptest.NewRecorder()
	newHandler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
	var body map[string]string
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("%s: not JSON: %v", path, err)
	}
	return rec, body
}

func TestHealthReadyVersion(t *testing.T) {
	t.Setenv("APP_VERSION", "")
	for _, p := range []string{"/healthz", "/readyz", "/version"} {
		if rec, _ := get(t, p); rec.Code != 200 {
			t.Errorf("%s: got %d, want 200", p, rec.Code)
		}
	}
	if _, body := get(t, "/version"); body["version"] != "dev" {
		t.Errorf("version: got %q, want dev", body["version"])
	}
}
