package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/vymarkov/homelab/cli/atlas/internal/bootstrap"
	"github.com/vymarkov/homelab/cli/atlas/internal/cluster/k3d"
	"github.com/vymarkov/homelab/cli/atlas/internal/kube"
	"github.com/vymarkov/homelab/cli/atlas/internal/lock"
	"github.com/vymarkov/homelab/cli/atlas/internal/terraform"
)

// fakeEngine is a minimal fake of terraform.Engine for tests.
type fakeEngine struct {
	outputs map[string]string
	// recordedOutputNames tracks which Output names were requested.
	recordedOutputNames []string
	// env is the env passed to NewEngine.
	env []string
}

func (f *fakeEngine) Init(ctx context.Context) error                          { return nil }
func (f *fakeEngine) StateList(ctx context.Context) ([]string, error)         { return nil, nil }
func (f *fakeEngine) Apply(ctx context.Context, vars map[string]string) error { return nil }
func (f *fakeEngine) Output(ctx context.Context, name string) (string, error) {
	f.recordedOutputNames = append(f.recordedOutputNames, name)
	v, ok := f.outputs[name]
	if !ok {
		return "", nil
	}
	return v, nil
}

// fakeKube is a minimal fake of kube.Kube.
type fakeKube struct{}

func (f *fakeKube) DeploymentAvailable(ctx context.Context, ns, name string) (bool, error) {
	return true, nil
}
func (f *fakeKube) ConfigMapValue(ctx context.Context, ns, name, key string) (string, bool, error) {
	return "", false, nil
}
func (f *fakeKube) AppHealth(ctx context.Context, name string) (string, bool, error) {
	return "", false, nil
}

func atlasModuleRoot(t *testing.T) string {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("runtime.Caller failed")
	}
	return filepath.Clean(filepath.Join(filepath.Dir(file), "..", ".."))
}

func repoRootFromTest(t *testing.T) string {
	t.Helper()
	return filepath.Clean(filepath.Join(atlasModuleRoot(t), "..", ".."))
}

func secretsTestDataDir(t *testing.T) string {
	t.Helper()
	return filepath.Join(atlasModuleRoot(t), "internal", "secrets", "testdata")
}

// makeTempRepo creates a temp directory with .git and a terraform/ subdirectory
// symlinked from the real repo's terraform/. Returns the temp dir path.
func makeTempRepo(t *testing.T) string {
	t.Helper()
	tmp, err := os.MkdirTemp("", "atlas-up-test")
	if err != nil {
		t.Fatal(err)
	}
	// Create .git directory.
	if err := os.MkdirAll(filepath.Join(tmp, ".git"), 0755); err != nil {
		t.Fatal(err)
	}
	terraformSrc := filepath.Join(repoRootFromTest(t), "terraform")
	if err := os.Symlink(terraformSrc, filepath.Join(tmp, "terraform")); err != nil {
		t.Fatal(err)
	}
	return tmp
}

// writeAtlasYAML writes an atlas.yaml to dir and returns its absolute path.
func writeAtlasYAML(t *testing.T, dir string, content string) string {
	t.Helper()
	path := filepath.Join(dir, "atlas.yaml")
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
	return path
}

// copyFile copies src to dst and returns dst's absolute path.
func copyFile(t *testing.T, src, dst string) string {
	t.Helper()
	data, err := os.ReadFile(src)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dst, data, 0644); err != nil {
		t.Fatal(err)
	}
	abs, err := filepath.Abs(dst)
	if err != nil {
		t.Fatal(err)
	}
	return abs
}

// defaultAtlasYAML returns a valid atlas.yaml for the test fixture.
func defaultAtlasYAML(t *testing.T, secretsFile string) string {
	t.Helper()
	return `version: 1
secrets:
  provider: sops
  file: ` + secretsFile + `
  map:
    argocd_github_token:
      key: argocd.github_token
    tailnet_network_name:
      key: tailscale.network_name
module:
  env: sandbox
  argocd_root_app_enabled: true
  coder_enabled: true
  argocd_features_profile: k3d
  tailscale_oauth_client_id: test_client_id
  tailscale_oauth_client_secret: test_client_secret
`
}

