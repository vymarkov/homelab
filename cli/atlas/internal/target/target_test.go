package target

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"k8s.io/client-go/tools/clientcmd"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"
)

// buildTestKubeconfig returns a kubeconfig with two contexts ("a" and "b")
// that differ in server URL and CA data.
func buildTestKubeconfig(t *testing.T) []byte {
	t.Helper()
	cfg := &clientcmdapi.Config{
		CurrentContext: "b",
		Contexts: map[string]*clientcmdapi.Context{
			"a": {Cluster: "cluster-a", AuthInfo: "user-a"},
			"b": {Cluster: "cluster-b", AuthInfo: "user-b"},
		},
		Clusters: map[string]*clientcmdapi.Cluster{
			"cluster-a": {
				Server:                   "https://server-a.example.com:6443",
				CertificateAuthorityData: []byte("AAAAAAAACARCA1"),
			},
			"cluster-b": {
				Server:                   "https://server-b.example.com:6443",
				CertificateAuthorityData: []byte("BBBBBBBBB2RCAB2"),
			},
		},
		AuthInfos: map[string]*clientcmdapi.AuthInfo{
			"user-a": {Token: "token-a"},
			"user-b": {Token: "token-b"},
		},
	}
	data, err := clientcmd.Write(*cfg)
	if err != nil {
		t.Fatalf("write kubeconfig: %v", err)
	}
	return data
}

func TestResolveLocalID(t *testing.T) {
	dir := t.TempDir()
	// repoRoot is a directory that looks like a repo root (just a temp dir)
	target, err := ResolveLocal(dir, "atlas")
	if err != nil {
		t.Fatalf("ResolveLocal: %v", err)
	}
	if want := "local-atlas"; target.ID != want {
		t.Errorf("ID = %q, want %q", target.ID, want)
	}
	expectedDir := filepath.Join(dir, ".atlas", "clusters", "local-atlas")
	if target.Dir != expectedDir {
		t.Errorf("Dir = %q, want %q", target.Dir, expectedDir)
	}
	expectedKC := filepath.Join(expectedDir, "kubeconfig")
	if target.Kubeconfig != expectedKC {
		t.Errorf("Kubeconfig = %q, want %q", target.Kubeconfig, expectedKC)
	}
	if !target.Local {
		t.Error("Local should be true")
	}
	if target.K3dName != "atlas" {
		t.Errorf("K3dName = %q, want %q", target.K3dName, "atlas")
	}
}

func TestResolveLocalRejectsEmptyName(t *testing.T) {
	dir := t.TempDir()
	_, err := ResolveLocal(dir, "")
	if err == nil {
		t.Fatal("expected error for empty k3dName")
	}
}

func TestDirIs0700(t *testing.T) {
	dir := t.TempDir()
	_, err := ResolveLocal(dir, "atlas")
	if err != nil {
		t.Fatalf("ResolveLocal: %v", err)
	}

	for _, path := range []string{
		filepath.Join(dir, ".atlas"),
		filepath.Join(dir, ".atlas", "clusters"),
		filepath.Join(dir, ".atlas", "clusters", "local-atlas"),
	} {
		info, err := os.Stat(path)
		if err != nil {
			t.Fatalf("Stat(%q): %v", path, err)
		}
		mode := info.Mode() & 0777
		if mode != 0700 {
			t.Errorf("mode of %s = %04o, want 0700", path, mode)
		}
	}
}

func TestFlattenKeepsOnlySelectedContext(t *testing.T) {
	raw := buildTestKubeconfig(t)
	out := filepath.Join(t.TempDir(), "kubeconfig")

	if err := FlattenKubeconfig(raw, "b", out); err != nil {
		t.Fatalf("FlattenKubeconfig: %v", err)
	}

	// Check file mode
	info, err := os.Stat(out)
	if err != nil {
		t.Fatalf("Stat output: %v", err)
	}
	if info.Mode().Perm() != 0600 {
		t.Errorf("output mode = %04o, want 0600", info.Mode().Perm())
	}

	// Load and verify
	cfg, err := clientcmd.LoadFromFile(out)
	if err != nil {
		t.Fatalf("LoadFile: %v", err)
	}

	if cfg.CurrentContext != "b" {
		t.Errorf("CurrentContext = %q, want %q", cfg.CurrentContext, "b")
	}
	if len(cfg.Contexts) != 1 {
		t.Errorf("contexts = %d, want 1", len(cfg.Contexts))
	}
	if _, ok := cfg.Contexts["b"]; !ok {
		t.Error("missing context 'b'")
	}
	if len(cfg.Clusters) != 1 {
		t.Errorf("clusters = %d, want 1", len(cfg.Clusters))
	}
	if len(cfg.AuthInfos) != 1 {
		t.Errorf("authInfos = %d, want 1", len(cfg.AuthInfos))
	}
}

func TestFlattenUnknownContext(t *testing.T) {
	raw := buildTestKubeconfig(t)
	out := filepath.Join(t.TempDir(), "kubeconfig")
	err := FlattenKubeconfig(raw, "nonexistent", out)
	if err == nil {
		t.Fatal("expected error for unknown context")
	}
}

