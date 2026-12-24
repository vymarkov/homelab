package modschema

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var update = flag.Bool("update", false, "rewrite schema.json")

func TestFromDirFindsEnvAndSensitive(t *testing.T) {
	vars, err := FromDir("../../../../terraform")
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}
	if len(vars) <= 80 {
		t.Fatalf("expected > 80 variables, got %d", len(vars))
	}
	byName := make(map[string]Var)
	for _, v := range vars {
		byName[v.Name] = v
	}
	// env must be present
	if _, ok := byName["env"]; !ok {
		t.Fatal("expected variable 'env' not found")
	}
	// tailscale_oauth_client_id must be sensitive and required (no default)
	ts := byName["tailscale_oauth_client_id"]
	if !ts.Sensitive {
		t.Error("expected tailscale_oauth_client_id to be sensitive")
	}
	if !ts.Required {
		t.Error("expected tailscale_oauth_client_id to be required (no default)")
	}
	// atuin_public_subdomain must NOT be required (has default "")
	atuin := byName["atuin_public_subdomain"]
	if atuin.Required {
		t.Error("expected atuin_public_subdomain to NOT be required")
	}
}

func TestFromDirUnparseableFileErrors(t *testing.T) {
	tmpDir := t.TempDir()
	broken := filepath.Join(tmpDir, "variables.tf")
	if err := os.WriteFile(broken, []byte("variable \"foo\" { broken {{{"), 0o644); err != nil {
		t.Fatal(err)
	}
	_, err := FromDir(tmpDir)
	if err == nil {
		t.Fatal("expected error from unparseable .tf file")
	}
}

func TestCheckInputsUnknownKey(t *testing.T) {
	vars := []Var{{Name: "env"}, {Name: "base_domain"}}
	err := CheckInputs(vars, map[string]any{"unknown_key": "x"}, nil, nil)
	if err == nil {
		t.Fatal("expected error for unknown module key")
	}
	if !strings.Contains(err.Error(), "unknown_key") {
		t.Fatalf("error should name the key: %v", err)
	}
}

func TestCheckInputsUnknownSecretName(t *testing.T) {
	vars := []Var{{Name: "env"}, {Name: "base_domain"}}
	err := CheckInputs(vars, nil, []string{"unknown_secret"}, nil)
	if err == nil {
		t.Fatal("expected error for unknown secret name")
	}
	if !strings.Contains(err.Error(), "unknown_secret") {
		t.Fatalf("error should name the secret: %v", err)
	}
}

func TestCheckInputsDuplicateInModuleAndSecrets(t *testing.T) {
	vars := []Var{{Name: "env"}, {Name: "base_domain"}}
	err := CheckInputs(vars, map[string]any{"env": "prod"}, []string{"env"}, nil)
	if err == nil {
		t.Fatal("expected error for duplicate in module and secrets")
	}
	if !strings.Contains(err.Error(), "env") {
		t.Fatalf("error should name the duplicate: %v", err)
	}
}

func TestCheckInputsMissingRequiredListsAll(t *testing.T) {
	vars := []Var{
		{Name: "env", Required: true},
		{Name: "base_domain", Required: true},
		{Name: "optional", Required: false},
	}
	err := CheckInputs(vars, map[string]any{}, nil, nil)
	if err == nil {
		t.Fatal("expected error for missing required vars")
	}
	// Error must list ALL missing required vars, sorted, comma separated
	missing := []string{"base_domain", "env"}
	for _, m := range missing {
		if !strings.Contains(err.Error(), m) {
			t.Fatalf("error must name all missing required vars; got: %v", err)
		}
	}
}

func TestCheckInputsRenderedSatisfiesRequired(t *testing.T) {
	vars := []Var{
		{Name: "env", Required: true},
		{Name: "argocd_root_app_enabled", Required: true},
		{Name: "coder_enabled", Required: true},
	}
	// All required vars appear in rendered; module is empty
	err := CheckInputs(vars, map[string]any{}, nil, []string{"env", "argocd_root_app_enabled", "coder_enabled"})
	if err != nil {
		t.Fatalf("expected no error when rendered satisfies all required vars: %v", err)
	}
	// Some in module, some in rendered — all required satisfied
	err = CheckInputs(vars, map[string]any{"env": "prod", "argocd_root_app_enabled": true}, nil, []string{"coder_enabled"})
	if err != nil {
		t.Fatalf("expected no error: %v", err)
	}
}

func TestSchemaJSONUpToDate(t *testing.T) {
	vars, err := FromDir("../../../../terraform")
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}
	got, err := Marshal(vars)
	if err != nil {
		t.Fatalf("Marshal: %v", err)
	}
	schemaPath := "schema.json"
	want, err := os.ReadFile(schemaPath)
	if err != nil {
		if *update {
			if err := os.WriteFile(schemaPath, got, 0o644); err != nil {
				t.Fatalf("write schema.json: %v", err)
			}
			t.Logf("schema.json created")
			return
		}
		t.Fatalf("read schema.json: %v", err)
	}
	if string(got) != string(want) {
		if *update {
			if err := os.WriteFile(schemaPath, got, 0o644); err != nil {
				t.Fatalf("write schema.json: %v", err)
			}
			t.Logf("schema.json updated")
			return
		}
		t.Errorf("schema.json is stale: run go test ./internal/modschema -run TestSchemaJSONUpToDate -update")
	}
}