func TestUpWithoutLocalIsUsageError(t *testing.T) {
	cmd := newUpCmd()
	cmd.SetArgs([]string{})
	cmd.SetOut(io.Discard)
	cmd.SetErr(io.Discard)

	err := cmd.Execute()
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	code := ExitCode(err)
	if code != 2 {
		t.Fatalf("exit code = %d; want 2", code)
	}
}

func TestUpMissingConfigIsUsageError(t *testing.T) {
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })

	in := upInput{
		Cwd:        tmp,
		ConfigPath: "nonexistent-config.yaml",
		Cluster:    "atlas",
		Local:      true,
		Environ:    []string{},
		Stderr:     io.Discard,
		Stdout:     io.Discard,
	}

	err := runUp(context.Background(), in, realUpDeps())
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	code := ExitCode(err)
	if code != 2 {
		t.Fatalf("exit code = %d; want 2", code)
	}
}

func TestUpMissingSecretsFileHintsAndExits2(t *testing.T) {
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })

	// Write atlas.yaml pointing to a non-existent secrets file.
	secretsFile := "missing-secrets.enc.yaml"
	cfgContent := `version: 1
secrets:
  provider: sops
  file: ` + secretsFile + `
  map:
    argocd_github_token:
      key: argocd.github_token
    tailnet_network_name:
      key: tailscale.network_name
module:
  env: sandbox
  argocd_root_app_enabled: true
  coder_enabled: true
  argocd_features_profile: k3d
  tailscale_oauth_client_id: test_client_id
  tailscale_oauth_client_secret: test_client_secret
`
	cfgPath := writeAtlasYAML(t, tmp, cfgContent)

	in := upInput{
		Cwd:        tmp,
		ConfigPath: cfgPath,
		Cluster:    "atlas",
		Local:      true,
		Environ:    []string{},
		Stderr:     io.Discard,
		Stdout:     io.Discard,
	}

	err := runUp(context.Background(), in, realUpDeps())
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	code := ExitCode(err)
	if code != 2 {
		t.Fatalf("exit code = %d; want 2", code)
	}
	msg := err.Error()
	if !contains(msg, "age-keygen") {
		t.Fatalf("error message should mention age-keygen: %s", msg)
	}
	if !contains(msg, "argocd.github_token") {
		t.Fatalf("error message should mention argocd.github_token: %s", msg)
	}
	if !contains(msg, "tailscale.network_name") {
		t.Fatalf("error message should mention tailscale.network_name: %s", msg)
	}
}

func TestUpInvalidModuleKeyFailsBeforeAnyClusterWork(t *testing.T) {
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })

	secretsSrc := filepath.Join(secretsTestDataDir(t), "secrets.enc.yaml")
	secretsAbs := copyFile(t, secretsSrc, filepath.Join(tmp, "secrets.enc.yaml"))
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(secretsTestDataDir(t), "age.key"))

	// Write atlas.yaml with an unknown module key.
	cfgContent := `version: 1
secrets:
  provider: sops
  file: ` + secretsAbs + `
  map:
    argocd_github_token:
      key: argocd.github_token
    tailnet_network_name:
      key: tailscale.network_name
module:
  env: sandbox
  argocd_root_app_enabled: true
  coder_enabled: true
  argocd_features_profile: k3d
  unknown_key: true
  tailscale_oauth_client_id: test_client_id
  tailscale_oauth_client_secret: test_client_secret
`
	cfgPath := writeAtlasYAML(t, tmp, cfgContent)

	// Track calls to EnsureTool and Run.
	ensureCalled := 0
	runCalled := 0

	deps := upDeps{
		EnsureTool: func(ctx context.Context, cacheDir, tool string) (string, error) {
			ensureCalled++
			return "/fake/" + tool, nil
		},
		NewEngine: func(bin, dir string, env []string) (terraform.Engine, error) {
			return &fakeEngine{outputs: map[string]string{}}, nil
		},
		NewK3d: func(bin string) k3d.Cluster { return &fakeK3d{} },
		Docker: &fakeDocker{},
		NewKube: func(kubeconfig string) (kube.Kube, error) {
			return &fakeKube{}, nil
		},
		Probe: func(ctx context.Context, url string) (bool, error) { return false, nil },
		Run: func(ctx context.Context, d bootstrap.Deps, o bootstrap.Options) error {
			runCalled++
			return nil
		},
	}

	in := upInput{
		Cwd:        tmp,
		ConfigPath: cfgPath,
		Cluster:    "atlas",
		Local:      true,
		Environ:    []string{},
		Stderr:     io.Discard,
		Stdout:     io.Discard,
	}

	err := runUp(context.Background(), in, deps)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	code := ExitCode(err)
	if code != 2 {
		t.Fatalf("exit code = %d; want 2", code)
	}
	if ensureCalled != 0 {
		t.Fatalf("EnsureTool was called %d times; want 0", ensureCalled)
	}
	if runCalled != 0 {
		t.Fatalf("Run was called %d times; want 0", runCalled)
	}
}

