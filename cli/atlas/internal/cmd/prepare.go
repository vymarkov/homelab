package cmd

import (
	"context"
	"os"
	"path/filepath"

	"github.com/vymarkov/homelab/cli/atlas/internal/cluster/k3d"
	"github.com/vymarkov/homelab/cli/atlas/internal/target"
)

// prepare returns a func that prepares the target directory with a flattened
// kubeconfig and rendered main.tf.json. It validates the cluster record before
// writing anything.
func prepare(t target.Target, k k3d.Cluster, contextName string, renderFn func() ([]byte, error)) func(ctx context.Context) error {
	return func(ctx context.Context) error {
		// 1. Get raw kubeconfig from k3d.
		raw, err := k.Kubeconfig(ctx, t.K3dName)
		if err != nil {
			return err
		}

		// 2. Extract and validate the cluster record.
		rec, err := target.RecordFromKubeconfig(raw, contextName)
		if err != nil {
			return err
		}
		if err := t.CheckRecord(rec); err != nil {
			return err
		}

		// 3. Write the flattened kubeconfig.
		if err := target.FlattenKubeconfig(raw, contextName, t.Kubeconfig); err != nil {
			return err
		}

		// 4. Render and write main.tf.json.
		data, err := renderFn()
		if err != nil {
			return err
		}
		if err := os.MkdirAll(t.Dir, 0700); err != nil {
			return err
		}
		return os.WriteFile(filepath.Join(t.Dir, "main.tf.json"), data, 0600)
	}
}
