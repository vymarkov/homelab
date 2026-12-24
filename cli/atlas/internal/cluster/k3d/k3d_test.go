package k3d_test

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"testing"

	"github.com/vymarkov/homelab/cli/atlas/internal/cluster/k3d"
)

func TestCreateArgsOverlay(t *testing.T) {
	args := k3d.CreateArgs("mycluster", "overlay2", "k3d-mycluster")
	expected := []string{
		"cluster", "create", "mycluster",
		"--kubeconfig-update-default=false",
		"--kubeconfig-switch-context=false",
		"--k3s-arg", "--disable=servicelb@server:*",
		"--network", "k3d-mycluster",
		"--wait",
	}
	if len(args) != len(expected) {
		t.Fatalf("expected %d args, got %d: %v", len(expected), len(args), args)
	}
	for i, exp := range expected {
		if args[i] != exp {
			t.Errorf("args[%d] = %q, want %q", i, args[i], exp)
		}
	}
}

func TestCreateArgsVFS(t *testing.T) {
	args := k3d.CreateArgs("mycluster", "vfs", "")
	expected := []string{
		"cluster", "create", "mycluster",
		"--kubeconfig-update-default=false",
		"--kubeconfig-switch-context=false",
		"--k3s-arg", "--snapshotter=native@server:*",
		"--k3s-arg", "--snapshotter=native@agent:*",
		"--k3s-arg", "--disable=servicelb@server:*",
		"--wait",
	}
	if len(args) != len(expected) {
		t.Fatalf("expected %d args, got %d: %v", len(expected), len(args), args)
	}
	for i, exp := range expected {
		if args[i] != exp {
			t.Errorf("args[%d] = %q, want %q", i, args[i], exp)
		}
	}
}

func TestCreateArgsNoNetwork(t *testing.T) {
	args := k3d.CreateArgs("mycluster", "overlay2", "")
	for _, a := range args {
		if a == "--network" {
			t.Error("expected no --network arg when network is empty")
		}
	}
}

func TestExistsTrueOnExitZero(t *testing.T) {
	runner := func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		return []byte("mycluster"), nil
	}
	c := k3d.NewWithRunner("k3d", runner)
	exists, err := c.Exists(context.Background(), "mycluster")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !exists {
		t.Error("expected Exists to return true")
	}
}

func TestExistsFalseWhenClusterMissing(t *testing.T) {
	runner := func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		return nil, fmt.Errorf("exit status 1: FATA No nodes found for given cluster")
	}
	c := k3d.NewWithRunner("k3d", runner)
	exists, err := c.Exists(context.Background(), "mycluster")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if exists {
		t.Error("expected Exists to return false")
	}
}

func TestExistsErrorOnDockerExit(t *testing.T) {
	var exitErr *exec.ExitError
	err := exec.Command("false").Run()
	if err == nil || !errors.As(err, &exitErr) {
		t.Fatal("expected *exec.ExitError from 'false'")
	}
	runner := func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		return nil, fmt.Errorf("%w: cannot connect to the docker daemon", exitErr)
	}
	c := k3d.NewWithRunner("k3d", runner)
	exists, err := c.Exists(context.Background(), "mycluster")
	if err == nil {
		t.Fatal("expected error")
	}
	if exists {
		t.Error("expected Exists to return false on error")
	}
}

func TestExistsErrorOnOtherFailure(t *testing.T) {
	runner := func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		return nil, fmt.Errorf("command not found")
	}
	c := k3d.NewWithRunner("k3d", runner)
	exists, err := c.Exists(context.Background(), "mycluster")
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	if exists {
		t.Error("expected Exists to return false on error")
	}
}

func TestCreateRunsExpectedArgs(t *testing.T) {
	var gotBin string
	var gotArgs []string
	runner := func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		gotBin = bin
		gotArgs = args
		return nil, nil
	}
	c := k3d.NewWithRunner("k3d", runner)
	want := k3d.CreateArgs("mycluster", "overlay2", "k3d-mycluster")
	if err := c.Create(context.Background(), "mycluster", want); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if gotBin != "k3d" {
		t.Errorf("bin = %q, want %q", gotBin, "k3d")
	}
	if strings.Join(gotArgs, " ") != strings.Join(want, " ") {
		t.Errorf("args = %v, want exactly %v (no duplicated `cluster create`)", gotArgs, want)
	}
}

func TestCreateRejectsArgsWithoutClusterCreate(t *testing.T) {
	c := k3d.NewWithRunner("k3d", func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		t.Fatal("runner must not be called")
		return nil, nil
	})
	if err := c.Create(context.Background(), "x", []string{"--wait"}); err == nil {
		t.Error("want error for args that do not start with `cluster create <name>`")
	}
}

func TestKubeconfigUsesRunnerStdout(t *testing.T) {
	var gotArgs []string
	c := k3d.NewWithRunner("k3d", func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		gotArgs = args
		return []byte("apiVersion: v1\n"), nil
	})
	out, err := c.Kubeconfig(context.Background(), "atlas")
	if err != nil || string(out) != "apiVersion: v1\n" {
		t.Fatalf("out=%q err=%v", out, err)
	}
	if strings.Join(gotArgs, " ") != "kubeconfig get atlas" {
		t.Errorf("args = %v", gotArgs)
	}
}

func TestListReturnsClusterNames(t *testing.T) {
	var got []string
	runner := func(ctx context.Context, bin string, args ...string) ([]byte, error) {
		got = args
		return []byte(`[{"name":"atlas","nodes":[]},{"name":"homelab-sandbox"}]`), nil
	}
	names, err := k3d.NewWithRunner("k3d", runner).List(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if strings.Join(names, ",") != "atlas,homelab-sandbox" {
		t.Fatalf("names = %v", names)
	}
	if strings.Join(got, " ") != "cluster list -o json" {
		t.Fatalf("args = %v", got)
	}
}

func TestListErrorOnBadJSON(t *testing.T) {
	runner := func(ctx context.Context, bin string, args ...string) ([]byte, error) { return []byte("not json"), nil }
	if _, err := k3d.NewWithRunner("k3d", runner).List(context.Background()); err == nil {
		t.Fatal("expected error")
	}
}