func TestUpWiresDependencies(t *testing.T) {
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })

	secretsSrc := filepath.Join(secretsTestDataDir(t), "secrets.enc.yaml")
	secretsAbs := copyFile(t, secretsSrc, filepath.Join(tmp, "secrets.enc.yaml"))
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(secretsTestDataDir(t), "age.key"))

	cfgPath := writeAtlasYAML(t, tmp, defaultAtlasYAML(t, secretsAbs))

	// Track calls.
	ensureCalls := []string{}
	var capturedOpts bootstrap.Options
	var capturedEnv []string

	deps := upDeps{
		EnsureTool: func(ctx context.Context, cacheDir, tool string) (string, error) {
			ensureCalls = append(ensureCalls, tool)
			return "/fake/" + tool, nil
		},
		NewEngine: func(bin, dir string, env []string) (terraform.Engine, error) {
			capturedEnv = env
			return &fakeEngine{outputs: map[string]string{}}, nil
		},
		NewK3d: func(bin string) k3d.Cluster { return &fakeK3d{} },
		Docker: &fakeDocker{},
		NewKube: func(kubeconfig string) (kube.Kube, error) {
			return &fakeKube{}, nil
		},
		Probe: func(ctx context.Context, url string) (bool, error) { return false, nil },
		Run: func(ctx context.Context, d bootstrap.Deps, o bootstrap.Options) error {
			capturedOpts = o
			return nil
		},
	}

	in := upInput{
		Cwd:        tmp,
		ConfigPath: cfgPath,
		Env:        "sandbox",
		Cluster:    "local-test",
		ToolsDir:   "/tmp/tools",
		Local:      true,
		Environ:    []string{},
		Stderr:     io.Discard,
		Stdout:     io.Discard,
	}

	err := runUp(context.Background(), in, deps)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	// Check EnsureTool was called for terraform and k3d.
	foundTerraform, foundK3d := false, false
	for _, c := range ensureCalls {
		if c == "terraform" {
			foundTerraform = true
		}
		if c == "k3d" {
			foundK3d = true
		}
	}
	if !foundTerraform {
		t.Fatalf("EnsureTool not called for terraform; calls: %v", ensureCalls)
	}
	if !foundK3d {
		t.Fatalf("EnsureTool not called for k3d; calls: %v", ensureCalls)
	}

	// Check Options.
	if !capturedOpts.Local {
		t.Fatal("Options.Local should be true")
	}
	if capturedOpts.Env != "sandbox" {
		t.Fatalf("Options.Env = %q; want sandbox", capturedOpts.Env)
	}
	if capturedOpts.StateHasData {
		t.Fatal("Options.StateHasData should be false")
	}

	// Check engine env contains TF_VAR_argocd_github_token and KUBECONFIG.
	hasTFVar := false
	hasKubeconfig := false
	hasKubeHost := false
	for _, e := range capturedEnv {
		if len(e) >= 26 && e[:26] == "TF_VAR_argocd_github_token" {
			hasTFVar = true
			if !contains(e, "ghp_test_token") {
				t.Fatalf("TF_VAR_argocd_github_token value should contain ghp_test_token: %s", e)
			}
		}
		if len(e) >= 11 && e[:11] == "KUBECONFIG=" {
			hasKubeconfig = true
			want := filepath.Join(tmp, ".atlas", "clusters", "local-local-test", "kubeconfig")
			if e[11:] != want {
				t.Fatalf("KUBECONFIG = %q; want %q", e[11:], want)
			}
		}
		if len(e) >= 9 && e[:9] == "KUBE_HOST" {
			hasKubeHost = true
		}
	}
	if !hasTFVar {
		t.Fatal("engine env should contain TF_VAR_argocd_github_token")
	}
	if !hasKubeconfig {
		t.Fatal("engine env should contain KUBECONFIG")
	}
	if hasKubeHost {
		t.Fatal("engine env should not contain KUBE_HOST")
	}
}

