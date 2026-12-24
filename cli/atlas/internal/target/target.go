// Package target resolves local cluster targets and manages per-target kubeconfig.
package target

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"

	"k8s.io/client-go/tools/clientcmd"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"
)

// Target represents a resolved cluster target.
type Target struct {
	ID         string
	Dir        string
	Kubeconfig string
	Local      bool
	K3dName    string
}

var k3dNameRE = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]*[a-z0-9])?$`)

// ResolveLocal resolves a local k3d cluster target.
// ID is "local-<k3dName>". Dir is <repoRoot>/.atlas/clusters/<ID>.
// Kubeconfig is <Dir>/kubeconfig. Creates all directories with mode 0700.
// Returns error if k3dName is empty.
func ResolveLocal(repoRoot, k3dName string) (Target, error) {
	if k3dName == "" {
		return Target{}, fmt.Errorf("k3dName must not be empty")
	}
	if !k3dNameRE.MatchString(k3dName) {
		return Target{}, fmt.Errorf("invalid k3d cluster name %q: use lowercase letters, digits and '-'", k3dName)
	}
	id := "local-" + k3dName
	dir := filepath.Join(repoRoot, ".atlas", "clusters", id)

	// Create .atlas, .atlas/clusters, and .atlas/clusters/<id> with mode 0700.
	for _, p := range []string{
		filepath.Join(repoRoot, ".atlas"),
		filepath.Join(repoRoot, ".atlas", "clusters"),
		dir,
	} {
		if err := os.MkdirAll(p, 0700); err != nil {
			return Target{}, fmt.Errorf("mkdir %s: %w", p, err)
		}
		// os.MkdirAll already sets the mode, but let's be explicit about the
		// final mode in case the directory already existed with different perms.
		if err := os.Chmod(p, 0700); err != nil {
			return Target{}, fmt.Errorf("chmod %s: %w", p, err)
		}
	}

	return Target{
		ID:         id,
		Dir:        dir,
		Kubeconfig: filepath.Join(dir, "kubeconfig"),
		Local:      true,
		K3dName:    k3dName,
	}, nil
}

// FlattenKubeconfig takes a raw kubeconfig, keeps only the context named by
// contextName (its cluster and auth info), sets current-context to it, embeds
// data references, and writes to out with mode 0600.
// Returns error if contextName is not found.
func FlattenKubeconfig(raw []byte, contextName, out string) error {
	cfg, err := clientcmd.Load(raw)
	if err != nil {
		return fmt.Errorf("load kubeconfig: %w", err)
	}

	ctx, ok := cfg.Contexts[contextName]
	if !ok {
		return fmt.Errorf("context %q not found in kubeconfig", contextName)
	}

	cluster := cfg.Clusters[ctx.Cluster]
	if cluster == nil {
		return fmt.Errorf("cluster %q referenced by context %q not found", ctx.Cluster, contextName)
	}

	authInfo := cfg.AuthInfos[ctx.AuthInfo]
	if authInfo == nil {
		return fmt.Errorf("auth info %q referenced by context %q not found", ctx.AuthInfo, contextName)
	}

	// Build a new config with only the selected context's cluster and auth info.
	flat := &clientcmdapi.Config{
		CurrentContext: contextName,
		APIVersion:     "v1",
		Kind:           "Config",
		Contexts: map[string]*clientcmdapi.Context{
			contextName: ctx,
		},
		Clusters: map[string]*clientcmdapi.Cluster{
			ctx.Cluster: cluster,
		},
		AuthInfos: map[string]*clientcmdapi.AuthInfo{
			ctx.AuthInfo: authInfo,
		},
	}

	if err := clientcmdapi.FlattenConfig(flat); err != nil {
		return fmt.Errorf("embed kubeconfig files: %w", err)
	}

	data, err := clientcmd.Write(*flat)
	if err != nil {
		return fmt.Errorf("write flattened kubeconfig: %w", err)
	}

	if err := os.WriteFile(out, data, 0600); err != nil {
		return fmt.Errorf("write flattened kubeconfig to %s: %w", out, err)
	}

	return nil
}

// Record captures the identity of a cluster target.
type Record struct {
	Server        string `json:"server"`
	CAFingerprint string `json:"ca_fingerprint"`
}

// CheckRecord validates that the current cluster matches the recorded target.
// If target.json does not exist, writes it and returns nil.
// If it exists and matches, returns nil.
// If it exists and differs, returns an error naming both servers.
func (t Target) CheckRecord(r Record) error {
	path := filepath.Join(t.Dir, "target.json")

	data, err := os.ReadFile(path)
	if err != nil {
		if !os.IsNotExist(err) {
			return fmt.Errorf("read target.json: %w", err)
		}
		// First use: write the record.
		recData, err := json.Marshal(r)
		if err != nil {
			return fmt.Errorf("marshal record: %w", err)
		}
		if err := os.WriteFile(path, recData, 0600); err != nil {
			return fmt.Errorf("write target.json: %w", err)
		}
		return nil
	}

	var existing Record
	if err := json.Unmarshal(data, &existing); err != nil {
		return fmt.Errorf("unmarshal target.json: %w", err)
	}

	if existing.Server == r.Server && existing.CAFingerprint == r.CAFingerprint {
		return nil
	}

	if existing.Server == r.Server {
		return fmt.Errorf("target %s: the cluster at %s presents a different certificate authority than when the target was created", t.ID, r.Server)
	}
	return fmt.Errorf("target %s was created for another cluster: recorded server %s, current server %s",
		t.ID, existing.Server, r.Server)
}

// RecordFromKubeconfig extracts the server URL and CA fingerprint from a
// kubeconfig for the given context.
func RecordFromKubeconfig(raw []byte, contextName string) (Record, error) {
	cfg, err := clientcmd.Load(raw)
	if err != nil {
		return Record{}, fmt.Errorf("load kubeconfig: %w", err)
	}

	ctx, ok := cfg.Contexts[contextName]
	if !ok {
		return Record{}, fmt.Errorf("context %q not found", contextName)
	}

	cluster := cfg.Clusters[ctx.Cluster]
	if cluster == nil {
		return Record{}, fmt.Errorf("cluster %q not found", ctx.Cluster)
	}

	server := cluster.Server

	var caFingerprint string
	if caData := cluster.CertificateAuthorityData; len(caData) > 0 {
		hash := sha256.Sum256(caData)
		caFingerprint = hex.EncodeToString(hash[:])
	}

	return Record{
		Server:        server,
		CAFingerprint: caFingerprint,
	}, nil
}
