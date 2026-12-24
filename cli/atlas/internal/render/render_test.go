package render

import (
	"encoding/json"
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/vymarkov/homelab/cli/atlas/internal/config"
	"github.com/vymarkov/homelab/cli/atlas/internal/modschema"
	"github.com/vymarkov/homelab/cli/atlas/internal/secrets"
)

func newTestConfig() *config.Config {
	return &config.Config{
		Version: 1,
		Module: map[string]any{
			"env":                           "sandbox",
			"argocd_root_app_enabled":       true,
			"coder_enabled":                 true,
			"argocd_features_profile":       "k3d",
			"tailscale_dnsconfig_enabled":   true,
			"t3_relay_enabled":              true,
			"tailscale_oauth_client_id":     "ts_client_id",
			"tailscale_oauth_client_secret": "ts_client_secret",
		},
		CoreDNS: config.CoreDNS{
			Enabled:      true,
			NameserverIP: "10.43.0.20",
		},
	}
}

func newTestSecrets() []secrets.Resolved {
	return []secrets.Resolved{
		{Name: "argocd_github_token", Value: "S3CR3T", Sensitive: true, Null: false},
		{Name: "coderd_api_token", Value: "S3CR3T", Sensitive: true, Null: false},
	}
}

func newTestVars() ([]modschema.Var, error) {
	return modschema.FromDir("../../../../terraform")
}

func testRenderEnv(c *config.Config) string {
	if v, ok := c.Module["env"].(string); ok && v != "" {
		return v
	}
	return "sandbox"
}

func TestRenderModuleSourceAndWiring(t *testing.T) {
	c := newTestConfig()
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}

	var root map[string]any
	if err := json.Unmarshal(out, &root); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	// module.k8s.source must be "../../../terraform"
	modules := root["module"].(map[string]any)
	k8s := modules["k8s"].(map[string]any)
	if got := k8s["source"].(string); got != "../../../terraform" {
		t.Errorf("module.k8s.source = %q; want ../../../terraform", got)
	}

	// module.k8s.env must be "${var.env}"
	if got := k8s["env"].(string); got != "${var.env}" {
		t.Errorf("module.k8s.env = %q; want ${var.env}", got)
	}

	// module.k8s.argocd_root_app_enabled must be "${var.argocd_root_app_enabled}"
	if got := k8s["argocd_root_app_enabled"].(string); got != "${var.argocd_root_app_enabled}" {
		t.Errorf("module.k8s.argocd_root_app_enabled = %q; want ${var.argocd_root_app_enabled}", got)
	}

	// module.k8s.argocd_features_profile must be literal "k3d"
	if got := k8s["argocd_features_profile"].(string); got != "k3d" {
		t.Errorf("module.k8s.argocd_features_profile = %q; want k3d", got)
	}

	// module.k8s.tailscale_dnsconfig_enabled must be literal true
	if got := k8s["tailscale_dnsconfig_enabled"]; got != true {
		t.Errorf("module.k8s.tailscale_dnsconfig_enabled = %v; want true", got)
	}

	// module.k8s must contain secret variables
	if _, ok := k8s["argocd_github_token"]; !ok {
		t.Error("module.k8s missing argocd_github_token key")
	}
}

func TestRenderSecretsAreVariablesNotValues(t *testing.T) {
	c := newTestConfig()
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}

	// The literal value "S3CR3T" must not appear anywhere in the output.
	if strings.Contains(string(out), "S3CR3T") {
		t.Error("output contains literal secret value S3CR3T")
	}

	var root map[string]any
	if err := json.Unmarshal(out, &root); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	// variable blocks must exist for each secret
	varsBlock := root["variable"].(map[string]any)
	for _, name := range []string{"argocd_github_token", "coderd_api_token"} {
		v := varsBlock[name]
		if v == nil {
			t.Errorf("variable block missing for %s", name)
			continue
		}
		vm := v.(map[string]any)
		// sensitive must be true
		if !vm["sensitive"].(bool) {
			t.Errorf("variable %s sensitive = false; want true", name)
		}
	}

	// module.k8s must use ${var.<name>} not literal values
	modules := root["module"].(map[string]any)
	k8s := modules["k8s"].(map[string]any)
	for _, name := range []string{"argocd_github_token", "coderd_api_token"} {
		val := k8s[name]
		want := "${var." + name + "}"
		if got, ok := val.(string); !ok || got != want {
			t.Errorf("module.k8s.%s = %v; want %q", name, val, want)
		}
	}
}

