package cmd

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/vymarkov/homelab/cli/atlas/internal/target"
	"k8s.io/client-go/tools/clientcmd"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"
)

// fakeK3dForPrepare records Kubeconfig calls.
type fakeK3dForPrepare struct {
	kubeconfigCalled bool
	kubeconfigData   []byte
	kubeconfigErr    error
}

func (f *fakeK3dForPrepare) Exists(ctx context.Context, name string) (bool, error) {
	return false, nil
}

func (f *fakeK3dForPrepare) List(ctx context.Context) ([]string, error) {
	return nil, nil
}

func (f *fakeK3dForPrepare) Create(ctx context.Context, name string, args []string) error {
	return nil
}

func (f *fakeK3dForPrepare) Kubeconfig(ctx context.Context, name string) ([]byte, error) {
	f.kubeconfigCalled = true
	return f.kubeconfigData, f.kubeconfigErr
}

func buildKubeconfig(t *testing.T, contextName string) []byte {
	clusterName := contextName
	cfg := &clientcmdapi.Config{
		CurrentContext: contextName,
		APIVersion:     "v1",
		Kind:           "Config",
		Contexts: map[string]*clientcmdapi.Context{
			contextName: {
				Cluster:  clusterName,
				AuthInfo: contextName,
			},
		},
		Clusters: map[string]*clientcmdapi.Cluster{
			clusterName: {
				Server:                   "https://127.0.0.1:6443",
				CertificateAuthorityData: []byte("fake-ca-data"),
			},
		},
		AuthInfos: map[string]*clientcmdapi.AuthInfo{
			contextName: {
				Token: "fake-token",
			},
		},
	}
	data, err := clientcmd.Write(*cfg)
	if err != nil {
		t.Fatalf("buildKubeconfig: Write error: %v", err)
	}
	return data
}

func TestPrepareWritesKubeconfigAndRoot(t *testing.T) {
	dir := t.TempDir()
	ctxName := "k3d-atlas"
	rawKubeconfig := buildKubeconfig(t, ctxName)
	k3d := &fakeK3dForPrepare{kubeconfigData: rawKubeconfig}

	// Create target manually since ResolveLocal creates directories.
	id := "local-atlas"
	clusterDir := filepath.Join(dir, ".atlas", "clusters", id)
	if err := os.MkdirAll(clusterDir, 0700); err != nil {
		t.Fatal(err)
	}
	tgt := target.Target{
		ID:         id,
		Dir:        clusterDir,
		Kubeconfig: filepath.Join(clusterDir, "kubeconfig"),
		Local:      true,
		K3dName:    "atlas",
	}

	rendered := []byte(`{"provider":"test"}`)
	fn := prepare(tgt, k3d, ctxName, func() ([]byte, error) {
		return rendered, nil
	})

	if err := fn(context.Background()); err != nil {
		t.Fatalf("prepare error: %v", err)
	}

	// Check kubeconfig was written.
	kcData, err := os.ReadFile(tgt.Kubeconfig)
	if err != nil {
		t.Fatalf("read kubeconfig: %v", err)
	}
	if len(kcData) == 0 {
		t.Error("kubeconfig is empty")
	}

	// Check main.tf.json was written.
	mtfData, err := os.ReadFile(filepath.Join(dir, ".atlas", "clusters", id, "main.tf.json"))
	if err != nil {
		t.Fatalf("read main.tf.json: %v", err)
	}
	if string(mtfData) != string(rendered) {
		t.Errorf("main.tf.json = %s, want %s", mtfData, rendered)
	}

	// Check file permissions (0600).
	info, err := os.Stat(tgt.Kubeconfig)
	if err != nil {
		t.Fatalf("stat kubeconfig: %v", err)
	}
	if info.Mode().Perm() != 0600 {
		t.Errorf("kubeconfig perm = %o, want 0600", info.Mode().Perm())
	}
}

func TestPrepareRefusesMismatchedCluster(t *testing.T) {
	dir := t.TempDir()
	ctxName := "k3d-atlas"
	id := "local-atlas"
	clusterDir := filepath.Join(dir, ".atlas", "clusters", id)
	if err := os.MkdirAll(clusterDir, 0700); err != nil {
		t.Fatal(err)
	}

	// Pre-write a target.json with a different server.
	existingRecord := target.Record{
		Server:        "https://wrong-server:6443",
		CAFingerprint: "abcdef123456",
	}
	recData, _ := json.Marshal(existingRecord)
	os.WriteFile(filepath.Join(clusterDir, "target.json"), recData, 0600)

	tgt := target.Target{
		ID:         id,
		Dir:        clusterDir,
		Kubeconfig: filepath.Join(clusterDir, "kubeconfig"),
		Local:      true,
		K3dName:    "atlas",
	}

	rawKubeconfig := buildKubeconfig(t, ctxName)
	k3d := &fakeK3dForPrepare{kubeconfigData: rawKubeconfig}

	fn := prepare(tgt, k3d, ctxName, func() ([]byte, error) {
		return nil, nil
	})

	err := fn(context.Background())
	if err == nil {
		t.Fatal("expected error from mismatched cluster, got nil")
	}

	// Neither main.tf.json nor kubeconfig should be written.
	mtfPath := filepath.Join(clusterDir, "main.tf.json")
	if _, err := os.Stat(mtfPath); err == nil {
		t.Error("main.tf.json should not exist after mismatch error")
	}
	if _, err := os.Stat(tgt.Kubeconfig); err == nil {
		t.Error("kubeconfig should not be written after mismatch error")
	}
}

func TestPrepareRenderErrorStops(t *testing.T) {
	dir := t.TempDir()
	ctxName := "k3d-atlas"
	id := "local-atlas"
	clusterDir := filepath.Join(dir, ".atlas", "clusters", id)
	if err := os.MkdirAll(clusterDir, 0700); err != nil {
		t.Fatal(err)
	}

	tgt := target.Target{
		ID:         id,
		Dir:        clusterDir,
		Kubeconfig: filepath.Join(clusterDir, "kubeconfig"),
		Local:      true,
		K3dName:    "atlas",
	}

	rawKubeconfig := buildKubeconfig(t, ctxName)
	k3d := &fakeK3dForPrepare{kubeconfigData: rawKubeconfig}

	renderErr := errors.New("render failed")
	fn := prepare(tgt, k3d, ctxName, func() ([]byte, error) {
		return nil, renderErr
	})

	err := fn(context.Background())
	if err == nil {
		t.Fatal("expected render error, got nil")
	}
	if !errors.Is(err, renderErr) {
		t.Errorf("expected error to wrap renderErr, got %v", err)
	}
}
