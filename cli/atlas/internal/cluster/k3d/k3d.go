package k3d

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"strings"

	"github.com/vymarkov/homelab/cli/atlas/internal/atlaserr"
)

// Runner invokes a binary with the given args and returns its stdout. On a
// non-zero exit it returns an error that wraps the *exec.ExitError and carries
// the command's stderr in its message.
type Runner func(ctx context.Context, bin string, args ...string) ([]byte, error)

// Cluster defines the operations for managing a k3d cluster.
type Cluster interface {
	Exists(ctx context.Context, name string) (bool, error)
	List(ctx context.Context) ([]string, error)
	Create(ctx context.Context, name string, args []string) error
	Kubeconfig(ctx context.Context, name string) ([]byte, error)
}

type runner struct {
	bin string
	fn  Runner
}

// New creates a Cluster that uses os/exec to invoke the k3d binary.
func New(bin string) Cluster {
	return &runner{
		bin: bin,
		fn: func(ctx context.Context, bin string, args ...string) ([]byte, error) {
			var stderr bytes.Buffer
			cmd := exec.CommandContext(ctx, bin, args...)
			cmd.Stderr = &stderr
			out, err := cmd.Output()
			if err != nil && stderr.Len() > 0 {
				return out, fmt.Errorf("%w: %s", err, strings.TrimSpace(stderr.String()))
			}
			return out, err
		},
	}
}

// NewWithRunner creates a Cluster that uses the provided Runner (for tests).
func NewWithRunner(bin string, r Runner) Cluster {
	return &runner{bin: bin, fn: r}
}

// CreateArgs returns the full argv (after the k3d binary) for creating a cluster.
// When driver is "vfs" it adds the --snapshotter=native args.
// When network is non-empty it adds --network <network>.
// Always adds --k3s-arg --disable=servicelb@server:*.
func CreateArgs(name, driver, network string) []string {
	var args []string
	args = append(args, "cluster", "create", name)
	args = append(args, "--kubeconfig-update-default=false")
	args = append(args, "--kubeconfig-switch-context=false")
	if driver == "vfs" {
		args = append(args, "--k3s-arg", "--snapshotter=native@server:*")
		args = append(args, "--k3s-arg", "--snapshotter=native@agent:*")
	}
	args = append(args, "--k3s-arg", "--disable=servicelb@server:*")
	if network != "" {
		args = append(args, "--network", network)
	}
	args = append(args, "--wait")
	return args
}

func (r *runner) Exists(ctx context.Context, name string) (bool, error) {
	_, err := r.fn(ctx, r.bin, "cluster", "get", name)
	if err == nil {
		return true, nil
	}
	stderr := strings.ToLower(err.Error())
	if strings.Contains(stderr, "no nodes found") {
		return false, nil
	}
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) {
		hint := k3dHint(stderr)
		return false, atlaserr.New("k3d", "cluster.get", err, hint)
	}
	return false, err
}

// List returns the names of all k3d clusters on this Docker engine.
func (r *runner) List(ctx context.Context) ([]string, error) {
	out, err := r.fn(ctx, r.bin, "cluster", "list", "-o", "json")
	if err != nil {
		return nil, atlaserr.New("k3d", "cluster.list", err, k3dHint(strings.ToLower(err.Error())))
	}
	var clusters []struct {
		Name string `json:"name"`
	}
	if err := json.Unmarshal(out, &clusters); err != nil {
		return nil, fmt.Errorf("parse k3d cluster list: %w", err)
	}
	names := make([]string, 0, len(clusters))
	for _, c := range clusters {
		names = append(names, c.Name)
	}
	return names, nil
}

func k3dHint(stderr string) string {
	switch {
	case strings.Contains(stderr, "docker") && (strings.Contains(stderr, "connect") || strings.Contains(stderr, "daemon")):
		return "Start Docker"
	case strings.Contains(stderr, "already exists"):
		return "Use the existing cluster or delete it with `k3d cluster delete <name>`"
	case strings.Contains(stderr, "port") && strings.Contains(stderr, "in use"):
		return "Free the k3d API port"
	default:
		return "Check k3d and Docker"
	}
}

func (r *runner) Create(ctx context.Context, name string, args []string) error {
	if len(args) < 3 || args[0] != "cluster" || args[1] != "create" || args[2] != name {
		return fmt.Errorf("k3d create: args must start with `cluster create %s` (use CreateArgs)", name)
	}
	if _, err := r.fn(ctx, r.bin, args...); err != nil {
		return fmt.Errorf("k3d cluster create: %w", err)
	}
	return nil
}

func (r *runner) Kubeconfig(ctx context.Context, name string) ([]byte, error) {
	out, err := r.fn(ctx, r.bin, "kubeconfig", "get", name)
	if err != nil {
		return nil, fmt.Errorf("k3d kubeconfig get: %w", err)
	}
	return out, nil
}
