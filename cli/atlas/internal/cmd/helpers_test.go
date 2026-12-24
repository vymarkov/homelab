package cmd

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestRepoRootFindsGit(t *testing.T) {
	tmp := t.TempDir()
	// Create .git as a file (gitlink style).
	if err := os.WriteFile(filepath.Join(tmp, ".git"), []byte("gitdir: .git"), 0644); err != nil {
		t.Fatal(err)
	}
	got, err := RepoRoot(tmp)
	if err != nil {
		t.Fatalf("RepoRoot(%q) error: %v", tmp, err)
	}
	if got != tmp {
		t.Errorf("RepoRoot(%q) = %q, want %q", tmp, got, tmp)
	}
}

func TestRepoRootFindsAtlasYAML(t *testing.T) {
	tmp := t.TempDir()
	if err := os.WriteFile(filepath.Join(tmp, "atlas.yaml"), []byte{}, 0644); err != nil {
		t.Fatal(err)
	}
	got, err := RepoRoot(tmp)
	if err != nil {
		t.Fatalf("RepoRoot(%q) error: %v", tmp, err)
	}
	if got != tmp {
		t.Errorf("RepoRoot(%q) = %q, want %q", tmp, got, tmp)
	}
}

func TestRepoRootFindsGitInParent(t *testing.T) {
	top := t.TempDir()
	if err := os.MkdirAll(filepath.Join(top, ".git"), 0755); err != nil {
		t.Fatal(err)
	}
	sub := filepath.Join(top, "a", "b", "c")
	if err := os.MkdirAll(sub, 0755); err != nil {
		t.Fatal(err)
	}
	got, err := RepoRoot(sub)
	if err != nil {
		t.Fatalf("RepoRoot(%q) error: %v", sub, err)
	}
	if got != top {
		t.Errorf("RepoRoot(%q) = %q, want %q", sub, got, top)
	}
}

func TestRepoRootNone(t *testing.T) {
	tmp := t.TempDir()
	// tmp has no .git or atlas.yaml; its parent is a temp dir too.
	// Walk up past tmp will hit / which has no .git/atlas.yaml.
	_, err := RepoRoot(tmp)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
}

func TestStateHasDataMissing(t *testing.T) {
	if StateHasData(t.TempDir()) {
		t.Error("missing tfstate should be false")
	}
}

func TestStateHasDataEmptyResources(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "terraform.tfstate"), []byte(`{"resources":[]}`), 0644)
	if StateHasData(dir) {
		t.Error("empty resources should be false")
	}
}

func TestStateHasDataOneResource(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "terraform.tfstate"), []byte(`{"resources":[{"type":"test"}]}`), 0644)
	if !StateHasData(dir) {
		t.Error("one resource should be true")
	}
}

func TestStateHasDataGarbage(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "terraform.tfstate"), []byte("not json"), 0644)
	if StateHasData(dir) {
		t.Error("garbage JSON should be false")
	}
}

func TestHTTPProbe(t *testing.T) {
	ctx := context.Background()

	// 200 OK
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer ts.Close()
	ok, err := HTTPProbe(ctx, ts.URL)
	if err != nil {
		t.Fatalf("HTTPProbe 200 error: %v", err)
	}
	if !ok {
		t.Error("HTTPProbe 200 should be true")
	}

	// 302 redirect (no follow)
	ts302 := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Location", "https://example.com")
		w.WriteHeader(http.StatusFound)
	}))
	defer ts302.Close()
	ok, err = HTTPProbe(ctx, ts302.URL)
	if err != nil {
		t.Fatalf("HTTPProbe 302 error: %v", err)
	}
	if !ok {
		t.Error("HTTPProbe 302 should be true")
	}

	// 204 No Content
	ts204 := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer ts204.Close()
	ok, err = HTTPProbe(ctx, ts204.URL)
	if err != nil {
		t.Fatalf("HTTPProbe 204 error: %v", err)
	}
	if !ok {
		t.Error("HTTPProbe 204 should be true")
	}

	// 500
	ts500 := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer ts500.Close()
	ok, err = HTTPProbe(ctx, ts500.URL)
	if err != nil {
		t.Fatalf("HTTPProbe 500 error: %v", err)
	}
	if ok {
		t.Error("HTTPProbe 500 should be false")
	}

	// Closed server => error
	tsClosed := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	tsClosed.Close()
	_, err = HTTPProbe(ctx, tsClosed.URL)
	if err == nil {
		t.Fatal("closed server should return error")
	}
}
