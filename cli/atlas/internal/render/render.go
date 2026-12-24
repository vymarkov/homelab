// Package render produces a Terraform root configuration as JSON (main.tf.json)
// for a given atlas.yaml config, resolved secrets, and module variable schema.
package render

import (
	"bytes"
	"encoding/json"
	"fmt"

	"github.com/vymarkov/homelab/cli/atlas/internal/config"
	"github.com/vymarkov/homelab/cli/atlas/internal/modschema"
	"github.com/vymarkov/homelab/cli/atlas/internal/secrets"
)

const (
	kubernetesProviderSource = "hashicorp/kubernetes"
	kubernetesProviderVer    = "~> 2.35"

	toggleEnv        = "env"
	toggleArgocdRoot = "argocd_root_app_enabled"
	toggleCoder      = "coder_enabled"
)

var toggles = []string{toggleArgocdRoot, toggleCoder}

// Render produces a Terraform root configuration as JSON (main.tf.json).
// env is the resolved Terraform environment name (from config or --local derivation).
func Render(c *config.Config, res []secrets.Resolved, vars []modschema.Var, env string) ([]byte, error) {
	if env == "" {
		return nil, fmt.Errorf("env must be set")
	}
	for _, name := range toggles {
		if _, ok := c.Module[name]; !ok {
			return nil, fmt.Errorf("module.%s must be set in atlas.yaml", name)
		}
	}

	// Collect secret names.
	secretNames := make([]string, 0, len(res))
	for _, s := range res {
		secretNames = append(secretNames, s.Name)
	}

	rendered := append([]string{toggleEnv}, toggles...)
	if err := modschema.CheckInputs(vars, c.Module, secretNames, rendered); err != nil {
		return nil, err
	}

	// Build the root JSON structure using sorted keys.
	root := make(map[string]any)

	// terraform block
	root["terraform"] = map[string]any{
		"required_version": ">= 1.6.0",
		"required_providers": map[string]any{
			"kubernetes": map[string]any{
				"source":  kubernetesProviderSource,
				"version": kubernetesProviderVer,
			},
		},
		"backend": map[string]any{
			"local": map[string]any{
				"path": "terraform.tfstate",
			},
		},
	}

	// provider.kubernetes = {}
	root["provider"] = map[string]any{
		"kubernetes": map[string]any{},
	}

	// variable blocks
	varsBlock := make(map[string]any)

	varsBlock[toggleEnv] = map[string]any{
		"type":    "string",
		"default": env,
	}

	// toggle variables
	for _, name := range toggles {
		varsBlock[name] = map[string]any{
			"type":    "bool",
			"default": c.Module[name],
		}
	}

	// secret variables
	for _, s := range res {
		v := map[string]any{
			"type":      "string",
			"sensitive": s.Sensitive,
		}
		if s.Null {
			v["default"] = nil
		}
		varsBlock[s.Name] = v
	}
	root["variable"] = varsBlock

	// module.k8s
	modInputs := make(map[string]any)
	modInputs["source"] = "../../../terraform"

	// env and toggles as var references
	modInputs[toggleEnv] = "${var.env}"
	for _, name := range toggles {
		modInputs[name] = "${var." + name + "}"
	}

	// module keys that are NOT env or toggles => literal
	for k, v := range c.Module {
		if k == toggleEnv {
			continue
		}
		found := false
		for _, t := range toggles {
			if k == t {
				found = true
				break
			}
		}
		if found {
			continue
		}
		modInputs[k] = v
	}

	// secret inputs as var references
	for _, s := range res {
		modInputs[s.Name] = "${var." + s.Name + "}"
	}

	root["module"] = map[string]any{
		"k8s": modInputs,
	}

	// output blocks
	outputs := make(map[string]any)
	outputs["argocd_url"] = map[string]any{
		"description": "Argo CD UI URL",
		"value":       "${nonsensitive(module.k8s.argocd_url)}",
	}
	outputs["pocket_id_app_url"] = map[string]any{
		"description": "Pocket ID MagicDNS URL (Layer 3 issuer). Null when Argo CD is off.",
		"value":       "${nonsensitive(module.k8s.pocket_id_app_url)}",
	}
	outputs["homepage_url"] = map[string]any{
		"description": "Homepage UI URL",
		"value":       "${nonsensitive(module.k8s.homepage_url)}",
	}
	outputs["argocd_admin_password"] = map[string]any{
		"description": "Password for the ArgoCD admin user",
		"value":       "${module.k8s.argocd_admin_password}",
		"sensitive":   true,
	}
	root["output"] = outputs

	// resource: coredns_custom (only when CoreDNS.Enabled)
	if c.CoreDNS.Enabled {
		count := 0
		if c.Module["tailscale_dnsconfig_enabled"] == true || c.Module["t3_relay_enabled"] == true {
			count = 1
		}
		nsIP := c.CoreDNS.NameserverIP
		if nsIP == "" {
			nsIP, _ = c.Module["tailscale_nameserver_cluster_ip"].(string)
		}
		if nsIP == "" {
			return nil, fmt.Errorf("coredns.nameserver_ip must be set in atlas.yaml when coredns.enabled is true")
		}
		tsServer := fmt.Sprintf("ts.net:53 {\n  errors\n  cache 30\n  forward . %s\n}\n", nsIP)
		root["resource"] = map[string]any{
			"kubernetes_config_map_v1": map[string]any{
				"coredns_custom": map[string]any{
					"count": count,
					"metadata": map[string]any{
						"name":      "coredns-custom",
						"namespace": "kube-system",
					},
					"data": map[string]any{
						"ts.server": tsServer,
					},
				},
			},
		}
	}

	// json.MarshalIndent with sorted keys
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(root); err != nil {
		return nil, fmt.Errorf("marshal json: %w", err)
	}
	return buf.Bytes(), nil
}
