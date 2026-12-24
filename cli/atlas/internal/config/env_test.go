package config

import (
	"testing"
)

func TestResolveEnvFlagWins(t *testing.T) {
	cfg := &Config{Module: map[string]any{"env": "prod"}}
	got, err := ResolveEnv(true, "flag", cfg, nil)
	if err != nil || got != "flag" {
		t.Fatalf("got %q, %v; want flag", got, err)
	}
}

func TestResolveEnvLocalFromHostname(t *testing.T) {
	cfg := &Config{Module: map[string]any{}}
	got, err := ResolveEnv(true, "", cfg, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got == "" {
		t.Fatal("expected non-empty hostname env")
	}
}

func TestResolveEnvLocalENV(t *testing.T) {
	cfg := &Config{Module: map[string]any{}}
	got, err := ResolveEnv(true, "", cfg, []string{"ENV=mydev"})
	if err != nil || got != "mydev" {
		t.Fatalf("got %q, %v; want mydev", got, err)
	}
}

func TestResolveEnvNonLocalRequiresModule(t *testing.T) {
	cfg := &Config{Module: map[string]any{}}
	_, err := ResolveEnv(false, "", cfg, nil)
	if err == nil {
		t.Fatal("expected error")
	}
}

func TestResolveEnvLocalDevPodWorkspace(t *testing.T) {
	cfg := &Config{Module: map[string]any{}}
	got, err := ResolveEnv(true, "", cfg, []string{"DEVPOD=true", "DEVPOD_WORKSPACE_ID=homelab-sandbox-105"})
	if err != nil || got != "homelab-sandbox-105" {
		t.Fatalf("got %q, %v; want homelab-sandbox-105", got, err)
	}
}
