package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestLoadValid(t *testing.T) {
	cfg, err := Load(filepath.Join("testdata", "valid.yaml"))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.Version != 1 {
		t.Errorf("version = %d; want 1", cfg.Version)
	}
	if cfg.Target.K3dName != "atlas" {
		t.Errorf("k3d_name = %q; want %q", cfg.Target.K3dName, "atlas")
	}
	if cfg.Secrets.Provider != "sops" {
		t.Errorf("secrets.provider = %q; want %q", cfg.Secrets.Provider, "sops")
	}
	if cfg.Secrets.File != "secrets.enc.yaml" {
		t.Errorf("secrets.file = %q; want %q", cfg.Secrets.File, "secrets.enc.yaml")
	}

	// Bare string entry: Sensitive defaults to true, Key is set.
	m := cfg.Secrets.Map
	if v, ok := m["argocd_github_token"]; !ok {
		t.Fatal("missing key argocd_github_token in secrets.map")
	} else {
		if v.Key == "" {
			t.Error("bare string entry: Key is empty; want non-empty")
		}
		if !v.Sensitive {
			t.Error("bare string entry: Sensitive = false; want true")
		}
	}

	// Entry with sensitive: false.
	if v, ok := m["tailnet_network_name"]; !ok {
		t.Fatal("missing key tailnet_network_name in secrets.map")
	} else {
		if v.Sensitive {
			t.Error("tailnet_network_name: Sensitive = true; want false")
		}
	}

	// Entry with default: non-nil Default.
	if v, ok := m["hermes_openrouter_api_key"]; !ok {
		t.Fatal("missing key hermes_openrouter_api_key in secrets.map")
	} else {
		if v.Default == nil {
			t.Error("hermes_openrouter_api_key: Default is nil; want non-nil")
		}
	}

	// State backend.
	if cfg.State.Backend != "local" {
		t.Errorf("state.backend = %q; want %q", cfg.State.Backend, "local")
	}

	// CoreDNS.
	if cfg.CoreDNS.Enabled {
		t.Error("coredns.enabled = true; want false")
	}
	if cfg.CoreDNS.NameserverIP != "10.96.0.20" {
		t.Errorf("coredns.nameserver_ip = %q; want %q", cfg.CoreDNS.NameserverIP, "10.96.0.20")
	}

	// Module map.
	if cfg.Module == nil {
		t.Fatal("module map is nil")
	}
	if cfg.Module["env"] != "prod" {
		t.Errorf("module.env = %v; want %q", cfg.Module["env"], "prod")
	}
	if cfg.Module["argocd_enabled"] != true {
		t.Errorf("module.argocd_enabled = %v; want true", cfg.Module["argocd_enabled"])
	}
}

func TestLoadUnknownKeyNamesKey(t *testing.T) {
	tmpDir := t.TempDir()
	path := filepath.Join(tmpDir, "bad.yaml")
	if err := os.WriteFile(path, []byte("bogus: value\n"), 0644); err != nil {
		t.Fatal(err)
	}
	_, err := Load(path)
	if err == nil {
		t.Fatal("Load: expected error; got nil")
	}
	if !strings.Contains(err.Error(), "bogus") {
		t.Errorf("error = %q; want it to contain %q", err.Error(), "bogus")
	}
}

func TestValidateRejectsPGBackend(t *testing.T) {
	cfg := &Config{
		Version: 1,
		Secrets: Secrets{Provider: "sops"},
		State:   State{Backend: "pg"},
	}
	err := cfg.Validate()
	if err == nil {
		t.Fatal("Validate: expected error; got nil")
	}
	if !strings.Contains(err.Error(), "not supported in this version") {
		t.Errorf("error = %q; want it to contain %q", err.Error(), "not supported in this version")
	}
}

func TestValidateRejectsWrongVersion(t *testing.T) {
	cfg := &Config{
		Version: 2,
		Secrets: Secrets{Provider: "sops"},
		State:   State{Backend: "local"},
	}
	err := cfg.Validate()
	if err == nil {
		t.Fatal("Validate: expected error; got nil")
	}
	if !strings.Contains(err.Error(), "version") {
		t.Errorf("error = %q; want it to mention version", err.Error())
	}
}

func TestMapEntryNullDefaultIsExplicit(t *testing.T) {
	cfg, err := Load(filepath.Join("testdata", "valid.yaml"))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	e := cfg.Secrets.Map["cloudflare_api_token"]
	if !e.HasDefault || e.Default != nil {
		t.Errorf("default: null => HasDefault=%v Default=%v; want true, nil", e.HasDefault, e.Default)
	}
	e = cfg.Secrets.Map["hermes_openrouter_api_key"]
	if !e.HasDefault || e.Default == nil || *e.Default != "" {
		t.Errorf("default: \"\" => HasDefault=%v Default=%v; want true, pointer to empty string", e.HasDefault, e.Default)
	}
	if cfg.Secrets.Map["argocd_github_token"].HasDefault {
		t.Error("bare entry must not have a default")
	}
}

func TestMapEntryUnknownFieldNamesField(t *testing.T) {
	path := filepath.Join(t.TempDir(), "bad.yaml")
	body := "version: 1\nsecrets:\n  provider: sops\n  map:\n    x: { key: a.b, sensetive: false }\n"
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	_, err := Load(path)
	if err == nil || !strings.Contains(err.Error(), "sensetive") {
		t.Fatalf("error = %v; want it to name sensetive", err)
	}
}
