package config_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/vymarkov/homelab/cli/atlas/internal/config"
	"github.com/vymarkov/homelab/cli/atlas/internal/modschema"
	"github.com/vymarkov/homelab/cli/atlas/internal/render"
	"github.com/vymarkov/homelab/cli/atlas/internal/secrets"
	"gopkg.in/yaml.v3"
)

// hasAgeKey mirrors the sops lookup chain used by secrets.OpenSOPS.
func hasAgeKey(t *testing.T) bool {
	t.Helper()
	if os.Getenv("SOPS_AGE_KEY") != "" {
		return true
	}
	if f := os.Getenv("SOPS_AGE_KEY_FILE"); f != "" {
		if _, err := os.Stat(f); err == nil {
			return true
		}
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return false
	}
	_, err = os.Stat(filepath.Join(home, ".config", "sops", "age", "keys.txt"))
	return err == nil
}

func repoRoot(t *testing.T) string {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("runtime.Caller failed")
	}
	return filepath.Clean(filepath.Join(filepath.Dir(file), "..", "..", "..", ".."))
}

// TestAtlasSchemaCoversAtlasYAML guards drift between atlas.yaml and the JSON
// schema checked in next to it: every field used by atlas.yaml (top-level and
// the closed nested objects) must be declared in atlas.schema.json.
func TestAtlasSchemaCoversAtlasYAML(t *testing.T) {
	root := repoRoot(t)

	schemaRaw, err := os.ReadFile(filepath.Join(root, "atlas.schema.json"))
	if err != nil {
		t.Fatal(err)
	}
	var schema struct {
		Properties map[string]struct {
			Properties map[string]any `json:"properties"`
		} `json:"properties"`
	}
	if err := json.Unmarshal(schemaRaw, &schema); err != nil {
		t.Fatalf("parse atlas.schema.json: %v", err)
	}

	yamlRaw, err := os.ReadFile(filepath.Join(root, "atlas.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]any
	if err := yaml.Unmarshal(yamlRaw, &doc); err != nil {
		t.Fatalf("parse atlas.yaml: %v", err)
	}

	for key := range doc {
		props, ok := schema.Properties[key]
		if !ok {
			t.Errorf("atlas.yaml top-level field %q not declared in atlas.schema.json", key)
			continue
		}
		if props.Properties == nil {
			continue // open object (module, secrets.map) — nothing to check
		}
		sub, _ := doc[key].(map[string]any)
		for subKey := range sub {
			if _, ok := props.Properties[subKey]; !ok {
				t.Errorf("atlas.yaml field %s.%s not declared in atlas.schema.json", key, subKey)
			}
		}
	}
}

func TestAtlasYAMLLoadsAndMatchesModuleSchema(t *testing.T) {
	root := repoRoot(t)
	cfg, err := config.Load(filepath.Join(root, "atlas.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	if err := cfg.Validate(); err != nil {
		t.Fatal(err)
	}
	if cfg.Secrets.File != "examples/complete/secrets.enc.yaml" {
		t.Fatalf("secrets.file = %q", cfg.Secrets.File)
	}
	secretsPath := filepath.Join(root, cfg.Secrets.File)
	if _, err := os.Stat(secretsPath); err != nil {
		// The secrets file is user-generated on this line (setup-cluster skill),
		// not committed. Without it, still validate that every atlas.yaml module
		// key and secret-mapped input exists in the module schema.
		vars, err := modschema.FromDir(filepath.Join(root, "terraform"))
		if err != nil {
			t.Fatal(err)
		}
		names := make([]string, 0, len(cfg.Secrets.Map))
		for name := range cfg.Secrets.Map {
			names = append(names, name)
		}
		rendered := []string{"env", "argocd_root_app_enabled", "coder_enabled"}
		if err := modschema.CheckInputs(vars, cfg.Module, names, rendered); err != nil {
			t.Fatal(err)
		}
		t.Skipf("%s is not present (create it from .agents/skills/setup-cluster/secrets.template.yaml); module schema check passed, decrypt check skipped", cfg.Secrets.File)
	}
	if !hasAgeKey(t) {
		t.Skip("no SOPS age key (SOPS_AGE_KEY, SOPS_AGE_KEY_FILE, or ~/.config/sops/age/keys.txt); skipping decrypt check")
	}
	store, err := secrets.OpenSOPS(secretsPath)
	if err != nil {
		t.Fatalf("open secrets: %v", err)
	}
	res, err := secrets.Resolve(store, cfg.Secrets.Map)
	if err != nil {
		t.Fatalf("resolve: %v", err)
	}
	vars, err := modschema.FromDir(filepath.Join(root, "terraform"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := render.Render(cfg, res, vars, "sandbox"); err != nil {
		t.Fatal(err)
	}
}
