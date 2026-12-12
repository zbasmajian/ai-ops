// Starter service (Go). Replace the / route with your own; keep /healthz, /readyz and /version.
package main

import (
	"encoding/json"
	"log"
	"net/http"
	"os"
)

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

// newHandler builds the routes without listening: tests call it with httptest (the seam from Day 9).
func newHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"app": "__APP__", "message": "hello from the paved road"})
	})
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("/readyz", func(w http.ResponseWriter, r *http.Request) {
		// No database driver in the Go starter: ready as soon as it serves. Add a ping here when you add a DB.
		writeJSON(w, 200, map[string]string{"status": "ready"})
	})
	mux.HandleFunc("/version", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"version": env("APP_VERSION", "dev"), "git_sha": env("GIT_SHA", "unknown")})
	})
	return mux
}

func main() {
	addr := ":" + env("PORT", "8080")
	log.Printf("__APP__ listening on %s", addr)
	log.Fatal(http.ListenAndServe(addr, newHandler()))
}
