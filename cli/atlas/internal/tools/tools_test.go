package tools

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/vymarkov/homelab/cli/atlas/internal/tools/pins"
)

func TestVerifySHA256Match(t *testing.T) {
	data := []byte("hello world")
	h := sha256.Sum256(data)
	want := hex.EncodeToString(h[:])
	if err := VerifySHA256(data, want); err != nil {
		t.Fatalf("expected no error, got: %v", err)
	}
}

func TestVerifySHA256Mismatch(t *testing.T) {
	data := []byte("hello world")
	want := "0000000000000000000000000000000000000000000000000000000000000000"
	err := VerifySHA256(data, want)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	got := err.Error()
	if got == "" {
		t.Fatal("error text is empty")
	}
	// error text: "checksum mismatch: got <got>, want <want>"
	if !containsAll(got, "checksum mismatch", want) {
		t.Fatalf("error %q does not contain both hashes", got)
	}
	// Verify the "got" hash is present
	gotHash := sha256.Sum256(data)
	gotHex := hex.EncodeToString(gotHash[:])
	if !containsAll(got, gotHex) {
		t.Fatalf("error %q does not contain got hash %q", got, gotHex)
	}
}

func TestEnsureUsesCache(t *testing.T) {
	tmp := t.TempDir()
	// Pre-seed an executable file
	tool := "k3d"
	version := pins.K3dVersion
	cachePath := filepath.Join(tmp, tool+"-"+version)
	err := os.WriteFile(cachePath, []byte("cached-binary"), 0755)
	if err != nil {
		t.Fatal(err)
	}

	// Override k3dBaseURL to an unreachable URL to confirm no network is used
	originalBaseURL := k3dBaseURL
	k3dBaseURL = "http://127.0.0.1:1/"
	defer func() { k3dBaseURL = originalBaseURL }()

	// Also restore k3dHashes
	originalHashes := k3dHashes
	k3dHashes = pins.K3dSHA256
	defer func() { k3dHashes = originalHashes }()

	path, err := Ensure(context.Background(), tmp, "k3d")
	if err != nil {
		t.Fatalf("Ensure returned error: %v", err)
	}
	if path != cachePath {
		t.Fatalf("expected path %q, got %q", cachePath, path)
	}
}

func TestEnsureK3dDownloadsAndVerifies(t *testing.T) {
	if runtime.GOOS == "darwin" {
		t.Skip("k3d darwin binaries not available in test; skip on macOS")
	}

	tmp := t.TempDir()
	key := runtime.GOOS + "/" + runtime.GOARCH

	// Create a httptest server serving "fake-k3d"
	sha := sha256.Sum256([]byte("fake-k3d"))
	wantHash := hex.EncodeToString(sha[:])

	// Override k3dHashes so the fake binary passes verification
	originalHashes := k3dHashes
	k3dHashes = map[string]string{key: wantHash}
	defer func() { k3dHashes = originalHashes }()

	// Start a local HTTP server
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	server := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/octet-stream")
			io.Copy(w, http.NoBody)
			w.Write([]byte("fake-k3d"))
		}),
	}
	defer server.Close()
	go server.Serve(l)

	originalBaseURL := k3dBaseURL
	k3dBaseURL = "http://" + l.Addr().String() + "/"
	defer func() { k3dBaseURL = originalBaseURL }()

	path, err := Ensure(context.Background(), tmp, "k3d")
	if err != nil {
		t.Fatalf("Ensure returned error: %v", err)
	}

	expectedPath := filepath.Join(tmp, "k3d-"+pins.K3dVersion)
	if path != expectedPath {
		t.Fatalf("expected path %q, got %q", expectedPath, path)
	}

	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0755 {
		t.Fatalf("expected mode 0755, got %04o", info.Mode().Perm())
	}
}

func TestEnsureK3dRejectsBadChecksum(t *testing.T) {
	if runtime.GOOS == "darwin" {
		t.Skip("k3d darwin binaries not available in test; skip on macOS")
	}

	tmp := t.TempDir()

	// Start a local HTTP server serving a different payload
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	server := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Write([]byte("wrong-payload"))
		}),
	}
	defer server.Close()
	go server.Serve(l)

	originalBaseURL := k3dBaseURL
	k3dBaseURL = "http://" + l.Addr().String() + "/"
	defer func() { k3dBaseURL = originalBaseURL }()

	// Use the real hash so verification fails
	originalHashes := k3dHashes
	k3dHashes = pins.K3dSHA256
	defer func() { k3dHashes = originalHashes }()

	_, err = Ensure(context.Background(), tmp, "k3d")
	if err == nil {
		t.Fatal("expected error from bad checksum, got nil")
	}

	// Verify no file was left in cacheDir
	entries, err := os.ReadDir(tmp)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) > 0 {
		t.Fatalf("expected no files in cache dir, found: %v", entries)
	}
}

func TestEnsureTerraformStubbed(t *testing.T) {
	tmp := t.TempDir()

	// Build a zip containing a "terraform" entry, like the release archive.
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.Create("terraform")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write([]byte("stubbed-terraform")); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	archive := buf.Bytes()

	platform := runtime.GOOS + "/" + runtime.GOARCH
	sha := sha256.Sum256(archive)
	originalArchive := downloadTerraformArchive
	originalHashes := pins.TerraformSHA256
	downloadTerraformArchive = func(ctx context.Context, version, plat string) ([]byte, error) {
		return archive, nil
	}
	pins.TerraformSHA256 = map[string]string{platform: hex.EncodeToString(sha[:])}
	defer func() {
		downloadTerraformArchive = originalArchive
		pins.TerraformSHA256 = originalHashes
	}()

	path, err := Ensure(context.Background(), tmp, "terraform")
	if err != nil {
		t.Fatalf("Ensure returned error: %v", err)
	}

	expectedPath := filepath.Join(tmp, "terraform-"+pins.TerraformVersion)
	if path != expectedPath {
		t.Fatalf("expected path %q, got %q", expectedPath, path)
	}

	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0755 {
		t.Fatalf("expected mode 0755, got %04o", info.Mode().Perm())
	}

	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != "stubbed-terraform" {
		t.Fatalf("expected extracted binary content, got %q", data)
	}
}

func TestEnsureUnknownTool(t *testing.T) {
	tmp := t.TempDir()
	_, err := Ensure(context.Background(), tmp, "nonexistent")
	if err == nil {
		t.Fatal("expected error, got nil")
	}
}

func containsAll(s string, subs ...string) bool {
	for _, sub := range subs {
		found := false
		for i := 0; i <= len(s)-len(sub); i++ {
			if s[i:i+len(sub)] == sub {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}