func TestRenderNullSecretHasNullDefault(t *testing.T) {
	c := newTestConfig()
	res := []secrets.Resolved{
		{Name: "argocd_github_token", Value: "", Sensitive: true, Null: true},
	}
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}

	var root map[string]any
	if err := json.Unmarshal(out, &root); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	varsBlock := root["variable"].(map[string]any)
	v := varsBlock["argocd_github_token"].(map[string]any)
	if v["default"] != nil {
		t.Errorf("variable argocd_github_token default = %v; want null", v["default"])
	}
}

func TestRenderOutputsPresent(t *testing.T) {
	c := newTestConfig()
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}

	var root map[string]any
	if err := json.Unmarshal(out, &root); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	outputs := root["output"].(map[string]any)
	wantOutputs := []string{"argocd_url", "pocket_id_app_url", "homepage_url", "argocd_admin_password"}
	for _, name := range wantOutputs {
		if outputs[name] == nil {
			t.Errorf("output block missing for %s", name)
		}
	}

	// argocd_admin_password must be sensitive
	adminPw := outputs["argocd_admin_password"].(map[string]any)
	if !adminPw["sensitive"].(bool) {
		t.Error("output argocd_admin_password sensitive = false; want true")
	}

	// argocd_url must use nonsensitive
	argocdURL := outputs["argocd_url"].(map[string]any)
	val := argocdURL["value"].(string)
	if val != "${nonsensitive(module.k8s.argocd_url)}" {
		t.Errorf("output argocd_url value = %q; want an interpolated nonsensitive(...) expression", val)
	}
	if pw := adminPw["value"].(string); pw != "${module.k8s.argocd_admin_password}" {
		t.Errorf("admin password value = %q; want ${module.k8s.argocd_admin_password}", pw)
	}
}

func TestRenderCoreDNSOnlyWhenEnabled(t *testing.T) {
	// When CoreDNS.Enabled is false, no coredns_custom resource.
	c := newTestConfig()
	c.CoreDNS.Enabled = false
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}

	var root map[string]any
	if err := json.Unmarshal(out, &root); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	resources := root["resource"]
	if resources != nil {
		rm := resources.(map[string]any)
		if _, ok := rm["kubernetes_config_map_v1"]; ok {
			if _, ok := rm["kubernetes_config_map_v1"].(map[string]any)["coredns_custom"]; ok {
				t.Error("coredns_custom resource present when CoreDNS.Enabled is false")
			}
		}
	}
}

func TestRenderCoreDNSCountFollowsRelay(t *testing.T) {
	c := newTestConfig()
	c.CoreDNS.Enabled = true
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	// Case 1: t3_relay_enabled true, tailscale_dnsconfig_enabled false => count 1
	c.Module["t3_relay_enabled"] = true
	c.Module["tailscale_dnsconfig_enabled"] = false
	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}
	var root map[string]any
	json.Unmarshal(out, &root)
	resources := root["resource"].(map[string]any)
	cm := resources["kubernetes_config_map_v1"].(map[string]any)["coredns_custom"].(map[string]any)
	count := cm["count"].(float64)
	if count != 1 {
		t.Errorf("count = %v; want 1 when t3_relay_enabled=true", count)
	}

	// Case 2: both false => count 0
	c.Module["t3_relay_enabled"] = false
	c.Module["tailscale_dnsconfig_enabled"] = false
	out, err = Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}
	json.Unmarshal(out, &root)
	cm = root["resource"].(map[string]any)["kubernetes_config_map_v1"].(map[string]any)["coredns_custom"].(map[string]any)
	count = cm["count"].(float64)
	if count != 0 {
		t.Errorf("count = %v; want 0 when both false", count)
	}
}