func TestRecordFromKubeconfig(t *testing.T) {
	raw := buildTestKubeconfig(t)
	rec, err := RecordFromKubeconfig(raw, "b")
	if err != nil {
		t.Fatalf("RecordFromKubeconfig: %v", err)
	}
	if rec.Server != "https://server-b.example.com:6443" {
		t.Errorf("Server = %q, want %q", rec.Server, "https://server-b.example.com:6443")
	}
	// CA fingerprint = sha256 of CA bytes, lowercase hex
	caBytes := []byte("BBBBBBBBB2RCAB2")
	hash := sha256.Sum256(caBytes)
	expected := hex.EncodeToString(hash[:])
	if rec.CAFingerprint != expected {
		t.Errorf("CAFingerprint = %q, want %q", rec.CAFingerprint, expected)
	}
}

func TestCheckRecordFirstUseWritesFile(t *testing.T) {
	dir := t.TempDir()
	target := Target{ID: "local-test", Dir: dir, Kubeconfig: filepath.Join(dir, "kubeconfig"), Local: true, K3dName: "test"}
	rec := Record{Server: "https://server-b.example.com:6443", CAFingerprint: "abc123"}
	if err := target.CheckRecord(rec); err != nil {
		t.Fatalf("CheckRecord: %v", err)
	}
	data, err := os.ReadFile(filepath.Join(dir, "target.json"))
	if err != nil {
		t.Fatalf("ReadFile target.json: %v", err)
	}
	info, err := os.Stat(filepath.Join(dir, "target.json"))
	if err != nil {
		t.Fatalf("Stat target.json: %v", err)
	}
	if info.Mode().Perm() != 0600 {
		t.Errorf("target.json mode = %04o, want 0600", info.Mode().Perm())
	}
	if len(data) == 0 {
		t.Fatal("target.json is empty")
	}
}

func TestCheckRecordSameOK(t *testing.T) {
	dir := t.TempDir()
	target := Target{ID: "local-test", Dir: dir, Kubeconfig: filepath.Join(dir, "kubeconfig"), Local: true, K3dName: "test"}
	rec := Record{Server: "https://server-b.example.com:6443", CAFingerprint: "abc123"}
	// First use writes the file
	if err := target.CheckRecord(rec); err != nil {
		t.Fatalf("first CheckRecord: %v", err)
	}
	// Second use with same record should be OK
	if err := target.CheckRecord(rec); err != nil {
		t.Fatalf("second CheckRecord same record: %v", err)
	}
}

func TestCheckRecordMismatchRefuses(t *testing.T) {
	dir := t.TempDir()
	target := Target{ID: "local-test", Dir: dir, Kubeconfig: filepath.Join(dir, "kubeconfig"), Local: true, K3dName: "test"}
	// First use writes the file with one record
	rec1 := Record{Server: "https://server-b.example.com:6443", CAFingerprint: "abc123"}
	if err := target.CheckRecord(rec1); err != nil {
		t.Fatalf("first CheckRecord: %v", err)
	}
	// Second use with a different record
	rec2 := Record{Server: "https://server-c.example.com:6443", CAFingerprint: "def456"}
	err := target.CheckRecord(rec2)
	if err == nil {
		t.Fatal("expected error for mismatch")
	}
	msg := err.Error()
	// Error must name both servers
	if !contains(msg, "https://server-b.example.com:6443") {
		t.Errorf("error %q does not mention first server", msg)
	}
	if !contains(msg, "https://server-c.example.com:6443") {
		t.Errorf("error %q does not mention second server", msg)
	}
	// Error must say the target was created for another cluster
	if !contains(msg, "another cluster") {
		t.Errorf("error %q does not mention another cluster", msg)
	}
	// Error must NOT contain CA fingerprint strings
	if contains(msg, "abc123") {
		t.Error("error must not contain CA fingerprint data")
	}
	if contains(msg, "def456") {
		t.Error("error must not contain CA fingerprint data")
	}
}

func contains(s, substr string) bool {
	return len(s) >= len(substr) && (s == substr || len(substr) == 0 || func() bool {
		for i := 0; i <= len(s)-len(substr); i++ {
			if s[i:i+len(substr)] == substr {
				return true
			}
		}
		return false
	}())
}

func TestResolveLocalRejectsPathLikeName(t *testing.T) {
	for _, name := range []string{"../x", "a/b", "A", "-a", "a_b"} {
		if _, err := ResolveLocal(t.TempDir(), name); err == nil {
			t.Errorf("ResolveLocal(%q): want error", name)
		}
	}
}

func TestCheckRecordSameServerDifferentCA(t *testing.T) {
	tg, err := ResolveLocal(t.TempDir(), "atlas")
	if err != nil {
		t.Fatal(err)
	}
	if err := tg.CheckRecord(Record{Server: "https://a:6443", CAFingerprint: "aa"}); err != nil {
		t.Fatal(err)
	}
	err = tg.CheckRecord(Record{Server: "https://a:6443", CAFingerprint: "bb"})
	if err == nil || !strings.Contains(err.Error(), "certificate authority") {
		t.Fatalf("error = %v; want CA mismatch message", err)
	}
}
