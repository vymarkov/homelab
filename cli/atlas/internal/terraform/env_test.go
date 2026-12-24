package terraform

import (
	"sort"
	"strings"
	"testing"
)

func TestChildEnvDropsInheritedKubeAndTF(t *testing.T) {
	parent := []string{
		"KUBE_HOST=host",
		"KUBE_TOKEN=t",
		"KUBE_CTX=c",
		"KUBECONFIG=/old",
		"TF_VAR_x=1",
		"TF_CLI_ARGS_plan=-lock=false",
		"TF_LOG=debug",
		"TF_ENCRYPTION=x",
		"PG_CONN_STR=p",
		"TF_PLUGIN_CACHE_DIR=/cache",
		"TF_CLI_CONFIG_FILE=/cfg",
		"PATH=/bin",
		"HOME=/h",
	}

	kubeconfig := "/tmp/new-kubeconfig"
	result := ChildEnv(parent, kubeconfig, nil)

	// Collect keys that appear in result
	keys := make(map[string]bool)
	for _, e := range result {
		idx := strings.Index(e, "=")
		if idx < 0 {
			continue
		}
		keys[e[:idx]] = true
	}

	// Dropped vars must not appear
	for _, drop := range []string{"KUBE_HOST", "KUBE_TOKEN", "KUBE_CTX", "KUBECONFIG_orig", "TF_VAR_x", "TF_CLI_ARGS_plan", "TF_LOG", "TF_ENCRYPTION", "PG_CONN_STR"} {
		if keys[drop] {
			t.Errorf("dropped var %s still present", drop)
		}
	}

	// Kept vars must appear
	for _, keep := range []string{"PATH", "HOME", "TF_PLUGIN_CACHE_DIR", "TF_CLI_CONFIG_FILE"} {
		if !keys[keep] {
			t.Errorf("kept var %s missing", keep)
		}
	}

	// KUBECONFIG and KUBE_CONFIG_PATH must be set to kubeconfig
	var foundKubeconfig, foundKubeConfigPath bool
	for _, e := range result {
		if strings.HasPrefix(e, "KUBECONFIG=") {
			if e[len("KUBECONFIG="):] != kubeconfig {
				t.Errorf("KUBECONFIG=%s want %s", e[len("KUBECONFIG="):], kubeconfig)
			}
			foundKubeconfig = true
		}
		if strings.HasPrefix(e, "KUBE_CONFIG_PATH=") {
			if e[len("KUBE_CONFIG_PATH="):] != kubeconfig {
				t.Errorf("KUBE_CONFIG_PATH=%s want %s", e[len("KUBE_CONFIG_PATH="):], kubeconfig)
			}
			foundKubeConfigPath = true
		}
	}
	if !foundKubeconfig {
		t.Error("KUBECONFIG not set")
	}
	if !foundKubeConfigPath {
		t.Error("KUBE_CONFIG_PATH not set")
	}

	// Order: kept parent entries in original order, then KUBECONFIG, KUBE_CONFIG_PATH
	// Find positions
	pos := make(map[string]int)
	for i, e := range result {
		idx := strings.Index(e, "=")
		if idx < 0 {
			continue
		}
		pos[e[:idx]] = i
	}

	// PATH and HOME should appear before KUBECONFIG
	for _, k := range []string{"PATH", "HOME"} {
		if pos[k] >= pos["KUBECONFIG"] {
			t.Errorf("%s at %d should be before KUBECONFIG at %d", k, pos[k], pos["KUBECONFIG"])
		}
	}

	// TF_PLUGIN_CACHE_DIR and TF_CLI_CONFIG_FILE should appear before KUBECONFIG
	for _, k := range []string{"TF_PLUGIN_CACHE_DIR", "TF_CLI_CONFIG_FILE"} {
		if pos[k] >= pos["KUBECONFIG"] {
			t.Errorf("%s at %d should be before KUBECONFIG at %d", k, pos[k], pos["KUBECONFIG"])
		}
	}

	// KUBECONFIG should come before KUBE_CONFIG_PATH
	if pos["KUBECONFIG"] >= pos["KUBE_CONFIG_PATH"] {
		t.Errorf("KUBECONFIG at %d should be before KUBE_CONFIG_PATH at %d", pos["KUBECONFIG"], pos["KUBE_CONFIG_PATH"])
	}
}

func TestChildEnvSetsBothKubeconfigVars(t *testing.T) {
	kubeconfig := "/tmp/kc"
	result := ChildEnv(nil, kubeconfig, nil)

	var found int
	for _, e := range result {
		if e == "KUBECONFIG="+kubeconfig || e == "KUBE_CONFIG_PATH="+kubeconfig {
			found++
		}
	}
	if found != 2 {
		t.Errorf("expected both KUBECONFIG and KUBE_CONFIG_PATH, got %d", found)
	}
}

func TestChildEnvAddsTFVarPrefixSorted(t *testing.T) {
	tfvars := map[string]string{
		"z_var": "zval",
		"a_var": "aval",
		"m_var": "mval",
	}
	result := ChildEnv(nil, "/tmp/kc", tfvars)

	// Collect TF_VAR_* entries
	var tfvarsEntries []string
	for _, e := range result {
		if strings.HasPrefix(e, "TF_VAR_") {
			tfvarsEntries = append(tfvarsEntries, e)
		}
	}

	// Check they are sorted by key
	sorted := make([]string, len(tfvarsEntries))
	copy(sorted, tfvarsEntries)
	sort.Slice(sorted, func(i, j int) bool {
		ki := strings.Index(sorted[i], "=")
		kj := strings.Index(sorted[j], "=")
		return sorted[i][:ki] < sorted[j][:kj]
	})

	for i, s := range sorted {
		if s != tfvarsEntries[i] {
			t.Errorf("TF_VAR entries not sorted: got %v, want %v", tfvarsEntries, sorted)
			break
		}
	}

	// Check correct values
	expected := map[string]string{
		"a_var": "aval",
		"m_var": "mval",
		"z_var": "zval",
	}
	for _, e := range tfvarsEntries {
		idx := strings.Index(e, "=")
		k := strings.TrimPrefix(e[:idx], "TF_VAR_")
		v := e[idx+1:]
		if want, ok := expected[k]; !ok || v != want {
			t.Errorf("TF_VAR %s = %s, want %s", k, v, want)
		}
	}
}

func TestChildEnvDropsEntriesWithoutEquals(t *testing.T) {
	parent := []string{
		"NOEQUALS",
		"ALSO_NOEQUALS=",
		"HAS_EQ=value",
	}
	result := ChildEnv(parent, "/tmp/kc", nil)

	for _, e := range result {
		if !strings.Contains(e, "=") {
			t.Errorf("entry without = not dropped: %q", e)
		}
	}
}
