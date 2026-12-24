package terraform

import (
	"sort"
	"strings"
)

// ChildEnv builds the environment for terraform: parent minus every KUBE_* variable,
// KUBECONFIG, PG_*, TF_ENCRYPTION and every TF_* variable EXCEPT the allowlist
// TF_PLUGIN_CACHE_DIR and TF_CLI_CONFIG_FILE; then KUBECONFIG=<kubeconfig> and
// KUBE_CONFIG_PATH=<kubeconfig>; then TF_VAR_<k>=<v> for each tfvars entry.
// Output order: kept parent entries in original order, then KUBECONFIG,
// KUBE_CONFIG_PATH, then TF_VAR_* sorted by key. Entries without '=' are dropped.
func ChildEnv(parent []string, kubeconfig string, tfvars map[string]string) []string {
	// Build allowlist set for TF_*
	allowedTF := map[string]bool{
		"TF_PLUGIN_CACHE_DIR": true,
		"TF_CLI_CONFIG_FILE":  true,
	}

	var result []string

	// Phase 1: kept parent entries in original order
	for _, e := range parent {
		idx := strings.Index(e, "=")
		if idx < 0 {
			// Drop entries without '='
			continue
		}
		key := e[:idx]

		// Drop KUBE_*
		if strings.HasPrefix(key, "KUBE_") {
			continue
		}
		// Drop KUBECONFIG
		if key == "KUBECONFIG" {
			continue
		}
		// Drop PG_*
		if strings.HasPrefix(key, "PG_") {
			continue
		}
		// Drop TF_ENCRYPTION
		if key == "TF_ENCRYPTION" {
			continue
		}
		// Drop TF_* unless in allowlist
		if strings.HasPrefix(key, "TF_") {
			if !allowedTF[key] {
				continue
			}
		}
		// Drop TF_VAR_* (they will be re-added from tfvars)
		if strings.HasPrefix(key, "TF_VAR_") {
			continue
		}
		// Drop TF_CLI_ARGS and TF_CLI_ARGS_*
		if key == "TF_CLI_ARGS" || strings.HasPrefix(key, "TF_CLI_ARGS_") {
			continue
		}

		result = append(result, e)
	}

	// Phase 2: KUBECONFIG and KUBE_CONFIG_PATH
	result = append(result, "KUBECONFIG="+kubeconfig)
	result = append(result, "KUBE_CONFIG_PATH="+kubeconfig)

	// Phase 3: TF_VAR_* sorted by key
	if len(tfvars) > 0 {
		var keys []string
		for k := range tfvars {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			result = append(result, "TF_VAR_"+k+"="+tfvars[k])
		}
	}

	return result
}
