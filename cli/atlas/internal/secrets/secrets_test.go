package secrets

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"filippo.io/age"
	"github.com/vymarkov/homelab/cli/atlas/internal/config"
)

// mockStore is a simple in-memory Store for testing Resolve.
type mockStore struct {
	data map[string]string
}

func (m *mockStore) Lookup(dotted string) (string, bool, error) {
	v, ok := m.data[dotted]
	return v, ok, nil
}

// fixtureStore returns a Store backed by the committed testdata/secrets.enc.yaml.
func fixtureStore(t *testing.T) Store {
	t.Helper()
	ageKey := filepath.Join("testdata", "age.key")
	abs, err := filepath.Abs(ageKey)
	if err != nil {
		t.Fatalf("abs path for age.key: %v", err)
	}
	t.Setenv("SOPS_AGE_KEY_FILE", abs)
	t.Setenv("SOPS_AGE_KEY", "")
	s, err := OpenSOPS(filepath.Join("testdata", "secrets.enc.yaml"))
	if err != nil {
		t.Fatalf("OpenSOPS: %v", err)
	}
	return s
}

func TestResolveDottedKey(t *testing.T) {
	s := &mockStore{data: map[string]string{"argocd.github_token": "ghp_test_token"}}
	entry := config.MapEntry{Key: "argocd.github_token", Sensitive: true}
	resolved, err := Resolve(s, map[string]config.MapEntry{"argocd_github_token": entry})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(resolved) != 1 {
		t.Fatalf("expected 1 resolved, got %d", len(resolved))
	}
	r := resolved[0]
	if r.Name != "argocd_github_token" {
		t.Errorf("Name = %q; want the map key %q", r.Name, "argocd_github_token")
	}
	if r.Value != "ghp_test_token" {
		t.Errorf("Value = %q; want %q", r.Value, "ghp_test_token")
	}
	if !r.Sensitive {
		t.Error("Sensitive = false; want true")
	}
}

func TestResolveDefaultUsedWhenMissing(t *testing.T) {
	s := &mockStore{data: map[string]string{}}
	def := "fallback"
	entry := config.MapEntry{HasDefault: true, Default: &def}
	resolved, err := Resolve(s, map[string]config.MapEntry{"missing_input": entry})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(resolved) != 1 {
		t.Fatalf("expected 1 resolved, got %d", len(resolved))
	}
	if resolved[0].Value != "fallback" {
		t.Errorf("Value = %q; want %q", resolved[0].Value, "fallback")
	}
}

func TestResolveNullDefaultSetsNull(t *testing.T) {
	s := &mockStore{data: map[string]string{}}
	entry := config.MapEntry{HasDefault: true, Default: nil}
	resolved, err := Resolve(s, map[string]config.MapEntry{"null_input": entry})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(resolved) != 1 {
		t.Fatalf("expected 1 resolved, got %d", len(resolved))
	}
	r := resolved[0]
	if !r.Null {
		t.Error("Null = false; want true")
	}
	if r.Value != "" {
		t.Errorf("Value = %q; want empty", r.Value)
	}
}

func TestResolveMissingErrorNamesKeyNotValue(t *testing.T) {
	s := &mockStore{data: map[string]string{"other.key": "ghp_test_token"}}
	entry := config.MapEntry{Key: "argocd.github_token", Sensitive: true}
	_, err := Resolve(s, map[string]config.MapEntry{"argocd_github_token": entry})
	if err == nil {
		t.Fatal("expected error; got nil")
	}
	errStr := err.Error()
	if !strings.Contains(errStr, "argocd.github_token") {
		t.Errorf("error %q does not contain the key", errStr)
	}
	if strings.Contains(errStr, "ghp_test_token") {
		t.Errorf("error %q must not contain the value", errStr)
	}
}

func TestResolveEmptyValueWithoutDefaultFails(t *testing.T) {
	// Use the fixture store: empty.value decrypts to ""
	s := fixtureStore(t)
	entry := config.MapEntry{Key: "empty.value", Sensitive: true}
	_, err := Resolve(s, map[string]config.MapEntry{"empty_input": entry})
	if err == nil {
		t.Fatal("expected error for empty value without default; got nil")
	}
	if !strings.Contains(err.Error(), "empty.value") {
		t.Errorf("error %q does not contain the key", err.Error())
	}
}

func TestResolveSensitiveFalsePassesThrough(t *testing.T) {
	s := &mockStore{data: map[string]string{"some.key": "value"}}
	entry := config.MapEntry{Key: "some.key", Sensitive: false}
	resolved, err := Resolve(s, map[string]config.MapEntry{"plain_input": entry})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if resolved[0].Sensitive {
		t.Error("Sensitive = true; want false")
	}
}

func TestOpenSOPSDecrypts(t *testing.T) {
	s := fixtureStore(t)
	val, found, err := s.Lookup("tailscale.network_name")
	if err != nil {
		t.Fatalf("Lookup error: %v", err)
	}
	if !found {
		t.Fatal("Lookup returned found=false; want true")
	}
	if val != "tail1234.ts.net" {
		t.Errorf("Lookup = %q; want %q", val, "tail1234.ts.net")
	}
}

func TestOpenSOPSWrongKeyFails(t *testing.T) {
	// Generate a fresh age identity and write it to a temp file.
	identity, err := age.GenerateX25519Identity()
	if err != nil {
		t.Fatalf("GenerateX25519Identity: %v", err)
	}
	tmpFile, err := os.CreateTemp("", "age-key-*.txt")
	if err != nil {
		t.Fatalf("temp file: %v", err)
	}
	defer os.Remove(tmpFile.Name())
	if _, err := fmt.Fprintln(tmpFile, "# public key: "+identity.Recipient().String()); err != nil {
		t.Fatalf("write pubkey: %v", err)
	}
	if _, err := fmt.Fprintln(tmpFile, identity.String()); err != nil {
		t.Fatalf("write secret key: %v", err)
	}
	tmpFile.Close()

	// Point SOPS to the wrong key file.
	t.Setenv("SOPS_AGE_KEY_FILE", tmpFile.Name())
	t.Setenv("SOPS_AGE_KEY", "")

	_, err = OpenSOPS(filepath.Join("testdata", "secrets.enc.yaml"))
	if err == nil {
		t.Fatal("expected error with wrong age key; got nil")
	}
}

func TestLookupMapExtraEnv(t *testing.T) {
	s := fixtureStore(t).(*sopsStore)
	m, found, err := s.LookupMap("cursor.extra_env")
	if err != nil {
		t.Fatalf("LookupMap error: %v", err)
	}
	if !found {
		t.Fatal("LookupMap returned found=false; want true")
	}
	if len(m) != 1 {
		t.Fatalf("LookupMap returned %d entries; want 1", len(m))
	}
	if m["FOO"] != "bar" {
		t.Errorf("LookupMap[FOO] = %q; want %q", m["FOO"], "bar")
	}
}

func TestResolveUsesEntryKeyNotMapName(t *testing.T) {
	s := &mockStore{data: map[string]string{"real.path": "v1", "input_name": "WRONG"}}
	got, err := Resolve(s, map[string]config.MapEntry{"input_name": {Key: "real.path", Sensitive: true}})
	if err != nil || len(got) != 1 || got[0].Value != "v1" {
		t.Fatalf("got %+v, err %v; want value v1 from real.path", got, err)
	}
}