func TestRenderBackendLocal(t *testing.T) {
	c := newTestConfig()
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}

	var root map[string]any
	if err := json.Unmarshal(out, &root); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	terraform := root["terraform"].(map[string]any)
	backend := terraform["backend"].(map[string]any)
	local := backend["local"].(map[string]any)
	if got := local["path"].(string); got != "terraform.tfstate" {
		t.Errorf("backend.local.path = %q; want terraform.tfstate", got)
	}

	// required_version >= 1.6.0
	if got := terraform["required_version"].(string); got != ">= 1.6.0" {
		t.Errorf("required_version = %q; want >= 1.6.0", got)
	}

	// required_providers.kubernetes
	prov := terraform["required_providers"].(map[string]any)
	k8sProv := prov["kubernetes"].(map[string]any)
	if got := k8sProv["source"].(string); got != "hashicorp/kubernetes" {
		t.Errorf("required_providers.kubernetes.source = %q; want hashicorp/kubernetes", got)
	}
}

func TestRenderMissingEnvErrors(t *testing.T) {
	c := newTestConfig()
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	_, err = Render(c, res, vars, "")
	if err == nil {
		t.Fatal("Render: expected error for missing env; got nil")
	}
	if !strings.Contains(err.Error(), "env must be set") {
		t.Errorf("error = %q; want env must be set", err.Error())
	}
}

func TestRenderUnknownModuleKeyErrors(t *testing.T) {
	c := newTestConfig()
	c.Module["unknown_fake_key"] = "x"
	res := newTestSecrets()
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	_, err = Render(c, res, vars, testRenderEnv(c))
	if err == nil {
		t.Fatal("Render: expected error for unknown module key; got nil")
	}
	if !strings.Contains(err.Error(), "unknown module key: unknown_fake_key") {
		t.Errorf("error = %q; want unknown module key: unknown_fake_key", err.Error())
	}
}

var updateGolden = flag.Bool("update", false, "update golden file")

func TestRenderGolden(t *testing.T) {
	c := &config.Config{
		Version: 1,
		Module: map[string]any{
			"env":                           "sandbox",
			"argocd_root_app_enabled":       true,
			"coder_enabled":                 true,
			"argocd_features_profile":       "k3d",
			"tailscale_dnsconfig_enabled":   true,
			"tailscale_oauth_client_id":     "ts_client_id",
			"tailscale_oauth_client_secret": "ts_client_secret",
		},
		CoreDNS: config.CoreDNS{
			Enabled:      true,
			NameserverIP: "10.43.0.20",
		},
	}
	res := []secrets.Resolved{
		{Name: "argocd_github_token", Value: "S3CR3T", Sensitive: true, Null: false},
	}
	vars, err := newTestVars()
	if err != nil {
		t.Fatalf("FromDir: %v", err)
	}

	out, err := Render(c, res, vars, testRenderEnv(c))
	if err != nil {
		t.Fatalf("Render: %v", err)
	}

	goldenDir := filepath.Join("testdata", "golden")
	goldenPath := filepath.Join(goldenDir, "main.tf.json")

	if *updateGolden {
		if err := os.MkdirAll(goldenDir, 0o755); err != nil {
			t.Fatalf("mkdir golden: %v", err)
		}
		if err := os.WriteFile(goldenPath, out, 0o644); err != nil {
			t.Fatalf("write golden: %v", err)
		}
		t.Logf("wrote golden file %s", goldenPath)
		return
	}

	golden, err := os.ReadFile(goldenPath)
	if err != nil {
		t.Fatalf("read golden: %v", err)
	}

	if string(out) != string(golden) {
		t.Errorf("golden mismatch")
		t.Logf("hint: run with -update to regenerate golden")
	}
}

func TestRenderProviderIsEmptyObject(t *testing.T) {
	c := newTestConfig()
	vars, err := newTestVars()
	if err != nil {
		t.Fatal(err)
	}
	out, err := Render(c, newTestSecrets(), vars, "sandbox")
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if err := json.Unmarshal(out, &m); err != nil {
		t.Fatal(err)
	}
	p, ok := m["provider"].(map[string]any)["kubernetes"].(map[string]any)
	if !ok || len(p) != 0 {
		t.Errorf("provider.kubernetes = %#v; want empty object", m["provider"])
	}
	if strings.Contains(string(out), `\u003e`) {
		t.Error("output must not HTML-escape characters")
	}
}