func TestUpStateHasDataIsDetected(t *testing.T) {
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })

	secretsSrc := filepath.Join(secretsTestDataDir(t), "secrets.enc.yaml")
	secretsAbs := copyFile(t, secretsSrc, filepath.Join(tmp, "secrets.enc.yaml"))
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(secretsTestDataDir(t), "age.key"))

	cfgPath := writeAtlasYAML(t, tmp, defaultAtlasYAML(t, secretsAbs))

	// Pre-create state file with one resource.
	stateDir := filepath.Join(tmp, ".atlas", "clusters", "local-atlas")
	if err := os.MkdirAll(stateDir, 0700); err != nil {
		t.Fatal(err)
	}
	stateData := map[string]any{
		"version": 4,
		"resources": []any{
			map[string]any{
				"mode": "managed",
				"type": "kubernetes_namespace",
				"name": "test",
			},
		},
	}
	stateBytes, _ := json.Marshal(stateData)
	if err := os.WriteFile(filepath.Join(stateDir, "terraform.tfstate"), stateBytes, 0644); err != nil {
		t.Fatal(err)
	}

	var capturedOpts bootstrap.Options
	deps := upDeps{
		EnsureTool: func(ctx context.Context, cacheDir, tool string) (string, error) {
			return "/fake/" + tool, nil
		},
		NewEngine: func(bin, dir string, env []string) (terraform.Engine, error) {
			return &fakeEngine{outputs: map[string]string{}}, nil
		},
		NewK3d: func(bin string) k3d.Cluster { return &fakeK3d{} },
		Docker: &fakeDocker{},
		NewKube: func(kubeconfig string) (kube.Kube, error) {
			return &fakeKube{}, nil
		},
		Probe: func(ctx context.Context, url string) (bool, error) { return false, nil },
		Run: func(ctx context.Context, d bootstrap.Deps, o bootstrap.Options) error {
			capturedOpts = o
			return nil
		},
	}

	in := upInput{
		Cwd:        tmp,
		ConfigPath: cfgPath,
		Env:        "sandbox",
		Cluster:    "atlas",
		ToolsDir:   "/tmp/tools",
		Local:      true,
		Environ:    []string{},
		Stderr:     io.Discard,
		Stdout:     io.Discard,
	}

	err := runUp(context.Background(), in, deps)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	if !capturedOpts.StateHasData {
		t.Fatal("Options.StateHasData should be true")
	}
}

func TestUpLockHeldFailsWithoutRunning(t *testing.T) {
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })

	secretsSrc := filepath.Join(secretsTestDataDir(t), "secrets.enc.yaml")
	secretsAbs := copyFile(t, secretsSrc, filepath.Join(tmp, "secrets.enc.yaml"))
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(secretsTestDataDir(t), "age.key"))

	cfgPath := writeAtlasYAML(t, tmp, defaultAtlasYAML(t, secretsAbs))

	// Pre-create the lock file and hold it.
	lockDir := filepath.Join(tmp, ".atlas", "clusters", "local-atlas")
	if err := os.MkdirAll(lockDir, 0700); err != nil {
		t.Fatal(err)
	}
	lockFile := filepath.Join(lockDir, ".apply.lock")
	f, err := os.OpenFile(lockFile, os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	if err := f.Truncate(1024); err != nil {
		t.Fatal(err)
	}
	release, err := lock.Acquire(lockFile)
	if err != nil {
		t.Fatalf("failed to acquire initial lock: %v", err)
	}

	var runCalled bool
	deps := upDeps{
		EnsureTool: func(ctx context.Context, cacheDir, tool string) (string, error) {
			return "/fake/" + tool, nil
		},
		NewEngine: func(bin, dir string, env []string) (terraform.Engine, error) {
			return &fakeEngine{outputs: map[string]string{}}, nil
		},
		NewK3d: func(bin string) k3d.Cluster { return &fakeK3d{} },
		Docker: &fakeDocker{},
		NewKube: func(kubeconfig string) (kube.Kube, error) {
			return &fakeKube{}, nil
		},
		Probe: func(ctx context.Context, url string) (bool, error) { return false, nil },
		Run: func(ctx context.Context, d bootstrap.Deps, o bootstrap.Options) error {
			runCalled = true
			return nil
		},
	}

	in := upInput{
		Cwd:        tmp,
		ConfigPath: cfgPath,
		Env:        "sandbox",
		Cluster:    "atlas",
		ToolsDir:   "/tmp/tools",
		Local:      true,
		Environ:    []string{},
		Stderr:     io.Discard,
		Stdout:     io.Discard,
	}

	err = runUp(context.Background(), in, deps)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	if !errors.Is(err, lock.ErrHeld) {
		t.Fatalf("error should wrap lock.ErrHeld: %v", err)
	}
	if runCalled {
		t.Fatal("Run should not have been called")
	}
	release()
}

