package terraform

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// Regression: New used to error on TF_VAR_* in the child env
// (tfexec ErrManualEnvVar), breaking every real `atlas up` run.
func TestNewAcceptsTFVarEnv(t *testing.T) {
	env := ChildEnv(nil, "/tmp/kc", map[string]string{"hermes_api_server_key": "secret"})
	eng, err := New("/nonexistent/terraform", t.TempDir(), env)
	if err != nil {
		t.Fatalf("New with TF_VAR_* env: %v", err)
	}
	if eng == nil {
		t.Fatal("New returned nil engine")
	}
}

func findTerraform(t *testing.T) string {
	t.Helper()
	bin, err := exec.LookPath("terraform")
	if err != nil {
		t.Skip("terraform not found in PATH")
		return ""
	}
	return bin
}

func TestEngineInitApplyStateListOutput(t *testing.T) {
	bin := findTerraform(t)
	if bin == "" {
		return
	}

	dir := t.TempDir()

	// Write main.tf.json with a variable, terraform_data resource, and output
	mainTF := `{
		"variable": {
			"who": {
				"type": "string",
				"default": "x"
			}
		},
		"resource": {
			"terraform_data": {
				"r": {
					"input": "${var.who}"
				}
			}
		},
		"output": {
			"who": {
				"value": "${var.who}"
			}
		}
	}`
	if err := os.WriteFile(filepath.Join(dir, "main.tf.json"), []byte(mainTF), 0o644); err != nil {
		t.Fatal(err)
	}

	eng, err := New(bin, dir, ChildEnv(os.Environ(), "/tmp/fake-kubeconfig", nil))
	if err != nil {
		t.Fatal(err)
	}

	ctx := context.Background()

	// Init
	if err := eng.Init(ctx); err != nil {
		t.Fatalf("Init: %v", err)
	}

	// StateList before apply should be empty
	sl, err := eng.StateList(ctx)
	if err != nil {
		t.Fatalf("StateList pre-apply: %v", err)
	}
	if len(sl) != 0 {
		t.Errorf("StateList pre-apply: got %d resources, want 0", len(sl))
	}

	// Apply with vars
	if err := eng.Apply(ctx, map[string]string{"who": "alice"}); err != nil {
		t.Fatalf("Apply: %v", err)
	}

	// StateList after apply
	sl, err = eng.StateList(ctx)
	if err != nil {
		t.Fatalf("StateList post-apply: %v", err)
	}
	if len(sl) != 1 || sl[0] != "terraform_data.r" {
		t.Errorf("StateList post-apply: got %v, want [terraform_data.r]", sl)
	}

	// Output
	out, err := eng.Output(ctx, "who")
	if err != nil {
		t.Fatalf("Output: %v", err)
	}
	if out != "alice" {
		t.Errorf("Output who = %q, want %q", out, "alice")
	}
}

func TestEngineStateListIgnoresInheritedTFCLIArgs(t *testing.T) {
	bin := findTerraform(t)
	if bin == "" {
		return
	}

	dir := t.TempDir()

	// Write main.tf.json with a variable
	mainTF := `{
		"variable": {
			"who": {
				"type": "string",
				"default": "x"
			}
		},
		"resource": {
			"terraform_data": {
				"r": {
					"input": "${var.who}"
				}
			}
		},
		"output": {
			"who": {
				"value": "${var.who}"
			}
		}
	}`
	if err := os.WriteFile(filepath.Join(dir, "main.tf.json"), []byte(mainTF), 0o644); err != nil {
		t.Fatal(err)
	}

	// Set TF_CLI_ARGS env var BEFORE building the child env
	// ChildEnv must drop it, so Apply without that var gives Output "x"
	t.Setenv("TF_CLI_ARGS", "-var=who=bob")

	eng, err := New(bin, dir, ChildEnv(os.Environ(), "/tmp/fake-kubeconfig", nil))
	if err != nil {
		t.Fatal(err)
	}

	ctx := context.Background()

	// Init
	if err := eng.Init(ctx); err != nil {
		t.Fatalf("Init: %v", err)
	}

	// Apply without vars — TF_CLI_ARGS from parent must be dropped
	if err := eng.Apply(ctx, nil); err != nil {
		t.Fatalf("Apply: %v", err)
	}

	// Output should be "x" (the default), not "bob" (from the dropped TF_CLI_ARGS)
	out, err := eng.Output(ctx, "who")
	if err != nil {
		t.Fatalf("Output: %v", err)
	}
	if out != "x" {
		t.Errorf("Output who = %q, want %q (TF_CLI_ARGS should be dropped)", out, "x")
	}
}

func TestEngineStateListIncludesChildModuleResources(t *testing.T) {
	bin := findTerraform(t)
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "mod"), 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(p, body string) {
		if err := os.WriteFile(filepath.Join(dir, p), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("main.tf.json", `{"module":{"k8s":{"source":"./mod"}}}`)
	write("mod/main.tf.json", `{"resource":{"terraform_data":{"inner":{"input":"x"}}}}`)

	e, err := New(bin, dir, ChildEnv(os.Environ(), "/tmp/fake-kubeconfig", nil))
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if err := e.Init(ctx); err != nil {
		t.Fatal(err)
	}
	if err := e.Apply(ctx, nil); err != nil {
		t.Fatal(err)
	}
	got, err := e.StateList(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || got[0] != "module.k8s.terraform_data.inner" {
		t.Fatalf("StateList = %v; want [module.k8s.terraform_data.inner]", got)
	}
}