func TestUpPrintsOutputsNeverPassword(t *testing.T) {
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })

	secretsSrc := filepath.Join(secretsTestDataDir(t), "secrets.enc.yaml")
	secretsAbs := copyFile(t, secretsSrc, filepath.Join(tmp, "secrets.enc.yaml"))
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(secretsTestDataDir(t), "age.key"))

	cfgPath := writeAtlasYAML(t, tmp, defaultAtlasYAML(t, secretsAbs))

	fake := &fakeEngine{
		outputs: map[string]string{
			"argocd_url":            "https://argocd.local",
			"pocket_id_app_url":     "https://pocket.local",
			"homepage_url":          "https://home.local",
			"argocd_admin_password": "super-secret-password",
		},
	}

	deps := upDeps{
		EnsureTool: func(ctx context.Context, cacheDir, tool string) (string, error) {
			return "/fake/" + tool, nil
		},
		NewEngine: func(bin, dir string, env []string) (terraform.Engine, error) {
			return fake, nil
		},
		NewK3d: func(bin string) k3d.Cluster { return &fakeK3d{} },
		Docker: &fakeDocker{},
		NewKube: func(kubeconfig string) (kube.Kube, error) {
			return &fakeKube{}, nil
		},
		Probe: func(ctx context.Context, url string) (bool, error) { return false, nil },
		Run: func(ctx context.Context, d bootstrap.Deps, o bootstrap.Options) error {
			return nil
		},
	}

	var buf bytes.Buffer
	in := upInput{
		Cwd:        tmp,
		ConfigPath: cfgPath,
		Env:        "sandbox",
		Cluster:    "atlas",
		ToolsDir:   "/tmp/tools",
		Local:      true,
		Environ:    []string{},
		Stderr:     io.Discard,
		Stdout:     &buf,
	}

	err := runUp(context.Background(), in, deps)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	out := buf.String()
	if !contains(out, "argocd_url: https://argocd.local") {
		t.Fatalf("stdout should contain argocd_url: %s", out)
	}
	if !contains(out, "pocket_id_app_url: https://pocket.local") {
		t.Fatalf("stdout should contain pocket_id_app_url: %s", out)
	}
	if !contains(out, "homepage_url: https://home.local") {
		t.Fatalf("stdout should contain homepage_url: %s", out)
	}
	if contains(out, "super-secret-password") {
		t.Fatal("stdout should not contain the admin password value")
	}

	// Verify the fake engine only recorded the expected output names.
	expectedNames := map[string]bool{
		"argocd_url": true, "pocket_id_app_url": true, "homepage_url": true,
	}
	for _, name := range fake.recordedOutputNames {
		if !expectedNames[name] {
			t.Fatalf("unexpected Output called with name %q", name)
		}
	}
	if len(fake.recordedOutputNames) != 3 {
		t.Fatalf("expected 3 Output calls, got %d: %v", len(fake.recordedOutputNames), fake.recordedOutputNames)
	}
}

func TestProvisionIsUsageError(t *testing.T) {
	cmd := newProvisionCmd()
	cmd.SetArgs([]string{})
	cmd.SetOut(io.Discard)
	cmd.SetErr(io.Discard)

	err := cmd.Execute()
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	code := ExitCode(err)
	if code != 2 {
		t.Fatalf("exit code = %d; want 2", code)
	}
}

// contains checks if s contains substr.
func contains(s, substr string) bool {
	return len(s) >= len(substr) && (s == substr || len(s) > len(substr) && (s[:len(substr)] == substr || s[len(s)-len(substr):] == substr || findSubstr(s, substr)))
}

func findSubstr(s, substr string) bool {
	for i := 0; i <= len(s)-len(substr); i++ {
		if s[i:i+len(substr)] == substr {
			return true
		}
	}
	return false
}

// upWithOtherCluster runs runUp with a second k3d cluster present and returns
// the error and how many times the bootstrap ran.
func upWithOtherCluster(t *testing.T, yaml string, environ []string) (error, int) {
	t.Helper()
	tmp := makeTempRepo(t)
	t.Cleanup(func() { os.RemoveAll(tmp) })
	secretsAbs := copyFile(t, filepath.Join(secretsTestDataDir(t), "secrets.enc.yaml"), filepath.Join(tmp, "secrets.enc.yaml"))
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(secretsTestDataDir(t), "age.key"))
	cfgPath := writeAtlasYAML(t, tmp, strings.Replace(yaml, "SECRETS", secretsAbs, 1))

	runs := 0
	deps := upDeps{
		EnsureTool: func(ctx context.Context, cacheDir, tool string) (string, error) { return "/fake/" + tool, nil },
		NewEngine: func(bin, dir string, env []string) (terraform.Engine, error) {
			return &fakeEngine{outputs: map[string]string{}}, nil
		},
		NewK3d:  func(bin string) k3d.Cluster { return &fakeK3d{clusters: []string{"homelab-sandbox"}} },
		Docker:  &fakeDocker{},
		NewKube: func(kubeconfig string) (kube.Kube, error) { return &fakeKube{}, nil },
		Probe:   func(ctx context.Context, url string) (bool, error) { return false, nil },
		Run: func(ctx context.Context, d bootstrap.Deps, o bootstrap.Options) error {
			runs++
			return nil
		},
	}
	err := runUp(context.Background(), upInput{
		Cwd: tmp, ConfigPath: cfgPath, Cluster: "atlas", ToolsDir: "/tmp/tools",
		Local: true, Environ: environ, Stderr: io.Discard, Stdout: io.Discard,
	}, deps)
	return err, runs
}

const sharedEnvYAML = `version: 1
secrets:
  provider: sops
  file: SECRETS
  map:
    argocd_github_token:
      key: argocd.github_token
    tailnet_network_name:
      key: tailscale.network_name
module:
%s  argocd_root_app_enabled: true
  coder_enabled: true
  argocd_features_profile: k3d
  tailscale_oauth_client_id: test_client_id
  tailscale_oauth_client_secret: test_client_secret
`

func TestUpRefusesOtherClusterWhenEnvIsDerived(t *testing.T) {
	err, runs := upWithOtherCluster(t, fmt.Sprintf(sharedEnvYAML, ""), []string{"DEVPOD=true", "DEVPOD_WORKSPACE_ID=ws-1"})
	if err == nil || !strings.Contains(err.Error(), "homelab-sandbox") || !strings.Contains(err.Error(), "ws-1") {
		t.Fatalf("want an error naming the other cluster and the derived env, got %v", err)
	}
	if ExitCode(err) != 1 {
		t.Fatalf("exit code = %d; want 1", ExitCode(err))
	}
	if runs != 0 {
		t.Fatalf("bootstrap ran %d times; want 0", runs)
	}
}

func TestUpAllowsOtherClusterWhenEnvIsExplicit(t *testing.T) {
	for name, tc := range map[string]struct {
		yaml    string
		environ []string
	}{
		"module.env": {fmt.Sprintf(sharedEnvYAML, "  env: atlas-1\n"), nil},
		"ATLAS_ENV":  {fmt.Sprintf(sharedEnvYAML, ""), []string{"ATLAS_ENV=atlas-1"}},
	} {
		t.Run(name, func(t *testing.T) {
			err, runs := upWithOtherCluster(t, tc.yaml, tc.environ)
			if err != nil || runs != 1 {
				t.Fatalf("err = %v, runs = %d; want nil, 1", err, runs)
			}
		})
	}
}
